// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Foundation

func fingerprint(_ p: Pair) throws -> UInt64 {
  var h: UInt64 = 0
  for source in [p.left, p.right] {
    guard source.index == p.index, CVPixelBufferLockBaseAddress(source.image, .readOnly) == 0 else {
      throw PreviewError.invalid
    }
    defer { CVPixelBufferUnlockBaseAddress(source.image, .readOnly) }
    for plane in 0...1 {
      let strideY = CVPixelBufferGetBytesPerRowOfPlane(source.image, plane)
      let data = CVPixelBufferGetBaseAddressOfPlane(source.image, plane)!.assumingMemoryBound(
        to: UInt8.self)
      for y in stride(from: 0, to: CVPixelBufferGetHeightOfPlane(source.image, plane), by: 41) {
        for x in stride(from: 0, to: 2880, by: 37) { h = h &* 131 &+ UInt64(data[y * strideY + x]) }
      }
    }
  }
  return h
}

@main struct Latency {
  static func main() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let files = try FileManager.default.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: nil
    ).filter {
      $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv"
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard files.count == 4 else { throw PreviewError.invalid }
    print("sample kind index ms fingerprint")
    for (i, u) in files.enumerated() {
      let start = ProcessInfo.processInfo.systemUptime
      let movie = try await Movie(u)
      let n = movie.count
      func time(_ k: String, _ j: Int, from explicit: Double? = nil) async throws {
        let t = explicit ?? ProcessInfo.processInfo.systemUptime
        let pair = try await movie.frame(j)
        let ms = (ProcessInfo.processInfo.systemUptime - t) * 1000
        guard pair.index == j else { throw PreviewError.invalid }
        print(i + 1, k, j, String(format: "%.3f", ms), try fingerprint(pair))
      }
      try await time("open", 0, from: start)
      for j in [n / 2, n - 1, 0, n / 4, 3 * n / 4, 2, n - 2, n / 5, n / 3, 2 * n / 3, 1, n / 2 + 7]
      { try await time("jump", j) }
      for j in 1...30 { try await time("back", n / 2 + 7 - j) }
      for j in 1...30 { try await time("forward", n / 2 - 23 + j) }
      for j in 1...60 { try await time("stream", n / 2 + 7 + j) }
    }
  }
}
