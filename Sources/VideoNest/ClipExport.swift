// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// A plan is built before confirmation. Saving never silently changes its
/// output type, advances a cut to the next keyframe, or retries a failed copy
/// using an encoder.
enum ClipExport {
    struct Segment: Equatable, Sendable, Codable {
        let url: URL
        let stamp: CacheStamp
        let startSeconds: Double
        let endSeconds: Double
    }

    struct Settings: Equatable, Sendable, Codable {
        var quarterTurns = 0
        var flipHorizontal = false
        /// Top-left normalized coordinates in the original displayed orientation.
        var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        /// nil mutes, zero uses the first available track (or silence).
        var audioIndex: Int? = 0
        var audioOnly = false
        var container: Container = .automatic
        var resolution: Resolution = .source
        var quality: Quality = .high
        var forceEncoding = false
    }

    /// The non-Sendable AVFoundation objects here are immutable snapshots.
    /// No AVMutableComposition or export session escapes the worker creating it.
    struct Plan: @unchecked Sendable {
        let duration: Double
        let fileExtension: String
        let method: String
        let details: String
        let lossWarnings: [String]
        let isPassthrough: Bool
        let estimatedBytes: Int64?
        let outputSize: CGSize?
        let previewTransform: CGAffineTransform
        fileprivate let segments: [Segment]
        fileprivate let renditions: [URL: CacheStamp]
        fileprivate let preparedURLs: [URL: URL]
        fileprivate let bitrate: Bitrate?
        func checkSources() throws { try ClipExport.check(segments, renditions) }
        func preview(_ clips: [Segment], settings: Settings) async throws -> Plan {
            try ClipExport.check(segments, renditions)
            return try await ClipExport.prepare(clips, settings: settings, preparedURLs: preparedURLs)
        }
        fileprivate let composition: AVComposition
        fileprivate let video: AVVideoComposition?
        fileprivate let preset: String
        fileprivate let fileType: AVFileType
        fileprivate let hasAudio: Bool

        @MainActor func playerItem() -> AVPlayerItem {
            let item = AVPlayerItem(asset: composition)
            item.videoComposition = video
            return item
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
        static let changed = Failure("A source or temporary file changed. Reopen the original and try again.")
        static let unsupported = Failure("Use an unprotected, locally readable MP4 or MOV supported by macOS.")
        static let range = Failure("Choose a non-empty interval within the source movie.")
        static let audio = Failure("Choose an available audio track for every clip or turn off audio.")
        static let combination = Failure("macOS cannot combine these tracks. Try matching MP4 or MOV clips or turn off audio.")
        static let shortPicture = Failure("The exported picture ends before the selected range. Move Out by one frame or choose a different final clip. No file was saved.")
        static let verify = Failure("The copy failed playback, track or timing checks. No file was saved.")
    }

    @concurrent static func prepare(_ segments: [Segment], settings: Settings = .init(),
                                    preparedURLs: [URL: URL] = [:]) async throws -> Plan {
        // Keep the user's file identity in the edit list. The local playable
        // rendition is temporary and must never become part of a saved project.
        var renditions: [URL: CacheStamp] = [:]
        for segment in segments {
            try Task.checkCancellation()
            let url = preparedURLs[segment.url] ?? segment.url
            guard local(segment.url), local(url), ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
            else { throw Failure.unsupported }
            if url != segment.url, renditions[url] == nil {
                guard let stamp = CacheStamp(url) else { throw Failure.changed }
                renditions[url] = stamp
            }
        }
        try check(segments, renditions)
        let timeline = AVMutableComposition()
        var picture: AVMutableCompositionTrack?
        var sound: AVMutableCompositionTrack?
        var inputs: [URL: AVURLAsset] = [:]
        var instructions: [AVVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        var renderSize = CGSize.zero
        var frameDuration = CMTime.invalid
        var firstTransform = CGAffineTransform.identity
        var previousFormat: CMFormatDescription?
        var previousScale: CMTimeScale?
        var previousAudio: CMFormatDescription?
        var copiedBytes = 0.0
        var fastest = 0.0
        var reason: String? = settings.forceEncoding && !settings.audioOnly ? "Always re-encode is on." : nil
        var audioGaps = false
        var deepColor = false
        var multichannel = false
        let audioOnly = settings.audioOnly
        if !audioOnly {
            picture = timeline.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            guard picture != nil else { throw Failure.combination }
        }
        if settings.audioIndex != nil {
            sound = timeline.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            guard sound != nil else { throw Failure.combination }
        }

        for segment in segments {
            try Task.checkCancellation()
            let source = inputs[segment.url] ?? localAsset(preparedURLs[segment.url] ?? segment.url)
            inputs[segment.url] = source
            let (protected, composable, duration) = try await source.load(.hasProtectedContent, .isComposable, .duration)
            guard !protected, composable, duration.isNumeric, duration > .zero else { throw Failure.unsupported }
            guard segment.startSeconds.isFinite, segment.endSeconds.isFinite, segment.startSeconds >= 0,
                  segment.endSeconds <= duration.seconds + 0.0000001 else { throw Failure.range }
            let start = try presentationTime(segment.startSeconds)
            let end = try presentationTime(segment.endSeconds)
            guard start < end else { throw Failure.range }
            let range = CMTimeRange(start: start, end: end)
            let target = CMTimeRange(start: cursor, duration: range.duration)
            let tracks = try await source.load(.tracks)

            if let picture {
                guard let track = tracks.first(where: { $0.mediaType == .video }),
                      try await track.load(.isDecodable) else { throw Failure.unsupported }
                let (size, transform, fps, scale, formats, span) = try await track.load(
                    .naturalSize, .preferredTransform, .nominalFrameRate, .naturalTimeScale, .formatDescriptions, .timeRange)
                guard let format = formats.first, fps.isFinite, fps > 0, scale > 0,
                      CMTimeRangeGetIntersection(range, otherRange: span).duration > .zero else { throw Failure.range }
                for description in formats {
                    let bits = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber
                    let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                    if (bits?.intValue ?? 0) > 8 || transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String ||
                        transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String ||
                        (bits == nil && CMFormatDescriptionGetMediaSubType(description) != kCMVideoCodecType_H264) {
                        deepColor = true
                    }
                }
                let layout = try Layout(size: size, transform: transform, settings: settings, canvas: renderSize)
                fastest = max(fastest, Double(fps))
                copiedBytes += Double((try? await track.load(.estimatedDataRate)) ?? .nan) * range.duration.seconds / 8
                if cursor == .zero {
                    if layout.reduced { reason = "The resolution limit requires resizing." }
                    renderSize = layout.canvas
                    firstTransform = transform
                    frameDuration = try presentationTime(1 / Double(fps))
                }
                if settings.crop != Settings().crop || settings.flipHorizontal || settings.quarterTurns % 4 != 0 {
                    reason = "The picture adjustments require rendering."
                }
                if let previousFormat, previousFormat != format || previousScale != scale ||
                    transform != firstTransform || abs(frameDuration.seconds * Double(fps) - 1) > 0.001 {
                    reason = "The clips have different video formats, timing or orientation."
                }
                if formats.count != 1 || ![kCMVideoCodecType_H264, kCMVideoCodecType_HEVC].contains(CMFormatDescriptionGetMediaSubType(format)) {
                    reason = reason ?? "The video format requires conversion."
                }
                if try await !aligned(track, span: span, range: range) {
                    reason = reason ?? "A cut is not on a verified video keyframe."
                }
                previousFormat = format
                previousScale = scale
                try picture.insertTimeRange(range, of: track, at: cursor)
                instructions.append(layout.instruction(track: picture, range: target))
            }

            if let sound, let index = settings.audioIndex {
                let audio = tracks.filter { $0.mediaType == .audio }
                if audio.indices.contains(index) {
                    let track = audio[index]
                    let (decodable, formats, span) = try await track.load(.isDecodable, .formatDescriptions, .timeRange)
                    guard decodable, let format = formats.first else { throw Failure.audio }
                    let overlap = CMTimeRangeGetIntersection(range, otherRange: span)
                    if overlap.duration > .zero {
                        if formats.contains(where: {
                            (CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame ?? 0) > 2
                        }) { multichannel = true }
                        let shift = overlap.start - range.start
                        try sound.insertTimeRange(overlap, of: track, at: cursor + shift)
                        if overlap.duration < range.duration { audioGaps = true }
                        let packetAligned = try await aligned(track, span: span, range: range)
                        if formats.count != 1 || CMFormatDescriptionGetMediaSubType(format) != kAudioFormatMPEG4AAC ||
                            previousAudio.map({ $0 != format }) == true || !packetAligned {
                            reason = reason ?? "The selected audio format or packet boundaries require conversion."
                        }
                        copiedBytes += Double((try? await track.load(.estimatedDataRate)) ?? .nan) * overlap.duration.seconds / 8
                        previousAudio = format
                    } else { audioGaps = true }
                } else if index != 0 { throw Failure.audio }
                else { audioGaps = true }
            }
            cursor = target.end
        }

        let hasAudio = previousAudio != nil
        if !hasAudio {
            if audioOnly { throw Failure.audio }
            if let sound { timeline.removeTrack(sound) }
        } else if audioGaps {
            // The M4A preset can omit a silent leading or trailing edit.
            // Refuse the combination before the user chooses a destination.
            guard !audioOnly else {
                throw Failure("Audio-only export needs sound throughout the selection. Remove silent clips or save a movie.")
            }
            reason = reason ?? "Silent intervals must be rendered."
            if let sound {
                let tail = try await sound.load(.timeRange).end
                if tail < cursor { sound.insertEmptyTimeRange(CMTimeRange(start: tail, end: cursor)) }
            }
        }

        let mov = settings.container == .mov ||
            (settings.container == .automatic && segments.first?.url.pathExtension.lowercased() == "mov")
        let type: AVFileType = audioOnly ? .m4a : (mov ? .mov : .mp4)
        let ext = audioOnly ? "m4a" : (mov ? "mov" : "mp4")
        picture?.preferredTransform = firstTransform
        if reason == nil, !supports(timeline, AVAssetExportPresetPassthrough, type) {
            reason = "macOS cannot copy these streams directly to \(ext.uppercased())."
        }

        // A quality preset alone can preserve hidden pre-roll before an
        // inexact cut. Render every encoded plan on the source frame clock.
        var video: AVVideoComposition?
        var bitrate: Bitrate?
        if reason != nil, let picture {
            picture.preferredTransform = .identity
            video = AVVideoComposition(configuration: .init(
                frameDuration: frameDuration, instructions: instructions, renderSize: renderSize,
                sourceTrackIDForFrameTiming: picture.trackID))
            bitrate = settings.quality.bitrate(size: renderSize, fps: fastest, multipleSources: inputs.count > 1)
        }
        let encode = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
        let preset = reason == nil ? AVAssetExportPresetPassthrough : encode
        guard let composition = timeline.copy() as? AVComposition,
              supports(composition, preset, type) else { throw Failure.combination }

        let seconds = cursor.seconds
        let size = audioOnly ? nil : renderSize
        let estimate: Int64?
        if reason == nil {
            estimate = approximate(copiedBytes)
        } else if let bitrate {
            estimate = approximate(Double(bitrate.video + (hasAudio ? bitrate.audio : 0)) * seconds / 8)
        } else {
            let session = AVAssetExportSession(asset: composition, presetName: preset)
            session?.videoComposition = video
            session?.timeRange = CMTimeRange(start: .zero, duration: cursor)
            if let bytes = try? await session?.estimatedOutputFileLengthInBytes, bytes > 0 {
                estimate = bytes
            } else {
                let pixels = renderSize.width * renderSize.height
                estimate = approximate((pixels * max(fastest, 24) * 0.15 + (hasAudio ? 192_000 : 0)) * seconds / 8)
            }
        }
        try check(segments, renditions)
        let method = reason == nil ? "Copy streams" : "Re-encode"
        let audioText = hasAudio ? "Audio track \((settings.audioIndex ?? 0) + 1)" : "No audio"
        let videoText = size.map { "\(Int($0.width)) × \(Int($0.height))" } ?? "No video"
        var details = "\(videoText) • \(audioText)\(audioGaps && hasAudio ? " with silent gaps" : "")."
        if let reason {
            details += audioOnly ? " AAC." : " \(settings.quality.title) quality (H.264)."
            if bitrate != nil && hasAudio { details += " Stereo AAC." }
            details += " \(reason) Quality may change."
        } else {
            details += renditions.isEmpty ? " Original stream quality." : " Prepared stream quality."
        }
        if !renditions.isEmpty {
            details += " Uses prepared local media. Quality and tracks can differ from the original."
        }
        if let estimate {
            let label = ByteCountFormatter.string(fromByteCount: estimate, countStyle: .file)
            details += " Estimated size \(label)."
        } else { details += " Size estimate unavailable." }
        var warnings: [String] = []
        if reason != nil {
            if deepColor {
                warnings.append(bitrate == nil ? "HDR and 10-bit color may change."
                    : "8-bit output may lose HDR and 10-bit detail.")
            }
            if multichannel {
                warnings.append(bitrate == nil ? "Multichannel audio may be downmixed."
                    : "Multichannel audio will be mixed down to stereo.")
            }
        }
        for warning in warnings { details += " " + warning }
        details += " Other tracks and subtitles are omitted. Metadata may change."
        return Plan(duration: seconds, fileExtension: ext, method: method, details: details, lossWarnings: warnings,
                    isPassthrough: reason == nil, estimatedBytes: estimate, outputSize: size,
                    previewTransform: video == nil ? firstTransform : .identity,
                    segments: segments, renditions: renditions, preparedURLs: preparedURLs, bitrate: bitrate,
                    composition: composition, video: video, preset: preset, fileType: type, hasAudio: hasAudio)
    }

    // CMTime(seconds:preferredTimescale:) may truncate a nominal frame
    // boundary by one tick, enough to select the previous image. Round once
    // on the same grid for timeline, crop, stills, export and verification.
    static func presentationTime(_ seconds: Double) throws -> CMTime {
        guard let ticks = Int64(exactly: (seconds * 600_000).rounded()), ticks >= 0 else {
            throw Failure.range
        }
        return CMTime(value: ticks, timescale: 600_000)
    }

    private static func approximate(_ bytes: Double) -> Int64? {
        guard bytes.isFinite, bytes > 0, bytes < Double(Int64.max) / 2 else { return nil }
        return Int64(bytes * 1.02) + 4096
    }

    private static func local(_ url: URL) -> Bool {
        url.isFileURL && (url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true)
            && !url.path.utf8.contains(0)
    }

    private static func check(_ segments: [Segment], _ renditions: [URL: CacheStamp]) throws {
        try Task.checkCancellation()
        guard !segments.isEmpty else { throw Failure.range }
        for item in segments where CacheStamp(item.url) != item.stamp { throw Failure.changed }
        for (url, stamp) in renditions where CacheStamp(url) != stamp { throw Failure.changed }
    }

    static func localAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
    }

    private static func supports(_ asset: AVComposition, _ preset: String, _ type: AVFileType) -> Bool {
        AVAssetExportSession(asset: asset, presetName: preset)?.supportedFileTypes.contains(type) == true
    }

    private static func aligned(_ track: AVAssetTrack, span: CMTimeRange, range: CMTimeRange) async throws -> Bool {
        // Sample cursors expose media timestamps. Account for edit lists,
        // including B-frame reordering and AAC encoder delay.
        let edits = try await track.load(.segments)
        guard edits.count == 1, let mapping = edits.first?.timeMapping,
              mapping.source.duration == mapping.target.duration,
              range.start >= mapping.target.start, range.end <= mapping.target.end else { return false }
        func sync(_ time: CMTime) -> Bool {
            let t = time - mapping.target.start + mapping.source.start
            guard let sample = track.makeSampleCursor(presentationTimeStamp: t) else { return false }
            return sample.presentationTimeStamp == t && sample.currentSampleSyncInfo.sampleIsFullSync.boolValue
        }
        return sync(range.start) && (range.end == span.end || sync(range.end))
    }
}

extension ClipExport {
    /// AVFoundation layer crops are in encoded pixels, before transforms.
    /// Convert the displayed selection back into those coordinates, then fit
    /// each clip in the first clip's canvas, preserving its aspect ratio.
    struct Layout {
        let canvas: CGSize
        let crop: CGRect
        let reduced: Bool
        let transform: CGAffineTransform

        init(size: CGSize, transform: CGAffineTransform, settings: Settings, canvas: CGSize) throws {
            let frame = CGRect(origin: .zero, size: size)
            let displayed = frame.applying(transform)
            let box = settings.crop
            guard Settings().crop.contains(box), box.width > 0, box.height > 0,
                  (1...16384).contains(displayed.width), (1...16384).contains(displayed.height) else {
                throw Failure("Use a crop within the video frame.")
            }
            let selected = CGRect(x: displayed.minX + box.minX * displayed.width,
                                  y: displayed.minY + box.minY * displayed.height,
                                  width: box.width * displayed.width, height: box.height * displayed.height)
            crop = selected.applying(transform.inverted()).intersection(frame)
            let rotation = CGAffineTransform(rotationAngle: CGFloat(settings.quarterTurns % 4) * .pi / 2)
            let rotated = selected.applying(rotation)
            guard rotated.width >= 16, rotated.height >= 16 else { throw Failure("Choose a larger crop.") }
            let original = CGSize(width: (rotated.width / 2).rounded() * 2,
                                  height: (rotated.height / 2).rounded() * 2)
            self.canvas = canvas == .zero ? settings.resolution.fit(original) : canvas
            reduced = self.canvas != original
            guard min(self.canvas.width, self.canvas.height) >= 16 else {
                throw Failure("Use a larger resolution limit or a wider crop.")
            }
            let scale = min(self.canvas.width / rotated.width, self.canvas.height / rotated.height)
            self.transform = transform.concatenating(rotation)
                .concatenating(.init(translationX: -rotated.midX, y: -rotated.midY))
                .concatenating(.init(scaleX: settings.flipHorizontal ? -scale : scale, y: scale))
                .concatenating(.init(translationX: self.canvas.width / 2, y: self.canvas.height / 2))
        }

        func instruction(track: AVAssetTrack, range: CMTimeRange) -> AVVideoCompositionInstruction {
            var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
            layer.setCropRectangle(crop, at: range.start)
            layer.setTransform(transform, at: range.start)
            return AVVideoCompositionInstruction(configuration: .init(
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)], timeRange: range))
        }
    }
}

extension ClipExport {
    /// AVAssetExportSession creates its own file. Give it a new private
    /// directory on the destination volume and publish only by exclusive rename.
    @concurrent static func save(_ plan: Plan, to destination: URL, allowReencoding: Bool,
                                 progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard plan.isPassthrough || allowReencoding else {
            throw Failure("Confirm re-encoding before saving this selection.")
        }
        try check(plan.segments, plan.renditions)
        let output = try MovieDestination(destination, extension: plan.fileExtension)
        let url = output.temporary
        if let bitrate = plan.bitrate, let video = plan.video {
            try await encode(plan.composition, rendering: video, bitrate: bitrate,
                             type: plan.fileType, to: url, progress: progress)
        } else {
            try await exportSession(plan, to: url, progress: progress)
        }
        try check(plan.segments, plan.renditions)
        try output.seal()
        progress(0.92)
        try await verify(url, plan: plan)
        try check(plan.segments, plan.renditions)
        try output.publish()
        progress(1)
    }

    private static func exportSession(_ plan: Plan, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: plan.composition, presetName: plan.preset)
        else { throw Failure.combination }
        session.videoComposition = plan.video
        if plan.hasAudio && !plan.isPassthrough,
           let audio = try await plan.composition.loadTracks(withMediaType: .audio).first {
            let input = AVMutableAudioMixInputParameters(track: audio)
            input.setVolume(1.0, at: .zero)
            let mix = AVMutableAudioMix()
            mix.inputParameters = [input]
            session.audioMix = mix
        }
        let states = session.states(updateInterval: 0.2)
        let reporting = Task {
            for await state in states {
                if Task.isCancelled { return }
                if case .exporting(let value) = state { progress(value.fractionCompleted * 0.9) }
            }
        }
        defer { reporting.cancel() }
        try await session.export(to: url, as: plan.fileType)
        reporting.cancel()
    }

    // A track tick is not a frame. A cut inside a displayed frame can
    // legitimately return the preceding PTS. Prove coverage in presentation
    // order, accounting for edit lists, without guessing from nominal FPS.
    private static func coveringFrameEnd(_ track: AVAssetTrack, at time: CMTime,
                                         actual: CMTime) async throws -> CMTime {
        guard let part = try await track.load(.segments).first(where: {
            !$0.isEmpty && $0.timeMapping.target.containsTime(time)
        }) else { throw Failure.verify }
        let map = part.timeMapping
        let source = CMTimeMapTimeFromRangeToRange(time, fromRange: map.target, toRange: map.source)
        guard let sample = track.makeSampleCursor(presentationTimeStamp: source) else { throw Failure.verify }
        let pts = sample.presentationTimeStamp
        let start = CMTimeMapTimeFromRangeToRange(pts, fromRange: map.source, toRange: map.target)
        guard start.isNumeric, start == actual, start <= time else { throw Failure.verify }
        let duration = sample.currentSampleDuration
        let next = sample.stepInPresentationOrder(byCount: 1) == 1
            ? sample.presentationTimeStamp : pts + duration
        guard next.isNumeric, next > source else { throw Failure.verify }
        return min(map.target.end, CMTimeMapTimeFromRangeToRange(next, fromRange: map.source, toRange: map.target))
    }

    private static func verify(_ url: URL, plan: Plan) async throws {
        let asset = localAsset(url)
        let (playable, duration, tracks) = try await asset.load(.isPlayable, .duration, .tracks)
        let videos = tracks.filter { $0.mediaType == .video }
        let audios = tracks.filter { $0.mediaType == .audio }
        guard playable, duration.isNumeric, videos.count == (plan.fileType == .m4a ? 0 : 1),
              audios.count == (plan.hasAudio ? 1 : 0) else { throw Failure.verify }

        // A final AAC packet may outlast the picture. Do not grant the same
        // allowance to a missing prefix, a gap at a cut, or a truncated tail.
        var pictureTolerance = 0.002
        var audioGapTolerance = 0.002
        if let video = videos.first {
            let (size, span, fps, scale) = try await video.load(.naturalSize, .timeRange, .nominalFrameRate, .naturalTimeScale)
            guard fps.isFinite, fps > 0, scale > 0 else { throw Failure.verify }
            let frame = 1 / Double(fps)
            pictureTolerance = frame
            audioGapTolerance = min(audioGapTolerance, frame)
            guard abs(span.start.seconds) < frame, span.end.seconds - plan.duration < frame,
                  plan.video.map({ $0.renderSize == size }) ?? true else { throw Failure.verify }
            // A VFR encoder may shorten the last held frame even when its
            // PTS is correct and audio spans the full range. Allow one tick
            // of container quantization but never a whole missing frame.
            let rounding = max(1.0 / Double(scale), 1.0 / 600_000)
            guard plan.duration - span.end.seconds <= rounding + 1.0 / 600_000 else { throw Failure.shortPicture }
            let frames = AVAssetImageGenerator(asset: asset)
            frames.maximumSize = CGSize(width: 128, height: 128)
            frames.requestedTimeToleranceBefore = .zero
            frames.requestedTimeToleranceAfter = .zero
            var cursor = CMTime.zero
            for segment in plan.segments {
                let end = try cursor + (presentationTime(segment.endSeconds) - presentationTime(segment.startSeconds))
                // Sample inside each exclusive boundary. Never ask for a
                // neighbouring keyframe outside the track's presentation span.
                let lower = max(cursor, span.start)
                let upper = min(end, span.end)
                guard lower < upper else { throw Failure.verify }
                // Probe both sides of each join, inside the output track.
                let floor = lower.convertScale(scale, method: .roundTowardNegativeInfinity)
                let ceil = lower.convertScale(scale, method: .roundTowardPositiveInfinity)
                let last = upper.convertScale(scale, method: .roundTowardNegativeInfinity)
                let firstProbe = ceil < upper ? ceil : lower
                let lastProbe = max(firstProbe, last - CMTime(value: 1, timescale: 600_000))
                for time in firstProbe == lastProbe ? [firstProbe] : [firstProbe, lastProbe] {
                    try Task.checkCancellation()
                    let image = try await frames.image(at: time)
                    guard image.actualTime.isNumeric, image.actualTime < upper
                    else { throw Failure.verify }
                    if image.actualTime < floor {
                        let next = try await coveringFrameEnd(video, at: time, actual: image.actualTime)
                        guard next > time else { throw Failure.verify }
                        // Also decode the first complete frame on the new side.
                        if next < upper {
                            let following = try await frames.image(at: next)
                            guard following.actualTime == next else { throw Failure.verify }
                        }
                    }
                }
                cursor = end
            }
        }
        let delta = duration.seconds - plan.duration
        let tailTolerance = plan.hasAudio ? max(pictureTolerance, 0.024) : pictureTolerance
        guard delta >= -pictureTolerance, delta <= tailTolerance else { throw Failure.verify }
        if let audio = audios.first {
            guard try await audio.load(.isDecodable),
                  let original = try await plan.composition.loadTracks(withMediaType: .audio).first
            else { throw Failure.verify }
            // Only probe regions that had sound in the composition. Empty
            // edits (e.g. a silent middle clip) must remain valid.
            let parts = try await original.load(.segments).filter { !$0.isEmpty }
            guard !parts.isEmpty else { throw Failure.verify }
            for part in parts {
                let target = part.timeMapping.target
                let length = min(target.duration, CMTime(value: 1, timescale: 25))
                for start in Set([target.start, target.end - length]) {
                    try Task.checkCancellation()
                    let reader = try AVAssetReader(asset: asset)
                    reader.timeRange = CMTimeRange(start: start, duration: length)
                    let pcm = AVAssetReaderTrackOutput(track: audio, outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
                    ])
                    guard reader.canAdd(pcm) else { throw Failure.verify }
                    let stream = reader.outputProvider(for: pcm)
                    try reader.start()
                    defer { reader.cancelReading() }
                    var through = start.seconds
                    while let buffer = try await stream.next() {
                        let (pts, duration, count) = buffer.withUnsafeSampleBuffer {
                            ($0.presentationTimeStamp.seconds, $0.duration.seconds, $0.numSamples)
                        }
                        guard count > 0, pts.isFinite, duration.isFinite, pts <= through + audioGapTolerance
                        else { throw Failure.verify }
                        through = max(through, pts + duration)
                    }
                    guard through > start.seconds, through + audioGapTolerance >= start.seconds + length.seconds
                    else { throw Failure.verify }
                }
            }
        }
    }
}

extension ClipExport.Plan {
    /// Stream one buffer at a time, keeping only a bounded peak envelope.
    @concurrent func peaks(bins: Int = 1800) async throws -> [Double] {
        guard bins > 0, bins <= 8192, duration > 0, hasAudio,
              let track = try await composition.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: composition)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(output) else { return [] }
        let buffers = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        var values = [Double](repeating: 0, count: bins)
        let scale = Double(bins) / duration
        while let buffer = try await buffers.next() {
            try Task.checkCancellation()
            let start = buffer.presentationTimeStamp.seconds
            guard start.isFinite, start >= -2, start <= duration + 2 else { continue }
            buffer.withUnsafeSampleBuffer { sample in
                guard let block = sample.dataBuffer, sample.numSamples > 0, sample.numSamples <= 262144,
                      let format = sample.formatDescription?.audioStreamBasicDescription,
                      format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0, format.mSampleRate == 8000,
                      format.mBytesPerFrame == 2, format.mChannelsPerFrame == 1 else { return }
                var samples = [Int16](repeating: 0, count: sample.numSamples)
                let result = samples.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
                }
                guard result == noErr else { return }
                for (i, sample) in samples.enumerated() {
                    let j = Int((start + Double(i) / 8000) * scale)
                    if values.indices.contains(j) { values[j] = max(values[j], abs(Double(sample)) / 32768) }
                }
            }
        }
        let peak = max(0.01, values.max() ?? 1)
        return values.map { $0 / peak }
    }
}
