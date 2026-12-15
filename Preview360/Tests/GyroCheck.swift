// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreVideo
import Foundation
import simd

// Research only. Timestamp and axis conventions under evaluation on ONE R.
// Given a static distant scene, do rotations predicted by the IMU bring
// neighboring frames into better agreement across *both* lenses?
extension MotionTrack.Sensor {
  func motion(_ frame: Int, offset: Int) throws -> SIMD3<Float> {
    let a = (pts(frame).seconds * 1000 + Double(offset) - ms) / 2
    let b = (pts(frame + 1).seconds * 1000 + Double(offset) - ms) / 2
    guard a >= 0, b < Double(rates.count) else { throw PreviewError.invalid }
    var sum = SIMD3<Float>.zero
    for i in Int(a)...Int(b) {
      let duration = min(b, Double(i + 1)) - max(a, Double(i))
      sum += rates[i] * Float(duration * 0.002)
    }
    return sum
  }
}

private struct Luma {
  let base: UnsafePointer<UInt8>
  let stride: Int
  let lens: Lens
  init(_ image: CVPixelBuffer, _ lens: Lens) {
    base = UnsafePointer(
      CVPixelBufferGetBaseAddressOfPlane(image, 0)!.assumingMemoryBound(to: UInt8.self))
    stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
    self.lens = lens
  }
  func value(_ ray: SIMD3<Float>) -> Float? {
    let local = lens.rotation * ray
    guard local.z > 0.15 else { return nil }
    let t = acos(min(local.z, 1)) * (1.8 / Float.pi)
    let xy = SIMD2(local.x, local.y)
    let factor =
      t * (1 + 0.1725 * (1 - t * t)) * lens.centerRadius.z / max(0.00001, simd_length(xy))
    let point = SIMD2(lens.centerRadius.x, lens.centerRadius.y) + factor * xy - 0.5
    guard point.x >= 0 && point.x < 2879 && point.y >= 0 && point.y < 2879 else { return nil }
    let x = Int(point.x)
    let y = Int(point.y)
    let dx = point.x - Float(x)
    let dy = point.y - Float(y)
    let i = stride * y + x
    let p = Float(base[i]) * (1 - dx) + Float(base[i + 1]) * dx
    let q = Float(base[i + stride]) * (1 - dx) + Float(base[i + stride + 1]) * dx
    return p * (1 - dy) + q * dy
  }
}

@main struct GyroCheck {
  static func main() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let urls = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard urls.count == 4 else { throw PreviewError.unsupported }
    let offsets = Array(stride(from: -32, through: 32, by: 4))
    var raw = 0.0
    var corrected = 0.0
    var segments = 0
    var improved = 0
    for (sample, url) in urls.enumerated() {
      let movie = try await Movie(url)
      let c = movie.calibration
      let now = ContinuousClock.now
      let track = try MotionTrack(url, calibration: c, count: movie.count)
      print("elapsed", now.duration(to: .now))
      let g = track.sensor
      for n in 0..<movie.count {
        let t = track.transform(n)
        guard
          abs(t.determinant - 1) < 0.00001
            && t.columns.0.x + t.columns.1.y + t.columns.2.z >= 1 + 2 * cos(Float.pi / 18) - 0.00001
        else { throw PreviewError.invalid }
      }
      var rays = [SIMD3<Float>]()
      for yaw in stride(from: 0, to: 360, by: 2) {
        for pitch in stride(from: -12, through: 18, by: 2) {
          rays.append(c.level * Direction(yaw: Double(yaw), pitch: Double(pitch)).axes.columns.2)
        }
      }
      var peak: Float = 0
      var best = 0
      for start in stride(from: 0, to: movie.count - 60, by: 30) {
        var energy: Float = 0
        for n in start..<(start + 60) { energy += simd_length_squared(try g.motion(n, offset: 0)) }
        if energy > peak {
          peak = energy
          best = start
        }
      }
      print("sample", sample + 1, "observations", g.rates.count, "nominal Hz", 500)
      for (region, start) in [
        ("peak", best), ("middle", movie.count / 2 - 30), ("test1", movie.count / 4 - 30),
        ("test2", movie.count * 3 / 4 - 30), ("third", movie.count / 3 - 30),
        ("end", movie.count - 61),
      ] {
        var scores = Array(repeating: 0.0, count: offsets.count + 3)
        var points = 0
        var prev = try await movie.frame(start)
        for i in start..<(start + 60) {
          let current = try await movie.frame(i + 1)
          let motion = try g.motion(i, offset: 0)
          let angles =
            try [SIMD3<Float>.zero, -motion] + offsets.map { try g.motion(i, offset: $0) }
          var rotations = angles.map { v -> simd_float3x3 in
            let length = simd_length(v)
            return length > 0
              ? simd_float3x3(simd_quatf(angle: length, axis: v / length))
              : matrix_identity_float3x3
          }
          rotations.append(track.transform(i + 1) * track.transform(i).transpose)
          for (a, b, lens) in [
            (prev.left.image, current.left.image, c.first),
            (prev.right.image, current.right.image, c.second),
          ] {
            guard CVPixelBufferLockBaseAddress(a, .readOnly) == 0 else {
              throw PreviewError.invalid
            }
            defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
            guard CVPixelBufferLockBaseAddress(b, .readOnly) == 0 else {
              throw PreviewError.invalid
            }
            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            let source = Luma(a, lens)
            let target = Luma(b, lens)
            var deltas = Array(repeating: 0.0, count: scores.count)
            rayLoop: for ray in rays {
              guard let l = source.value(ray) else { continue }
              for (k, rot) in rotations.enumerated() {
                guard let r = target.value(rot * ray) else { continue rayLoop }
                deltas[k] = Double(abs(l - r))
              }
              points += 1
              for k in scores.indices { scores[k] += deltas[k] }
            }
          }
          prev = current
        }
        guard points > 0 else { throw PreviewError.invalid }
        raw += scores[0]
        corrected += scores.last!
        if scores.last! < scores[0] { improved += 1 }
        segments += 1
        let best = scores.indices.dropFirst(2).dropLast().min { scores[$0] < scores[$1] }!
        print(
          region, "60 pairs", points, "rays", "MAE", scores[0] / Double(points),
          "negative", scores[1] / Double(points), "positive",
          scores[2 + offsets.count / 2] / Double(points),
          "smoothed", scores.last! / Double(points), "best positive", scores[best] / Double(points),
          "shift ms", offsets[best - 2])
      }
    }
    print(
      "segments", segments, "improved", improved, "aggregate reduction percent",
      (1 - corrected / raw) * 100)
    guard corrected < raw && improved > segments / 2 else {
      throw PreviewError("Motion smoothing regression")
    }
    print("PASS")
  }
}
