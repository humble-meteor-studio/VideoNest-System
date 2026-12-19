// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation
import VideoToolbox

public let frameRate = 30000.0 / 1001.0
public func pts(_ n: Int) -> CMTime { CMTime(value: Int64(n) * 1001, timescale: 30000) }

// Single-writer result per sample. Only read after the synchronous callback or
// after VideoToolbox has drained all callbacks for the batch.
private final class ResultBuffer: @unchecked Sendable {
  var image: CVPixelBuffer?
}
public struct Frame: @unchecked Sendable {
  public let image: CVPixelBuffer
  public let index: Int
}

public struct Pair: Sendable {
  public let left: Frame
  public let right: Frame
  public var index: Int { left.index }
}

private actor Reader {
  let count: Int
  let track: AVAssetTrack
  let generator: AVSampleBufferGenerator
  let decoder: VTDecompressionSession
  private var cursor: AVSampleCursor?
  private var next = 0
  // Only immutable hardware buffers. Two adjacent frames in normal playback,
  // up to four when refilling on a backwards step (~48 MiB per lens).
  private var recent = [Frame]()
  private var lastRequest: Int?

  init(_ url: URL) async throws {
    let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    let video = try await asset.loadTracks(withMediaType: .video)
    guard video.count == 1, let v = video.first,
      let format = try await v.load(.formatDescriptions).first,
      format.mediaSubType == .h264, format.dimensions.width == 2880,
      format.dimensions.height == 2880,
      let last = v.makeSampleCursorAtLastSampleInDecodeOrder(),
      (0...86400).contains(last.presentationTimeStamp.seconds)
    else { throw PreviewError.unsupported }
    count = Int((last.presentationTimeStamp.seconds * frameRate).rounded()) + 1
    guard last.presentationTimeStamp == pts(count - 1), count > 1 else {
      throw PreviewError.unsupported
    }
    track = v
    generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
    let spec =
      [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
    let config =
      [
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        kCVPixelBufferMetalCompatibilityKey: true,
      ] as CFDictionary
    var session: VTDecompressionSession?
    let status = VTDecompressionSessionCreate(
      allocator: nil, formatDescription: format, decoderSpecification: spec,
      imageBufferAttributes: config, outputCallback: nil, decompressionSessionOut: &session)
    guard status == 0, let session else {
      throw PreviewError("Hardware decoding is unavailable on this Mac.")
    }
    decoder = session
  }

  isolated deinit { VTDecompressionSessionInvalidate(decoder) }

  func frame(_ index: Int) throws -> Frame {
    try Task.checkCancellation()
    guard (0..<count).contains(index) else { throw PreviewError.unsupported }
    if let hit = recent.first(where: { $0.index == index }) {
      lastRequest = index
      return hit
    }
    let reversing = lastRequest == index + 1
    let limit = reversing ? 4 : 2
    let firstKept = index - limit + 1
    recent.removeAll { $0.index < firstKept || $0.index >= index }

    if cursor == nil || index < next || index - next >= 15 {
      guard let c = track.makeSampleCursor(presentationTimeStamp: pts(index)) else {
        throw PreviewError.unsupported
      }
      cursor = nil
      next = index
      while !c.currentSampleSyncInfo.sampleIsFullSync.boolValue {
        guard next > 0, index - next < 120, c.stepInDecodeOrder(byCount: -1) == -1 else {
          throw PreviewError.unsupported
        }
        next -= 1
      }
      cursor = c
    }
    guard let c = cursor else { throw PreviewError.unsupported }

    // A restart from a keyframe can regenerate our cached predecessor.
    let restart = next
    recent.removeAll { $0.index >= restart }

    // Keep at most five requests in flight. Drop preroll output outside the
    // short stepping window. A cancelled batch must drain before the next seek.
    var pending = false
    var completed = false
    defer {
      if pending { VTDecompressionSessionWaitForAsynchronousFrames(decoder) }
      if !completed { cursor = nil }
    }
    var outputs = [(Int, ResultBuffer)]()
    while next <= index {
      try Task.checkCancellation()
      let end = min(index, next + 4)
      let asynchronous = end > next
      for n in next...end {
        try Task.checkCancellation()
        try autoreleasepool {
          let sample = try generator.makeSampleBuffer(for: AVSampleBufferRequest(start: c))
          guard sample.presentationTimeStamp == pts(n), sample.numSamples == 1 else {
            throw PreviewError.unsupported
          }
          var flags: VTDecodeFrameFlags = asynchronous ? [._EnableAsynchronousDecompression] : []
          let out = ResultBuffer()
          if n < firstKept {
            flags.insert(._DoNotOutputFrame)
          } else {
            outputs.append((n, out))
          }
          if asynchronous { pending = true }
          let rc = VTDecompressionSessionDecodeFrame(
            decoder, sampleBuffer: sample, flags: flags, infoFlagsOut: nil
          ) { status, _, image, time, _ in
            if status == noErr && time == pts(n) { out.image = image }
          }
          guard rc == noErr else { throw PreviewError("Unable to submit a lens frame.") }
        }
        next = n + 1
        if next == count || c.stepInDecodeOrder(byCount: 1) != 1 {
          cursor = nil
          guard n == index else { throw PreviewError.unsupported }
        }
      }
      if pending {
        let status = VTDecompressionSessionWaitForAsynchronousFrames(decoder)
        pending = false
        guard status == noErr else { throw PreviewError("Unable to complete a lens frame.") }
      }
    }
    try Task.checkCancellation()
    for (n, out) in outputs {
      guard let pixel = out.image, CVPixelBufferGetWidth(pixel) == 2880,
        CVPixelBufferGetHeight(pixel) == 2880,
        CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      else { throw PreviewError("A lens frame could not be decoded.") }
      recent.append(Frame(image: pixel, index: n))
    }
    guard let result = recent.last, result.index == index else { throw PreviewError.unsupported }
    lastRequest = index
    completed = true
    return result
  }
}

public struct Movie: Sendable {
  private let a: Reader
  private let b: Reader
  public let count: Int
  public let calibration: Calibration
  public let masterURL: URL
  // During interactive browsing, one lens can start decoding while the other
  // is still setting up its session. Reader.frame retains this exact frame.
  private static func openLens(_ url: URL, first: Int?) async throws -> Reader {
    let reader = try await Reader(url)
    try Task.checkCancellation()
    if let first, first >= 0, first < reader.count {
      _ = try await reader.frame(first)
    }
    return reader
  }

  public init(_ url: URL, preparing first: Int? = nil) async throws {
    let recording = try Recording(url)
    masterURL = recording.a
    try Task.checkCancellation()
    async let left = Self.openLens(recording.a, first: first)
    async let right = Self.openLens(recording.b, first: first)
    calibration = try Calibration(recording.a)
    (a, b) = try await (left, right)
    try Task.checkCancellation()
    guard abs(a.count - b.count) <= 1 else {
      throw PreviewError("These two lenses have different timelines.")
    }
    count = min(a.count, b.count)
  }
  public func frame(_ n: Int) async throws -> Pair {
    async let left = a.frame(n)
    async let right = b.frame(n)
    let result = try await Pair(left: left, right: right)
    try Task.checkCancellation()
    return result
  }
}
