// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AVFoundation
import Darwin
import Metal

/// Render a rectilinear view straight from the matching original lens pair.
/// Use an independent Movie so the preview's decode cursor stays untouched.
enum StudioExport {
  private static let width = 1280
  private static let height = 720
  private static let renderError = PreviewError("Cannot render the original lens pair. Check Metal and try again.")
  private static let soundError = PreviewError("Cannot read the original audio for this interval.")
  private static let writeError = PreviewError("Could not save this view. Check available disk space and permissions.")
  private static let invalid = PreviewError("The exported movie failed its picture or audio checks.")

  @concurrent static func save(
    take: Take, frames: Range<Int>, direction: @escaping @Sendable (Int) -> Direction,
    motion: MotionTrack? = nil, shader: URL, to url: URL, progress: @escaping @Sendable (Double) -> Void
  ) async throws {
    try Task.checkCancellation()
    guard take.reviewable, let master = take.master, !frames.isEmpty, frames.lowerBound >= 0,
      frames.upperBound <= take.count
    else { throw PreviewError("Choose an interval in a complete ONE R recording.") }
    try await TakeScan.revalidate(take)
    let movie = try await Movie(master)
    guard movie.count == take.count else { throw PreviewError.unsupported }
    let renderer = try Renderer(shader: shader)
    let destination = try MovieDestination(url, extension: "mov")
    try await encode(
      movie, frames: frames, direction: direction, motion: motion,
      renderer: renderer, to: destination.temporary, progress: progress)
    try Task.checkCancellation()
    try destination.seal()
    try await verify(destination.temporary, count: frames.count)
    try await TakeScan.revalidate(take)
    try destination.publish()
    progress(1)
  }

  /// The writer accepts both tracks on the camera clock, then rebases at
  /// startSession. Decode only the selected audio interval to avoid carrying
  /// original compressed packets, camera metadata or hidden pre-roll.
  private static func encode(
    _ movie: Movie, frames: Range<Int>, direction: (Int) -> Direction, motion: MotionTrack?,
    renderer: Renderer, to url: URL, progress: @Sendable (Double) -> Void
  ) async throws {
    let source = AVURLAsset(url: movie.masterURL, options: [
      AVURLAssetOverrideMIMETypeKey: "video/mp4",
      AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
    ])
    let interval = CMTimeRange(start: pts(frames.lowerBound), end: pts(frames.upperBound))
    guard let track = try await source.loadTracks(withMediaType: .audio).first,
      let format = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription,
      (1...2).contains(format.mChannelsPerFrame), format.mSampleRate > 0
    else { throw soundError }
    let reader = try AVAssetReader(asset: source)
    reader.timeRange = interval
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
    ])
    guard reader.canAdd(output) else { throw soundError }
    let samples = reader.outputProvider(for: output)
    try reader.start()
    defer { reader.cancelReading() }

    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: 8_000_000, AVVideoAllowFrameReorderingKey: false,
        AVVideoExpectedSourceFrameRateKey: frameRate, AVVideoMaxKeyFrameIntervalKey: 60,
      ],
    ])
    video.mediaTimeScale = 30000
    writer.movieTimeScale = 30000
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
      AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.mSampleRate,
      AVNumberOfChannelsKey: format.mChannelsPerFrame, AVEncoderBitRateKey: 128_000,
    ])
    guard writer.canAdd(video), writer.canAdd(audio) else { throw writeError }
    var attributes = CVPixelBufferCreationAttributes(
      pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
      size: .init(width: width, height: height), compatibility: .metalTexture)
    attributes.backing = .ioSurface
    let pixels = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: attributes)
    let sound = writer.inputReceiver(for: audio)
    try writer.start()
    defer { if writer.status == .writing { writer.cancelWriting() } }
    writer.startSession(atSourceTime: interval.start)
    guard let pool = pixels.pixelBufferPool else { throw writeError }

    // A receiver can wait for the other track while the muxer interleaves
    // packets. Drain the tracks independently and always close both inputs.
    async let audioWrite: Void = appendAudio(samples, sound)
    do {
      defer { pixels.finish() }
      for index in frames {
        try Task.checkCancellation()
        let pair = try await movie.frame(index)
        let buffer = try autoreleasepool {
          try render(pair, movie.calibration, direction(index), motion, renderer, pool)
        }
        try await pixels.append(buffer, with: pts(index))
        progress(0.94 * Double(index - frames.lowerBound + 1) / Double(frames.count))
      }
    }
    try await audioWrite
    guard reader.status == .completed else { throw soundError }
    writer.endSession(atSourceTime: interval.end)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? writeError }
  }

  private static func appendAudio(
    _ samples: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>,
    _ sound: AVAssetWriterInput.SampleBufferReceiver
  ) async throws {
    defer { sound.finish() }
    var received = false
    while let next = try await samples.next() {
      try Task.checkCancellation()
      try await sound.append(next)
      received = true
    }
    if !received { throw soundError }
  }

  private static func render(
    _ pair: Pair, _ calibration: Calibration, _ view: Direction, _ motion: MotionTrack?,
    _ gpu: Renderer, _ pool: CVMutablePixelBuffer.Pool
  ) throws -> CVReadOnlyPixelBuffer {
    guard view.yaw.isFinite, (-90...90).contains(view.pitch), (30...115).contains(view.fov)
    else { throw PreviewError("Choose a supported viewing direction and field of view.") }
    let surfaces = try Surfaces(pair, calibration, cache: gpu.cache)
    let buffer = try pool.makeMutablePixelBuffer()
    try buffer.withUnsafeBuffer { raw in
      var wrapped: CVMetalTexture?
      let usage = [kCVMetalTextureUsage: MTLTextureUsage.renderTarget.rawValue] as CFDictionary
      guard CVMetalTextureCacheCreateTextureFromImage(
        nil, gpu.cache, raw, usage, .bgra8Unorm, width, height, 0, &wrapped) == kCVReturnSuccess,
        let wrapped, let target = CVMetalTextureGetTexture(wrapped)
      else { throw renderError }
      let command = try gpu.encode(surfaces, direction: view, target: target, mode: .single, motion: motion)
      command.commit()
      command.waitUntilCompleted()
      withExtendedLifetime(wrapped) {}
      guard command.status == .completed else { throw renderError }
    }
    return CVReadOnlyPixelBuffer(buffer)
  }

  private static func verify(_ url: URL, count: Int) async throws {
    let result = AVURLAsset(url: url, options: [
      AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
      AVURLAssetPreferPreciseDurationAndTimingKey: true,
    ])
    let (playable, tracks, duration) = try await result.load(.isPlayable, .tracks, .duration)
    guard playable, tracks.count == 2, abs(duration.seconds - pts(count).seconds) < 0.002,
      let picture = tracks.first(where: { $0.mediaType == .video }),
      let sound = tracks.first(where: { $0.mediaType == .audio }),
      try await picture.load(.naturalSize) == CGSize(width: width, height: height),
      try await sound.load(.isDecodable),
      abs(try await sound.load(.timeRange).duration.seconds - duration.seconds) < 0.1,
      let cursor = picture.makeSampleCursorAtFirstSampleInDecodeOrder(),
      cursor.presentationTimeStamp == .zero,
      cursor.stepInDecodeOrder(byCount: Int64(count)) == Int64(count - 1),
      cursor.presentationTimeStamp == pts(count - 1)
    else { throw invalid }
    let generator = AVAssetImageGenerator(asset: result)
    generator.maximumSize = CGSize(width: 128, height: 72)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    for index in [0, count / 2, count - 1] {
      try Task.checkCancellation()
      _ = try await generator.image(at: pts(index))
    }
  }
}
