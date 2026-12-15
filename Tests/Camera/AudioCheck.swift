// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation

@main struct AudioCheck {
  @MainActor static func main() async {
    do { try await run() } catch {
      print("FAIL", (error as NSError).domain, (error as NSError).code)
      if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError {
        print(underlying.domain, underlying.code)
      }
      exit(1)
    }
  }

  // Check decoded PCM, not merely player position. No file paths or audio data are written.
  @MainActor static func pcm(_ asset: AVAsset, at frame: Int) async throws -> (Double, [Int16]) {
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw PreviewError.unsupported
    }
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: pts(frame), duration: CMTime(value: 1, timescale: 5))
    let out = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ])
    guard reader.canAdd(out) else { throw PreviewError.unsupported }
    let provider = reader.outputProvider(for: out)
    try reader.start()
    defer { reader.cancelReading() }
    var start: Double?
    var samples = [Int16]()
    while let chunk = try await provider.next() {
      if start == nil { start = chunk.presentationTimeStamp.seconds }
      let segment = try chunk.withUnsafeSampleBuffer { buffer -> [Int16] in
        guard let block = buffer.dataBuffer else { throw PreviewError.unsupported }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, length <= 96000, length % 4 == 0 else { throw PreviewError.unsupported }
        var segment = [Int16](repeating: 0, count: length / 2)
        let rc = segment.withUnsafeMutableBytes { p in
          CMBlockBufferCopyDataBytes(
            block, atOffset: 0, dataLength: length, destination: p.baseAddress!)
        }
        guard rc == 0 else { throw PreviewError.unsupported }
        return segment
      }
      samples += segment
    }
    guard let start, samples.count > 10000 else { throw PreviewError.unsupported }
    return (start, samples)
  }

  @MainActor static func run() async throws {
    guard CommandLine.arguments.count == 2 else { throw PreviewError.unsupported }
    let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard urls.count == 4 else { throw PreviewError.unsupported }
    let counts = [6783, 281, 53974, 28933]
    for (i, url) in urls.enumerated() {
      let n = counts[i]
      let clock = try await AudioClock.open(url, count: n)
      clock.muted = true
      defer { clock.close() }
      for k in [0, n / 2, n / 4, 3 * n / 4, n - 5, n - 1] {
        let start = ProcessInfo.processInfo.systemUptime
        try await clock.start(at: k)
        let dt = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let actual = clock.seconds
        let offset = (actual - pts(k).seconds) * 1000
        let begin = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for: .milliseconds(220))
        let elapsed = ProcessInfo.processInfo.systemUptime - begin
        let t = clock.seconds
        let drift = (t - min(pts(n).seconds, actual + elapsed)) * 1000
        print(
          "sample", i + 1, "frame", k, "start_ms", Int(dt.rounded()), "offset_ms",
          Int(offset.rounded()), "delta_ms", Int(drift.rounded()), "running", clock.isRunning)
        guard clock.muted, abs(offset) < 40, abs(drift) < 40, clock.isRunning == (k < n - 5) else {
          throw PreviewError.unsupported
        }
        clock.pause()
        let paused = clock.seconds
        try await Task.sleep(for: .milliseconds(25))
        guard clock.seconds == paused && !clock.isRunning else { throw PreviewError.unsupported }
      }
      let reference = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
      guard let isolated = clock.timeline.copy() as? AVAsset,
        try await isolated.loadTracks(withMediaType: .video).isEmpty else {
        throw PreviewError.unsupported
      }
      for k in [0, n / 2, n - 12] {
        let a = try await pcm(reference, at: k)
        let b = try await pcm(clock.timeline, at: k)
        var xy = 0.0
        var xx = 0.0
        var yy = 0.0
        for (x, y) in zip(a.1, b.1) {
          xy += Double(x) * Double(y)
          xx += Double(x) * Double(x)
          yy += Double(y) * Double(y)
        }
        let corr = xy / sqrt(xx * yy)
        print("sample", i + 1, "frame", k, "PCM_corr", corr, "start_delta_ms", 1000 * (b.0 - a.0))
        guard corr > 0.99, abs(a.0 - b.0) < 1.1 / 48000 else { throw PreviewError.unsupported }
      }
      if i == 2 {
        try await clock.start(at: n / 2)
        let t0 = clock.seconds
        let host = ProcessInfo.processInfo.systemUptime
        var maxDelta = 0.0
        for _ in 0..<120 {
          try await Task.sleep(for: .milliseconds(100))
          maxDelta = max(
            maxDelta, abs(clock.seconds - t0 - (ProcessInfo.processInfo.systemUptime - host)))
        }
        print("clock_elapsed_s", clock.seconds - t0, "max_delta_ms", maxDelta * 1000)
        guard maxDelta < 0.040 else { throw PreviewError.unsupported }
        clock.pause()
      }
      let stale = Task { try await clock.start(at: 0) }
      try await Task.sleep(for: .milliseconds(1))
      try await clock.start(at: n / 2)
      _ = await stale.result
      try await Task.sleep(for: .milliseconds(100))
      guard abs(clock.seconds - pts(n / 2).seconds - 0.1) < 0.05, clock.isRunning else {
        throw PreviewError.unsupported
      }
      clock.pause()
      let closing = Task { try await clock.start(at: n / 3) }
      try await Task.sleep(for: .milliseconds(1))
      clock.close()
      _ = await closing.result
      guard !clock.isRunning else { throw PreviewError.unsupported }
      print("sample", i + 1, "overlap/close OK")
    }
    print("PASS")
  }
}
