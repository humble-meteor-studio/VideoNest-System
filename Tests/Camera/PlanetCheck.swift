// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Metal

@main struct PlanetCheck {
  typealias Pixel = SIMD4<UInt8>

  static func main() async throws {
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let urls = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard urls.count == 4 else { throw PreviewError("Expected four masters") }

    let planet = ViewMode.planet
    for (x, y, yaw, pitch) in [
      (0.5, 0.5, 0.0, -90.0), (0.5, 0.1875, 0, 0), (0.8125, 0.5, 90, 0), (0.5, 0.8125, 180, 0),
      (0.1875, 0.5, -90, 0),
    ] {
      guard let d = planet.focus(x: x, y: y, aspect: 1, direction: Direction()),
        abs(d.yaw - yaw) < 0.0001 && abs(d.pitch - pitch) < 0.0001
      else {
        throw PreviewError("Compass or nadir mismatch")
      }
    }
    for (sample, url) in urls.enumerated() {
      let movie = try await Movie(url)
      let motion = try MotionTrack(url, calibration: movie.calibration, count: movie.count)
      let frame = try await movie.frame(movie.count / 2)
      let image = try Surfaces(frame, movie.calibration, cache: gpu.cache)
      func pixels(
        _ w: Int, _ h: Int, _ d: Direction, _ mode: ViewMode, _ smoothing: MotionTrack? = nil
      ) throws -> [Pixel] {
        let config = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        config.storageMode = .shared
        config.usage = .renderTarget
        guard let texture = gpu.device.makeTexture(descriptor: config) else {
          throw PreviewError("Texture allocation")
        }
        let cmd = try gpu.encode(
          image, direction: d, target: texture, mode: mode, motion: smoothing)
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw PreviewError("GPU error") }
        var data = Array(repeating: Pixel.zero, count: w * h)
        data.withUnsafeMutableBytes { p in
          texture.getBytes(
            p.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return data
      }
      for mode in ViewMode.allCases {
        let before = try pixels(193, 129, Direction(), mode)
        let corrected = try pixels(193, 129, Direction(), mode, motion)
        _ = motion.transform(0)
        _ = motion.transform(movie.count - 1)
        let revisited = try pixels(193, 129, Direction(), mode, motion)
        let after = try pixels(193, 129, Direction(), mode)
        guard before != corrected, corrected == revisited, after == before else {
          throw PreviewError("Motion transform did not reset or repeat")
        }
      }
      var count = 0
      var peak = 0
      for d in [Direction(), Direction(yaw: -105, fov: 30), Direction(yaw: 170, fov: 115)] {
        let square = try pixels(251, 251, d, planet)
        for (w, h) in [(451, 251), (251, 451)] {
          let map = try pixels(w, h, d, planet)
          for y in 0..<251 {
            for x in 0..<251 {
              guard square[y * 251 + x] == map[(y + (h - 251) / 2) * w + x + (w - 251) / 2] else {
                throw PreviewError("Planet stretched on resize")
              }
            }
          }
          for y in [0, h / 4, h / 2, 3 * h / 4, h - 1] {
            for x in [0, w / 4, w / 2, 3 * w / 4, w - 1] {
              guard
                let target = planet.focus(
                  x: (Double(x) + 0.5) / Double(w), y: (Double(y) + 0.5) / Double(h),
                  aspect: Double(w) / Double(h), direction: d), target.fov == d.fov
              else {
                throw PreviewError("Invalid click target")
              }
              let ref = try pixels(1, 1, target, .single)[0]
              for i in 0..<4 { peak = max(peak, abs(Int(map[y * w + x][i]) - Int(ref[i]))) }
              count += 1
            }
          }
        }
      }
      print("sample", sample + 1, "focus points", count, "peak channel difference", peak)
      guard peak <= 4 else { throw PreviewError("Focus error") }
    }
    print("PASS")
  }
}
