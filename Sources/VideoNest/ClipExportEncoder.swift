// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

extension ClipExport {
    /// Apple's medium and low presets can also downscale. Drive the native
    /// encoder with an average bitrate so quality and resolution stay separate.
    static func encode(_ source: AVComposition, rendering: AVVideoComposition, bitrate: Bitrate,
                       type: AVFileType, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let duration = try await source.load(.duration)
        let picture = try await source.loadTracks(withMediaType: .video)
        let sound = try await source.loadTracks(withMediaType: .audio)
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        let image = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(rendering.renderSize.width),
            AVVideoHeightKey: Int(rendering.renderSize.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate.video]
        ])
        guard writer.canAdd(image), !rendering.instructions.isEmpty else { throw Failure.combination }
        let output = writer.inputReceiver(for: image)
        let audioReader: AVAssetReader?
        let audio: Stream?
        if !sound.isEmpty {
            let reader = try AVAssetReader(asset: source)
            audioReader = reader
            let pcm = AVAssetReaderAudioMixOutput(audioTracks: sound, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            let aac = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: bitrate.audio
            ])
            guard reader.canAdd(pcm), writer.canAdd(aac) else { throw Failure.audio }
            audio = Stream(input: reader.outputProvider(for: pcm), output: writer.inputReceiver(for: aac))
        } else {
            audioReader = nil
            audio = nil
        }

        try Task.checkCancellation()
        try audioReader?.start()
        defer { audioReader?.cancelReading() }
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        // The muxer can block either receiver while waiting for the other.
        // Finish on every path, including cancellation during a long render.
        async let audioWrite: Void? = audio?.writeAudio()
        do {
            defer { output.finish() }
            // A single composition reader can stall at source format changes.
            // Read one segment at a time on the original composition clock.
            // Keep the writer and audio mix continuous across every cut.
            for instruction in rendering.instructions {
                try Task.checkCancellation()
                let reader = try AVAssetReader(asset: source)
                reader.timeRange = instruction.timeRange
                let frames = AVAssetReaderVideoCompositionOutput(videoTracks: picture, videoSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
                frames.videoComposition = rendering
                guard reader.canAdd(frames) else { throw Failure.combination }
                let video = Stream(input: reader.outputProvider(for: frames), output: output)
                try reader.start()
                defer { reader.cancelReading() }
                try await video.write { seconds in progress(min(0.9, max(0, 0.9 * seconds / duration.seconds))) }
                guard reader.status == .completed else { throw reader.error ?? Failure.verify }
            }
        }
        _ = try await audioWrite
        try Task.checkCancellation()
        if let reader = audioReader, reader.status != .completed { throw reader.error ?? Failure.verify }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.verify }
    }

    private struct Stream {
        let input: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        let output: AVAssetWriterInput.SampleBufferReceiver

        func writeAudio() async throws {
            defer { output.finish() }
            try await write { _ in }
        }

        func write(_ progress: (Double) -> Void) async throws {
            var count = 0
            while true {
                try Task.checkCancellation()
                guard let next = try await input.next() else { break }
                try Task.checkCancellation()
                try await output.append(next)
                count += 1
                if count.isMultiple(of: 8) { progress(next.presentationTimeStamp.seconds) }
            }
            guard count > 0 else { throw Failure.verify }
        }
    }
}
