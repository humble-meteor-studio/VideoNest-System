// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreVideo
import Foundation
import simd

private struct Correlation {
  var a = 0.0, b = 0.0, aa = 0.0, bb = 0.0, ab = 0.0, n = 0.0
  mutating func add(_ x: Double, _ y: Double) {
    a += x
    b += y
    aa += x * x
    bb += y * y
    ab += x * y
    n += 1
  }
  var score: Double { (n * ab - a * b) / sqrt(max(1, (n * aa - a * a) * (n * bb - b * b))) }
}

// Holdout check: sample the same directions on both original lenses independently.
func overlap(_ s: Surfaces) throws -> (Double, Double) {
  let a = s.pair.left.image
  let b = s.pair.right.image
  guard CVPixelBufferLockBaseAddress(a, .readOnly) == 0 else { throw PreviewError.invalid }
  defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
  guard CVPixelBufferLockBaseAddress(b, .readOnly) == 0 else { throw PreviewError.invalid }
  defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
  func sampler(_ lens: Lens, _ buffer: CVPixelBuffer) -> (SIMD3<Float>, Float) -> Double? {
    let data = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    return { ray, c in
      let local = lens.rotation * ray
      let t = acos(max(-1, min(1, local.z))) / (100 * Float.pi / 180)
      let r = lens.centerRadius.z * t * (1 + c * (1 - t * t))
      let p =
        simd_normalize(SIMD2(local.x, local.y)) * r
        + SIMD2(lens.centerRadius.x, lens.centerRadius.y)
      guard p.x > 0, p.y > 0, p.x < 2880, p.y < 2880 else { return nil }
      return Double(data[Int(p.y) * stride + Int(p.x)])
    }
  }
  let left = sampler(s.calibration.first, a)
  let right = sampler(s.calibration.second, b)
  var linear = Correlation()
  var corrected = Correlation()
  for i in 0..<900 {
    let u = Float.pi * Float(i) / 450
    for j in -2...2 {
      let v = Float.pi * Float(j) / 180
      let ray = SIMD3(sin(v), cos(v) * sin(u), cos(v) * cos(u))
      guard let l0 = left(ray, 0), let r0 = right(ray, 0), let l1 = left(ray, 0.1725),
        let r1 = right(ray, 0.1725)
      else { continue }
      linear.add(l0, r0)
      corrected.add(l1, r1)
    }
  }
  return (linear.score, corrected.score)
}
