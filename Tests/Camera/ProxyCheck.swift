// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreVideo
import Foundation
import MetalKit

func times(_ t: Double) -> String { String(format: "%.2f", t * 1000) }
func diff(_ a: Frame, _ b: Frame) -> Double {
  let x = a.image
  let y = b.image
  CVPixelBufferLockBaseAddress(x, .readOnly)
  CVPixelBufferLockBaseAddress(y, .readOnly)
  defer {
    CVPixelBufferUnlockBaseAddress(x, .readOnly)
    CVPixelBufferUnlockBaseAddress(y, .readOnly)
  }
  var error = 0.0
  for p in 0...1 {
    let n = CVPixelBufferGetHeightOfPlane(x, p)
    let m = CVPixelBufferGetHeightOfPlane(y, p)
    let s = CVPixelBufferGetBytesPerRowOfPlane(x, p)
    let t = CVPixelBufferGetBytesPerRowOfPlane(y, p)
    let first = CVPixelBufferGetBaseAddressOfPlane(x, p)!.assumingMemoryBound(to: UInt8.self)
    let other = CVPixelBufferGetBaseAddressOfPlane(y, p)!.assumingMemoryBound(to: UInt8.self)
    for i in 0..<64 {
      for j in 0..<64 {
        for c in 0...p {
          let u = Int(first[(2 * i + 1) * n / 128 * s + ((2 * j + 1) * n / 128) * (p + 1) + c])
          let v = Int(other[(2 * i + 1) * m / 128 * t + ((2 * j + 1) * m / 128) * (p + 1) + c])
          error += Double(abs(u - v))
        }
      }
    }
  }
  return error / (4096 * 3)
}
@main struct ProxyCheck {
  static func main() async {
    do {
      try await run()
      print("PASS")
    } catch {
      print("FAIL", (error as NSError).code)
      exit(1)
    }
  }
  static func run() async throws {
    let u = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.contains("_00_") }.sorted {
        $0.lastPathComponent < $1.lastPathComponent
      }
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    var all = [Double]()
    for (i, f) in files.enumerated() {
      let movie = try await Movie(f)
      let n = movie.count
      let start = CFAbsoluteTimeGetCurrent()
      guard let proxy = await ScrubProxy(master: f, count: n) else {
        print("proxy disabled", i + 1)
        exit(1)
      }
      print("ready", i + 1, "after", times(CFAbsoluteTimeGetCurrent() - start))
      var durations = [Double]()
      for j in 0..<35 {
        let k = (j * 14983 + 7) % n
        let now = CFAbsoluteTimeGetCurrent()
        let frame = try await proxy.frame(k)
        let result = try Surfaces(frame, movie.calibration, cache: gpu.cache)
        precondition(result.textures.count == 4 && frame.index == k && frame.right.index == k)
        durations.append(CFAbsoluteTimeGetCurrent() - now)
      }
      durations.sort()
      all += durations
      print("median_p95_max", times(durations[17]), times(durations[33]), times(durations[34]))
      for j in [0, n / 2, n - 1] {
        let frame = try await proxy.frame(j)
        let ref = try await movie.frame(j)
        let a = diff(frame.left, ref.left)
        let b = diff(frame.right, ref.right)
        let bad = diff(frame.left, ref.right)
        print("MAE", j, a, b, bad)
        precondition(a < 10 && b < 10 && a < bad)
      }
      let wrong = await ScrubProxy(master: f, count: n + 1)
      precondition(wrong == nil)
      let missing = await ScrubProxy(
        master: URL(fileURLWithPath: "Tests/VID_00000000_000000_00_111.insv"), count: n)
      precondition(missing == nil)
      let invalid = try? await proxy.frame(n)
      precondition(invalid == nil)
      let cancelled = Task { try await proxy.frame(n - 1) }
      cancelled.cancel()
      do {
        _ = try await cancelled.value
        preconditionFailure("cancelled seek returned")
      } catch is CancellationError {}
      var held = [Pair]()
      for j in 0..<6 { held.append(try await proxy.frame(j)) }
      let exceeded = try? await proxy.frame(7)
      precondition(exceeded == nil, "proxy pool must remain bounded")
      held.removeAll()
      let recovered = try await proxy.frame(n - 1)
      precondition(recovered.index == n - 1)
      print("rejected mismatch, missing, out-of-range, stale request, 7th retained pair; restored")
    }
    precondition(all.count == 140)
    all.sort()
    print("ALL", times(all[69]), times(all[132]), times(all[139]))
  }
}
