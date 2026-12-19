// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// The preview cache contains pictures only. Audio and final export continue
/// to use the verified source. Bake orientation exactly once through the same
/// renderer used in Edit, at original presentation ticks (including VFR).
enum NLEProxyWriter {
    /// Generated copies bake the source transform. External copies may
    /// instead carry it as metadata, so compare displayed dimensions.
    @concurrent static func checkLayout(_ source: NLESource, _ proxy: NLESource) async throws {
        func display(_ url: URL) async throws -> CGSize {
            guard let track = try await NLEImport.restrictedAsset(url).loadTracks(withMediaType: .video).first
            else { throw NLEImport.Failure.proxy }
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let value = CGRect(origin: .zero, size: size).applying(transform)
            guard value.width.isFinite, value.height.isFinite, value.width > 0, value.height > 0
            else { throw NLEImport.Failure.proxy }
            return value.size
        }
        let a = try await display(source.url), b = try await display(proxy.url)
        let ratio = max(b.width, b.height) / max(a.width, a.height)
        guard abs(a.width * ratio - b.width) <= 1.01, abs(a.height * ratio - b.height) <= 1.01
        else { throw NLEImport.Failure.proxy }
    }

    @concurrent static func write(_ source: NLESource, to url: URL, check: @Sendable () throws -> Void,
                                  progress: @Sendable (Double) async -> Void) async throws {
        let asset = NLEImport.restrictedAsset(source.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NLEProxyCache.Failure.unsupported
        }
        let (size, transform, descriptions) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let oriented = CGRect(origin: .zero, size: size).applying(transform)
        guard oriented.width.isFinite, oriented.height.isFinite, oriented.width > 0, oriented.height > 0,
              !NLEImport.ColorInfo(descriptions).alpha else { throw NLEProxyCache.Failure.unsupported }
        let scale = min(1, 960 / max(oriented.width, oriented.height))
        let width = Int((oriented.width * scale / 2).rounded()) * 2
        let height = Int((oriented.height * scale / 2).rounded()) * 2
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let sequence = NLESequence(name: "Proxy", settings: NLESettings(width: width, height: height),
                                   tracks: [.init(name: "V1", kind: .video, clips: [clip])])
        let project = NLEProject(sources: [source], sequences: [sequence])
        let picture = try NLEPicture(project, sequenceID: sequence.id)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_600_000,
                AVVideoMaxKeyFrameIntervalKey: 12,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        writer.movieTimeScale = CMTimeScale(NLETime.scale)
        video.mediaTimeScale = writer.movieTimeScale
        guard writer.canAdd(video) else { throw NLEPicture.Failure.format }
        var attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
            size: .init(width: width, height: height), compatibility: .metalTexture)
        attributes.backing = .ioSurface
        let pixels = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: attributes)
        try Task.checkCancellation()
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = pixels.pixelBufferPool else { throw NLEPicture.Failure.output }
        for (index, time) in source.presentationTimes.enumerated() {
            try await PlaybackPriority.beforePicture()
            if index.isMultiple(of: 12) {
                try check()
                await progress(0.95 * Double(index) / Double(source.presentationTimes.count))
            }
            let frame = try await picture.buffer(at: time, pool: pool)
            try await pixels.append(frame, with: CMTime(value: time, timescale: writer.movieTimeScale))
        }
        pixels.finish()
        try Task.checkCancellation()
        writer.endSession(atSourceTime: CMTime(value: source.duration, timescale: writer.movieTimeScale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? NLEPicture.Failure.output }
    }
}
