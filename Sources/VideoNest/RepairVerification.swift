// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Read the staged file as a standalone movie, without VideoNest's loader
/// or any fallback decoder. Only the verified file may be made visible.
enum RepairVerification {
    enum Failure: LocalizedError {
        case timeline, tracks, picture, audio, interrupted

        var errorDescription: String? {
            switch self {
            case .timeline: "The copy could not be opened with the expected duration."
            case .tracks: "The copy did not preserve the original set of tracks."
            case .picture: "The copy did not decode all the expected video frames."
            case .audio: "The copy did not pass audio verification."
            case .interrupted: "The decoder stopped before the end of a track."
            }
        }
    }

    @concurrent static func verify(_ copy: URL, summary: RepairSummary,
                                   progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let movie = try SystemInspector.localAsset(copy)
        try await decode(movie, summary: summary, progress: progress)
    }

    /// The health check can also decode a virtual repair without writing a file.
    @concurrent static func decode(_ movie: AVURLAsset, summary: RepairSummary? = nil,
                                   progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let duration = try await movie.load(.duration).seconds
        guard try await movie.load(.isPlayable), duration.isFinite, duration > 0 else { throw Failure.timeline }
        let tracks = try await movie.load(.tracks)
        let videoTracks = tracks.filter { $0.mediaType == .video }
        guard videoTracks.count == 1, let video = videoTracks.first,
              try await video.load(.isPlayable) else { throw Failure.tracks }
        let audio = tracks.filter { $0.mediaType == .audio }
        if let summary {
            guard summary.duration.isFinite, summary.duration > 0, summary.recoveredFrames > 0,
                  abs(duration - summary.duration) < 0.25 else { throw Failure.timeline }
            let source = try SystemInspector.localAsset(summary.source)
            let originals = try await source.load(.tracks)
            guard tracks.count == originals.count,
                  zip(tracks, originals).allSatisfy({ $0.trackID == $1.trackID && $0.mediaType == $1.mediaType }),
                  !audio.isEmpty == summary.hasAudio,
                  Set(summary.audioPlans.keys).isSubset(of: audio.map(\.trackID)) else { throw Failure.tracks }
            for (output, original) in zip(tracks, originals) where output.mediaType == .audio {
                try Task.checkCancellation()
                try await compareAudio(original, output, plan: summary.audioPlans[output.trackID])
            }
        }

        let videoShare = audio.isEmpty ? 1.0 : 0.85
        let reader = try AVAssetReader(asset: movie)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        guard reader.canAdd(output) else { throw Failure.picture }
        let frames = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        var decoded = 0
        var previous = -Double.infinity
        do {
            while let frame = try await frames.next() {
                try Task.checkCancellation()
                let pts = frame.presentationTimeStamp.seconds
                guard pts.isFinite, pts >= previous,
                      frame.withUnsafeSampleBuffer({ $0.imageBuffer != nil }) else { throw Failure.picture }
                previous = pts
                decoded += 1
                if decoded.isMultiple(of: 128) {
                    let fraction = summary.map { Double(decoded) / Double($0.recoveredFrames) } ?? (pts / duration)
                    progress(videoShare * max(0, min(1, fraction)))
                }
            }
        } catch let error as AVError where error.code == .decodeFailed && decoded > 0 {
            throw Failure.interrupted
        }
        guard reader.status == .completed, decoded > 0 else { throw Failure.picture }
        if let summary, decoded != summary.recoveredFrames { throw Failure.picture }
        progress(videoShare)

        // Read each track on its own so a working default track cannot hide
        // a silent or undecodable alternate. Empty timeline edits are valid.
        for (index, track) in audio.enumerated() {
            try Task.checkCancellation()
            let sound = try AVAssetReader(asset: movie)
            let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            guard sound.canAdd(pcm), try await track.load(.isPlayable) else { throw Failure.audio }
            let buffers = sound.outputProvider(for: pcm)
            try sound.start()
            defer { sound.cancelReading() }
            var count = 0
            do {
                while let buffer = try await buffers.next() {
                    try Task.checkCancellation()
                    let samples = buffer.withUnsafeSampleBuffer { $0.numSamples }
                    guard samples > 0 else { throw Failure.audio }
                    count += 1
                    if count.isMultiple(of: 128) {
                        let position = buffer.presentationTimeStamp.seconds / duration
                        if position.isFinite {
                            let completed = (Double(index) + max(0, min(1, position))) / Double(audio.count)
                            progress(videoShare + (1 - videoShare) * completed)
                        }
                    }
                }
            } catch let error as AVError where error.code == .decodeFailed && count > 0 {
                throw Failure.interrupted
            }
            guard sound.status == .completed, count > 0 else { throw Failure.audio }
        }
        try Task.checkCancellation()
        progress(1)
    }

    /// A decodable soundtrack may still drift or start too early if an edit
    /// was dropped. Compare untouched tracks to their original mappings and
    /// corrected tracks to the empty edits planned from the AAC packet table.
    private static func compareAudio(_ original: AVAssetTrack, _ output: AVAssetTrack,
                                     plan: AVCAudioTiming.Plan?) async throws {
        let segments = try await output.load(.segments)
        guard let plan else {
            let input = try await original.load(.segments)
            guard input.count == segments.count else { throw Failure.audio }
            for (a, b) in zip(input, segments) {
                guard a.isEmpty == b.isEmpty, a.timeMapping.target == b.timeMapping.target,
                      a.isEmpty || a.timeMapping.source == b.timeMapping.source else { throw Failure.audio }
            }
            return
        }
        let sourceEnd = try await original.load(.timeRange).end.seconds
        let end = try await output.load(.timeRange).end.seconds
        // AVFoundation can trim the initial AAC priming from the unedited
        // source and from the first media span, but not from later gap ends.
        func matches(_ actual: Double, _ expected: Double, allowTrim: Bool = false) -> Bool {
            abs(actual - expected) <= plan.tick ||
                (allowTrim && abs(actual + plan.priming - expected) <= plan.tick)
        }
        guard matches(end, plan.end), matches(sourceEnd, plan.sourceEnd, allowTrim: true),
              segments.count == 2 + 2 * plan.gaps.count,
              segments[0].isEmpty, matches(segments[0].timeMapping.target.end.seconds, plan.priming),
              !segments[1].isEmpty else { throw Failure.audio }
        for (index, gap) in plan.gaps.enumerated() {
            let silence = segments[2 + 2 * index]
            let next = segments[3 + 2 * index]
            guard silence.isEmpty, !next.isEmpty,
                  matches(silence.timeMapping.target.start.seconds, gap.lowerBound, allowTrim: index == 0),
                  matches(silence.timeMapping.target.end.seconds, gap.upperBound),
                  matches(next.timeMapping.target.start.seconds, gap.upperBound) else { throw Failure.audio }
        }
    }
}
