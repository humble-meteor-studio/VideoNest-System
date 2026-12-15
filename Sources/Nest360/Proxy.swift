// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation
import VideoToolbox

// Only used during a drag. Neither timeline limits nor final frames come from the proxy.
public actor ScrubProxy {
  private let track: AVAssetTrack
  private let generator: AVSampleBufferGenerator
  private let decoder: VTDecompressionSession
  private let pool: CVPixelBufferPool
  private let count: Int

  public init?(master: URL, count: Int) async {
    guard !Task.isCancelled, count > 1, count <= 2_600_000,
      let m = master.lastPathComponent.wholeMatch(
        of: /VID_([0-9]{8}_[0-9]{6})_00_([0-9]+)\.(?:insv|INSV)/)
    else { return nil }
    let proxy = master.deletingLastPathComponent().appendingPathComponent(
      "LRV_\(m.1)_11_\(m.2).\(master.pathExtension)")
    // ONE R records the same calibration and initial IMU samples in both files.
    guard let rv = try? proxy.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
      rv.isRegularFile == true, rv.isSymbolicLink == false,
      let original = try? Calibration(master), let low = try? Calibration(proxy),
      original.first.centerRadius == low.first.centerRadius,
      original.second.centerRadius == low.second.centerRadius,
      original.first.rotation == low.first.rotation,
      original.second.rotation == low.second.rotation, original.level == low.level
    else { return nil }
    let asset = AVURLAsset(url: proxy, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    guard let video = try? await asset.loadTracks(withMediaType: .video), video.count == 1,
      let track = video.first, let format = try? await track.load(.formatDescriptions).first,
      format.mediaSubType == .h264, format.dimensions.width == 736, format.dimensions.height == 368,
      track.makeSampleCursorAtFirstSampleInDecodeOrder()?.presentationTimeStamp == .zero,
      track.makeSampleCursorAtLastSampleInDecodeOrder()?.presentationTimeStamp == pts(count - 1),
      !Task.isCancelled
    else { return nil }

    // Reject a similarly named recording even when its dimensions and duration match.
    let full = AVURLAsset(url: master, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    guard let reference = try? await Self.audioSamples(full, count),
      let other = try? await Self.audioSamples(asset, count),
      reference == other, !Task.isCancelled
    else { return nil }

    let fullRange = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    let formatAttributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: fullRange,
      kCVPixelBufferMetalCompatibilityKey: true,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
    ]
    var half = formatAttributes
    half[kCVPixelBufferWidthKey] = 368
    half[kCVPixelBufferHeightKey] = 368
    var bufferPool: CVPixelBufferPool?
    var session: VTDecompressionSession?
    let spec =
      [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
    guard CVPixelBufferPoolCreate(nil, nil, half as CFDictionary, &bufferPool) == 0,
      let bufferPool,
      VTDecompressionSessionCreate(
        allocator: nil, formatDescription: format,
        decoderSpecification: spec, imageBufferAttributes: formatAttributes as CFDictionary,
        outputCallback: nil, decompressionSessionOut: &session) == 0, let session
    else { return nil }
    self.count = count
    self.track = track
    self.pool = bufferPool
    self.generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
    self.decoder = session
  }

  isolated deinit { VTDecompressionSessionInvalidate(decoder) }

  static func audioSamples(_ asset: AVURLAsset, _ count: Int) async throws -> [Data] {
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw PreviewError.invalid
    }
    let generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
    return try [count / 4, count / 2, count * 3 / 4].map { n in
      try Task.checkCancellation()
      guard let cursor = track.makeSampleCursor(presentationTimeStamp: pts(n)) else {
        throw PreviewError.invalid
      }
      let sample = try generator.makeSampleBuffer(for: AVSampleBufferRequest(start: cursor))
      guard let block = sample.dataBuffer, (1...8192).contains(block.dataLength) else {
        throw PreviewError.invalid
      }
      var data = Data(count: block.dataLength)
      let status = data.withUnsafeMutableBytes { p in
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: p.count, destination: p.baseAddress!)
      }
      guard status == 0 else { throw PreviewError.invalid }
      return data
    }
  }

  // Only the final synchronous decode can write this holder. Preroll callbacks
  // never access its contents, even if they arrive after cancellation.
  private final class Output: @unchecked Sendable { var image: CVPixelBuffer? }

  public func frame(_ n: Int) throws -> Pair {
    try Task.checkCancellation()
    guard (0..<count).contains(n), let c = track.makeSampleCursor(presentationTimeStamp: pts(n))
    else { throw PreviewError.invalid }
    var first = n
    while !c.currentSampleSyncInfo.sampleIsFullSync.boolValue {
      guard first > 0, n - first < 15, c.stepInDecodeOrder(byCount: -1) == -1 else {
        throw PreviewError.invalid
      }
      first -= 1
    }
    let out = Output()
    var finished = false
    defer {
      // Keep outstanding work bounded to one GOP when interrupted.
      if !finished { VTDecompressionSessionWaitForAsynchronousFrames(decoder) }
    }
    for i in first...n {
      try Task.checkCancellation()
      let b = try generator.makeSampleBuffer(for: AVSampleBufferRequest(start: c))
      guard b.numSamples == 1, b.presentationTimeStamp == pts(i) else { throw PreviewError.invalid }
      let flags: VTDecodeFrameFlags =
        i == n ? [] : [._DoNotOutputFrame, ._EnableAsynchronousDecompression]
      let status = VTDecompressionSessionDecodeFrame(
        decoder, sampleBuffer: b, flags: flags, infoFlagsOut: nil
      ) {
        rc, _, image, time, _ in
        if i == n && rc == 0 && time == pts(n) { out.image = image }
      }
      guard status == 0, i == n || c.stepInDecodeOrder(byCount: 1) == 1 else {
        throw PreviewError.invalid
      }
    }
    finished = true
    try Task.checkCancellation()
    guard let source = out.image, CVPixelBufferGetWidth(source) == 736,
      CVPixelBufferGetHeight(source) == 368,
      CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      CVPixelBufferLockBaseAddress(source, .readOnly) == 0
    else { throw PreviewError.invalid }
    defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
    return try Pair(left: half(source, side: 0, index: n), right: half(source, side: 1, index: n))
  }

  private func half(_ source: CVPixelBuffer, side: Int, index: Int) throws -> Frame {
    var pixel: CVPixelBuffer?
    let limit = [kCVPixelBufferPoolAllocationThresholdKey: 12] as CFDictionary
    guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &pixel) == 0,
      let pixel, CVPixelBufferLockBaseAddress(pixel, []) == 0
    else { throw PreviewError.invalid }
    defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
    if let matrix = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, nil) {
      CVBufferSetAttachment(pixel, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
    }
    // Both NV12 planes occupy 368 bytes per eye per row. UV has half as many rows.
    for plane in 0...1 {
      let stride = CVPixelBufferGetBytesPerRowOfPlane(source, plane)
      let destStride = CVPixelBufferGetBytesPerRowOfPlane(pixel, plane)
      guard let src = CVPixelBufferGetBaseAddressOfPlane(source, plane),
        let dst = CVPixelBufferGetBaseAddressOfPlane(pixel, plane),
        stride >= 736, destStride >= 368
      else { throw PreviewError.invalid }
      for row in 0..<(368 >> plane) {
        memcpy(dst.advanced(by: row * destStride), src.advanced(by: row * stride + side * 368), 368)
      }
    }
    return Frame(image: pixel, index: index)
  }
}
