// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Synchronization
import VideoToolbox

/// Keep Player input off the exporter's executor. Only the Player writes
/// this short deadline. Writers read it before acquiring another picture.
enum PlaybackPriority {
    private static let openingUntil = Atomic<UInt64>(0)
    private static let seekingUntil = Atomic<UInt64>(0)

    @MainActor static func request(opening: Bool = false) {
        let now = DispatchTime.now().uptimeNanoseconds
        if opening {
            openingUntil.store(now + 350_000_000, ordering: .relaxed)
        } else {
            seekingUntil.store(now + 200_000_000, ordering: .relaxed)
        }
    }

    static func beforePicture() async throws {
        try Task.checkCancellation()
        let opening = openingUntil.load(ordering: .relaxed)
        var seek = seekingUntil.load(ordering: .relaxed)
        guard opening != 0 || seek != 0 else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        if opening > start && seek <= start {
            try await Task.sleep(nanoseconds: min(opening - start, 45_000_000))
            seek = seekingUntil.load(ordering: .relaxed)
        }
        // Avoid competing with the seek decoder during a gesture. A long
        // sequence of commands can defer each frame for at most two seconds.
        let bound = start + 2_000_000_000
        while seek > start {
            let now = DispatchTime.now().uptimeNanoseconds
            let until = min(seek, bound)
            if now >= until { break }
            try await Task.sleep(nanoseconds: until - now)
            seek = seekingUntil.load(ordering: .relaxed)
        }
    }
}

/// Original sources, never preview proxies. Rec.709 SDR or Rec.2100 HLG / system codecs / Float32
/// PCM. Preserve the sequence clock through the muxer.
enum NLEWriter {
    static func write(_ project: NLEProject, sequenceID: UUID, to url: URL) async throws {
        let job = try NLEExportJob(project: project, sequenceID: sequenceID, to: url)
        try await job.start()
        try await withTaskCancellationHandler {
            _ = try await job.wait()
        } onCancel: {
            Task { await job.cancel() }
        }
    }

    static func render(_ job: NLEExportJob, part: NLEExportJob.Part, picture: NLEPicture) async throws {
        try await job.verify(part)
        let project = job.project
        let sequence = picture.sequence
        let format = sequence.settings
        let ranges = job.options.ranges.isEmpty ? [part.range] : job.options.ranges
        let length = ranges.reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
        if let wave = job.options.wav {
            guard job.options.mode == .audio else { throw StudioWave.Failure.format }
            let output = try MovieDestination(part.destination, extension: "wav")
            try await StudioWave.write(project, sequence: sequence, ranges: ranges, target: wave, to: output.temporary)
            try await finish(job, part, output, sequence, ranges, length, false, true)
            return
        }
        let output = try MovieDestination(part.destination, extension: job.options.mode.fileExtension)
        let audioOnly = job.options.mode == .audio
        let hasAudio = sequence.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
        if job.options.mode == .copy || job.options.mode == .remix {
            try await NLESmartRender.write(job, part: part, to: output.temporary)
            try await finish(job, part, output, sequence, ranges, length, true, hasAudio)
            return
        }
        let mp4 = job.options.mode == .mp4
        let writer = try AVAssetWriter(outputURL: output.temporary, fileType: mp4 ? .mp4 : .mov)
        let mode = job.options.mode
        let codec: AVVideoCodecType = switch mode {
        case .hevc: .hevc
        case .proRes: .proRes422
        case .proResHQ: .proRes422HQ
        default: .h264
        }
        var config: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: format.width, AVVideoHeightKey: format.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: format.isHLG ? AVVideoColorPrimaries_ITU_R_2020 : AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: format.isHLG ? AVVideoTransferFunction_ITU_R_2100_HLG : AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: format.isHLG ? AVVideoYCbCrMatrix_ITU_R_2020 : AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]
        let main10 = mode == .hevc && format.bitDepth == 10
        if !mode.professional {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: job.options.bitrate,
                AVVideoAllowFrameReorderingKey: false
            ]
            if main10 { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel }
            config[AVVideoCompressionPropertiesKey] = compression
        }
        guard audioOnly || writer.canApply(outputSettings: config, forMediaType: .video) else {
            throw NLESmartRender.Failure("This Mac cannot encode that format at the selected resolution. Choose another output.")
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: config)
        writer.movieTimeScale = CMTimeScale(NLETime.scale)
        video.mediaTimeScale = writer.movieTimeScale
        guard writer.canAdd(video) else { throw NLEPicture.Failure.format }
        var attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: .init(rawValue: format.isHLG ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : (mode.professional || main10) ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA),
            size: .init(width: format.width, height: format.height), compatibility: .metalTexture)
        attributes.backing = .ioSurface
        let pixels = audioOnly ? nil : writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: attributes)
        let audio: AVAssetWriterInput.SampleBufferReceiver?
        if hasAudio {
            guard !mp4 || (format.channels <= 2 && format.sampleRate <= 48000) else { throw Verification.track }
            var audioSettings: [String: Any] = mp4 ? [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channels,
                AVEncoderBitRateKey: format.channels * 96_000
            ] : [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channels,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ]
            if let layout = format.coreAudioLayout { audioSettings[AVChannelLayoutKey] = layout }
            let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            guard writer.canAdd(sound) else { throw NLEPicture.Failure.format }
            audio = writer.inputReceiver(for: sound)
        } else {
            audio = nil
        }
        try Task.checkCancellation()
        guard !audioOnly || audio != nil else { throw NLEPicture.Failure.format }
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        async let sound: Void = writeAudio(project, sequence, ranges, audio)
        if let pixels {
            defer { pixels.finish() }
            guard let pool = pixels.pixelBufferPool else { throw NLEPicture.Failure.output }
            var base: Int64 = 0
            for range in ranges {
                for tick in stride(from: range.lowerBound, to: range.upperBound, by: Int(picture.frameTicks)) {
                    try await PlaybackPriority.beforePicture()
                    let frame = try await picture.buffer(at: tick, pool: pool)
                    let time = base + (tick - range.lowerBound)
                    try await pixels.append(frame, with: CMTime(value: time, timescale: writer.movieTimeScale))
                    await job.report(0.95 * Double(time) / Double(length))
                }
                base += range.upperBound - range.lowerBound
            }
        }
        try await sound
        try Task.checkCancellation()
        writer.endSession(atSourceTime: CMTime(value: length, timescale: writer.movieTimeScale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? NLEPicture.Failure.output }
        try await finish(job, part, output, sequence, ranges, length, !audioOnly, hasAudio)
    }

    private static func writeAudio(_ project: NLEProject, _ sequence: NLESequence,
                                   _ ranges: [Range<Int64>], _ audio: AVAssetWriterInput.SampleBufferReceiver?) async throws {
        guard let audio else { return }
        defer { audio.finish() }
        var frames: Int64 = 0
        for range in ranges {
            let mixer = try NLEAudioMixer(project: project, sequence: sequence, range: range)
            let initial = frames
            while let buffer = try await mixer.nextBuffer(offsetFrames: initial) {
                try Task.checkCancellation()
                try await audio.append(buffer)
                frames = (buffer.presentationTimeStamp + buffer.duration).convertScale(
                    CMTimeScale(sequence.settings.sampleRate), method: .default).value
            }
        }
        guard frames > 0 else { throw NLEPicture.Failure.output }
    }

    /// Verify the actual temporary movie before making it visible. Walk both
    /// decoded tracks, including the first and last samples and every cut.
    private static func finish(_ job: NLEExportJob, _ part: NLEExportJob.Part, _ output: MovieDestination,
                               _ sequence: NLESequence, _ ranges: [Range<Int64>], _ length: Int64,
                               _ video: Bool, _ audio: Bool) async throws {
        try output.seal()
        let asset = AVURLAsset(url: output.temporary)
        let actual = try await asset.load(.duration)
        let unit = CMTimeScale(NLETime.scale)
        let frame = sequence.settings.frameDuration!
        let sample = NLETime.scale / Int64(sequence.settings.sampleRate)
        let tolerance = max(video ? frame : 0, sample * Int64(ranges.count + 1))
        guard actual.isNumeric, abs(actual.convertScale(unit, method: .default).value - length) <= tolerance else {
            throw Verification.duration
        }
        for kind in [AVMediaType.video, .audio] {
            let picture = kind == .video
            let tracks = try await asset.loadTracks(withMediaType: kind)
            guard tracks.count == ((picture ? video : audio) ? 1 : 0) else { throw Verification.track }
            guard let track = tracks.first else { continue }
            if picture && job.options.mode.rendered {
                let expected: FourCharCode = switch job.options.mode {
                case .hevc: kCMVideoCodecType_HEVC
                case .proRes: kCMVideoCodecType_AppleProRes422
                case .proResHQ: kCMVideoCodecType_AppleProRes422HQ
                default: kCMVideoCodecType_H264
                }
                let formats = try await track.load(.formatDescriptions)
                guard let first = formats.first, CMFormatDescriptionGetMediaSubType(first) == expected else {
                    throw Verification.track
                }
                if sequence.settings.isHLG {
                    for description in formats {
                        func tag(_ key: CFString) -> String? {
                            CMFormatDescriptionGetExtension(description, extensionKey: key) as? String
                        }
                        guard tag(kCMFormatDescriptionExtension_ColorPrimaries) == AVVideoColorPrimaries_ITU_R_2020,
                              tag(kCMFormatDescriptionExtension_TransferFunction) == AVVideoTransferFunction_ITU_R_2100_HLG,
                              tag(kCMFormatDescriptionExtension_YCbCrMatrix) == AVVideoYCbCrMatrix_ITU_R_2020
                        else { throw NLESmartRender.Failure("The staged movie has incomplete Rec.2100 HLG tags.") }
                    }
                }
            } else if job.options.mode == .mp4 {
                let descriptions = try await track.load(.formatDescriptions)
                guard let format = descriptions.first,
                      CMFormatDescriptionGetMediaSubType(format) == (picture ? kCMVideoCodecType_H264 : kAudioFormatMPEG4AAC)
                else { throw Verification.track }
            }
            let reader = try AVAssetReader(asset: asset)
            let settings: [String: Any] = picture
                ? [kCVPixelBufferPixelFormatTypeKey as String: sequence.settings.isHLG ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA]
                : [AVFormatIDKey: kAudioFormatLinearPCM]
            let input = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            guard reader.canAdd(input) else { throw Verification.track }
            let source = reader.outputProvider(for: input)
            try reader.start()
            defer { reader.cancelReading() }
            var previous: Int64?
            let allowance = picture ? frame : sample * 2
            while true {
                if kind == .video { try await PlaybackPriority.beforePicture() }
                guard let buffer = try await source.next() else { break }
                try Task.checkCancellation()
                let time = buffer.presentationTimeStamp
                guard time.isNumeric else { throw Verification.timestamp }
                let tick = time.convertScale(unit, method: .default).value
                guard tick >= 0, tick < length + tolerance, tick >= (previous ?? 0) - allowance,
                      tick <= (previous ?? 0) + allowance else { throw Verification.timestamp }
                let delta = buffer.duration.isNumeric ? buffer.duration.convertScale(unit, method: .default).value : 0
                previous = tick + max(delta, picture ? 1 : 0)
            }
            guard reader.status == .completed, let end = previous, abs(end - length) <= tolerance else {
                throw reader.error ?? Verification.duration
            }
        }
        try await job.verify(part)
        try await job.verifiedForPublication(output.temporary)
        try Task.checkCancellation()
        try output.publish()
    }

    private enum Verification: LocalizedError {
        case duration, track, timestamp
        var errorDescription: String? {
            switch self {
            case .duration: "Decoded duration differs from the planned export."
            case .track: "The exported movie has missing or unexpected tracks."
            case .timestamp: "Decoded timestamps contain a gap or move backwards."
            }
        }
    }
}


/// Only closed, in-order, whole AVC picture groups are copied. At a boundary
/// inside a GOP the caller must snap or render, never splice unverified media.
enum NLESmartRender {
    struct Options: Sendable {
        var copyVideo = false
        var passthrough = false
        var reason: String?
        var keyframes = [Int64]()
        func nearest(_ tick: Int64) -> Int64? {
            keyframes.min { abs(Int128($0) - Int128(tick)) < abs(Int128($1) - Int128(tick)) }
        }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private struct Analysis {
        var options: Options
        var source: NLESource
        var sourceRange: Range<Int64>
        var video: CMFormatDescription
        var audio: CMFormatDescription?
    }

    private static let scale = CMTimeScale(NLETime.scale)
    private static let wrongPicture = "Use one unmodified H.264 MOV picture clip at its original size and frame rate."
    private static let changedAudio = "Choose audio remix or full rendering for changed audio, non-PCM sound or other sources."
    private static let unsafeCut = "Snap both ends to full keyframes or use full rendering."
    private static let reordered = "Reordered pictures or a complex edit list require full rendering."

    @concurrent static func inspect(_ project: NLEProject, sequenceID: UUID,
                                    range: Range<Int64>? = nil) async throws -> Options {
        guard let sequence = project.sequences.first(where: { $0.id == sequenceID }) else {
            throw NLEExportJob.Failure.range
        }
        do {
            return try await analyze(project, sequence: sequence, range: range ?? 0..<sequence.duration).options
        } catch let failure as Failure {
            return Options(reason: failure.errorDescription)
        }
    }

    private static func analyze(_ project: NLEProject, sequence: NLESequence,
                                range: Range<Int64>) async throws -> Analysis {
        try project.validate()
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= sequence.duration else {
            throw NLEExportJob.Failure.range
        }
        let visible = sequence.tracks.filter { $0.kind == .video && $0.hidden != true }
        let matches = visible.flatMap(\.clips).filter { $0.start < range.upperBound && $0.end > range.lowerBound }
        guard matches.count == 1, let clip = matches.first, clip.start <= range.lowerBound, clip.end >= range.upperBound,
              let source = project.sources.first(where: { $0.id == clip.sourceID }),
              source.isStill != true, source.audioOnly != true,
              clip.reverse != true, (clip.ramp ?? 0) == 0, clip.frozenAt == nil,
              clip.duration == clip.sourceOut - clip.sourceIn,
              let step = sequence.settings.frameDuration, step > 0 else { throw Failure(wrongPicture) }
        let sourceStart = clip.sourceIn + (range.lowerBound - clip.start)
        let sourceEnd = clip.sourceIn + (range.upperBound - clip.start)
        let asset = NLEImport.restrictedAsset(source.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure(wrongPicture) }
        let descriptions = try await track.load(.formatDescriptions)
        guard let format = descriptions.first else { throw Failure(wrongPicture) }
        var result = Analysis(options: Options(), source: source, sourceRange: sourceStart..<sourceEnd,
                              video: format, audio: nil)
        let segments = try await track.load(.segments)
        let timeline = segments.filter { !$0.isEmpty }
        var simple = segments.count == 1
        var aligned = true, count: Int64 = 0
        for segment in timeline {
            let map = segment.timeMapping
            guard map.source.isValid, map.target.isValid,
                  let cursor = track.makeSampleCursor(presentationTimeStamp: map.source.start) else { throw Failure(reordered) }
            if map.source.start != .zero || map.target.start != .zero || map.source.duration != map.target.duration {
                simple = false
            }
            repeat {
                try Task.checkCancellation()
                let p = cursor.presentationTimeStamp
                guard p.isNumeric else { throw Failure(reordered) }
                if p >= map.source.end { break }
                let t = CMTimeMapTimeFromRangeToRange(max(p,map.source.start), fromRange: map.source,
                                                       toRange: map.target).convertScale(scale, method: .roundHalfAwayFromZero)
                guard t.isNumeric else { throw Failure(reordered) }
                if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue && t.value >= clip.sourceIn && t.value <= clip.sourceOut {
                    result.options.keyframes.append(clip.start + (t.value - clip.sourceIn))
                }
                if cursor.decodeTimeStamp.isNumeric && cursor.decodeTimeStamp != p { simple = false }
                if t.value != Int64(exactly: Int128(count)*Int128(step)) ||
                    cursor.currentSampleDuration != CMTime(value: step, timescale: scale) { aligned = false }
                count += 1
                guard count <= 4_000_000 else { throw NLEImport.Failure.capacity }
            } while cursor.stepInPresentationOrder(byCount: 1) == 1
        }
        result.options.reason = wrongPicture
        let color = NLEImport.ColorInfo(descriptions)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard source.url.pathExtension.lowercased() == "mov", descriptions.count == 1,
              CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264,
              !color.hdr, !color.alpha, !color.highDepth, transform.isIdentity,
              size == CGSize(width: sequence.settings.width, height: sequence.settings.height),
              Int(dimensions.width) == sequence.settings.width, Int(dimensions.height) == sequence.settings.height,
              sequence.settings.colorSpace == "Rec.709", sequence.settings.bitDepth == 8,
              clip.x == 0, clip.y == 0, clip.scale == 1, clip.opacity == 1,
              clip.transform == nil || clip.transform == NLETransform(),
              !sequence.hasPictureLayers, clip.pictureEffects?.isEmpty != false, clip.stabilization == nil, !clip.hasSelectiveEffects, !clip.advancedPicture,
              clip.adjustments == nil || clip.adjustments == NLEAdjustments(),
              clip.transition == nil, clip.keyframes?.isEmpty != false,
              !sequence.marks.contains(where: { $0.isTitle }) else { return result }
        guard simple else { result.options.reason = reordered; return result }
        guard aligned, Int128(count)*Int128(step) == Int128(source.duration) else { return result }
        guard result.options.keyframes.contains(range.lowerBound),
              sourceEnd == source.duration || result.options.keyframes.contains(range.upperBound) else {
            result.options.reason = unsafeCut
            return result
        }
        result.options.copyVideo = true
        result.options.reason = changedAudio
        let audioTracks = sequence.tracks.filter { $0.kind == .audio }
        let sounds = audioTracks.flatMap { track in
            track.clips.filter { $0.start < range.upperBound && $0.end > range.lowerBound }.map { (track,$0) }
        }
        let embedded = try await asset.loadTracks(withMediaType: .audio)
        if audioTracks.allSatisfy({ $0.clips.isEmpty }) && embedded.isEmpty {
            result.options.passthrough = true
            result.options.reason = nil
            return result
        }
        guard !sequence.usesStudioAudio, sequence.mastering == nil, sounds.count == 1, let (audioTrack,sound) = sounds.first,
              !audioTracks.contains(where: { $0.solo == true }), audioTrack.muted != true,
              (audioTrack.gain ?? 1) == 1, (audioTrack.pan ?? 0) == 0,
              sound.sourceID == source.id, sound.start <= range.lowerBound, sound.end >= range.upperBound,
              sound.duration == sound.sourceOut-sound.sourceIn,
              sound.sourceIn + (range.lowerBound-sound.start) == sourceStart, sound.gain == 1, sound.audioCrossfade == nil,
              sound.frozenAt == nil, sound.reverse != true, (sound.ramp ?? 0) == 0,
              sound.keyframes?.isEmpty != false, sound.audio == nil || sound.audio == NLEAudioSettings(),
              (sound.audioIndex ?? 0) == 0, embedded.count == 1, let track = embedded.first else { return result }
        let audioFormats = try await track.load(.formatDescriptions)
        let audioSegments = try await track.load(.segments)
        guard audioFormats.count == 1, let desc = audioFormats.first,
              let pcm = desc.audioStreamBasicDescription, pcm.mFormatID == kAudioFormatLinearPCM,
              pcm.mSampleRate == Double(sequence.settings.sampleRate), Int(pcm.mChannelsPerFrame) == sequence.settings.channels,
              audioSegments.count == 1, let segment = audioSegments.first, !segment.isEmpty,
              segment.timeMapping.source.start == .zero, segment.timeMapping.target.start == .zero,
              segment.timeMapping.source.duration == segment.timeMapping.target.duration,
              segment.timeMapping.target.duration >= CMTime(value: sourceEnd,timescale: scale),
              sourceStart.isMultiple(of: NLETime.scale / Int64(sequence.settings.sampleRate)),
              sourceEnd.isMultiple(of: NLETime.scale / Int64(sequence.settings.sampleRate)) else { return result }
        result.audio = desc
        result.options.passthrough = true
        result.options.reason = nil
        return result
    }

    static func write(_ job: NLEExportJob, part: NLEExportJob.Part, to url: URL) async throws {
        guard let sequence = job.project.sequences.first(where: { $0.id == job.sequenceID }),
              job.options.ranges.isEmpty else { throw NLEExportJob.Failure.range }
        let analysis = try await analyze(job.project, sequence: sequence, range: part.range)
        let mode = job.options.mode
        guard (mode == .copy && analysis.options.passthrough) || (mode == .remix && analysis.options.copyVideo)
        else { throw Failure(analysis.options.reason ?? wrongPicture) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieTimeScale = scale
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: analysis.video)
        video.mediaTimeScale = scale
        guard writer.canAdd(video) else { throw Failure(wrongPicture) }
        let picture = writer.inputReceiver(for: video)
        let sound: AVAssetWriterInput.SampleBufferReceiver?
        let settings = sequence.settings
        if mode == .copy, let format = analysis.audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            guard writer.canAdd(input) else { throw Failure(changedAudio) }
            sound = writer.inputReceiver(for: input)
        } else if mode == .remix && sequence.tracks.contains(where: { $0.kind == .audio && !$0.clips.isEmpty }) {
            var audioSettings: [String:Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: settings.sampleRate,
                AVNumberOfChannelsKey: settings.channels, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
            if let layout = settings.coreAudioLayout { audioSettings[AVChannelLayoutKey] = layout }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            guard writer.canAdd(input) else { throw Failure(changedAudio) }
            sound = writer.inputReceiver(for: input)
        } else { sound = nil }
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let span = analysis.sourceRange
        let start = CMTime(value: span.lowerBound,timescale: scale)
        writer.startSession(atSourceTime: start)
        let source = analysis.source.url
        async let audioWrite: Void = writeSound(job, sequence: sequence, range: part.range, source: source,
                                                span: span, to: sound)
        try await copyTrack(source, .video, span, to: picture, job: job)
        try await audioWrite
        try Task.checkCancellation()
        writer.endSession(atSourceTime: CMTime(value: span.upperBound, timescale: scale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? NLEPicture.Failure.output }
        await job.report(0.95)
    }

    private static func copyTrack(_ url: URL, _ kind: AVMediaType, _ range: Range<Int64>,
                                  to sink: AVAssetWriterInput.SampleBufferReceiver,
                                  job: NLEExportJob) async throws {
        defer { sink.finish() }
        let asset = NLEImport.restrictedAsset(url)
        guard let track = try await asset.loadTracks(withMediaType: kind).first else { throw Failure(wrongPicture) }
        let reader = try AVAssetReader(asset: asset)
        let start = CMTime(value: range.lowerBound, timescale: scale)
        let end = CMTime(value: range.upperBound, timescale: scale)
        reader.timeRange = CMTimeRange(start: start, end: end)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { throw Failure(wrongPicture) }
        let samples = reader.outputProvider(for: output)
        try reader.start()
        var cursor = start
        while true {
            if kind == .video { try await PlaybackPriority.beforePicture() }
            guard let sample = try await samples.next() else { break }
            try Task.checkCancellation()
            // The reader can return zero-sample boundary markers; they carry
            // no elementary-stream payload and must not enter the writer.
            if sample.sampleCount == 0 { continue }
            guard sample.presentationTimeStamp == cursor, sample.duration.isNumeric, sample.duration > .zero else {
                throw Failure(reordered)
            }
            cursor = CMTimeAdd(cursor, sample.duration)
            guard cursor <= end else { throw Failure(unsafeCut) }
            try await sink.append(sample)
            if kind == .video {
                await job.report(0.9 * CMTimeSubtract(cursor,start).seconds / CMTimeSubtract(end,start).seconds)
            }
        }
        guard reader.status == .completed, cursor == end else { throw reader.error ?? Failure(unsafeCut) }
    }

    private static func writeSound(_ job: NLEExportJob, sequence: NLESequence, range: Range<Int64>,
                                   source: URL, span: Range<Int64>,
                                   to sink: AVAssetWriterInput.SampleBufferReceiver?) async throws {
        guard let sink else { return }
        if job.options.mode == .copy {
            try await copyTrack(source, .audio, span, to: sink, job: job)
            return
        }
        defer { sink.finish() }
        let mixer = try NLEAudioMixer(project: job.project, sequence: sequence, range: range)
        guard let start = NLETime.sampleIndex(atOrAfter: span.lowerBound, rate: sequence.settings.sampleRate)
        else { throw Failure(changedAudio) }
        while let sample = try await mixer.nextBuffer(offsetFrames: start) {
            try Task.checkCancellation()
            try await sink.append(sample)
        }
    }
}
