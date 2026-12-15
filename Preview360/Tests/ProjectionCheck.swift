// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Metal

@main struct ProjectionCheck {
  static func main() async {
    do {
      try await check()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "fixture or device error")
      exit(1)
    }
  }

  static func check() async throws {
    func require(_ valid: Bool, _ message: String) throws {
      if !valid { throw PreviewError(message) }
    }
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let urls = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    try require(urls.count == 4, "Expected four masters")
    typealias Pixel = SIMD4<UInt8>
    let home = Direction()
    let panorama = ViewMode.panorama
    let dual = ViewMode.dual
    try require(
      dual.focus(x: 0.75, y: 0.5, aspect: 2, direction: home) == Direction(yaw: 180), "rear")
    try require(
      panorama.focus(x: 0.75, y: 0.5, aspect: 2, direction: home) == Direction(yaw: 90), "right")
    try require(
      panorama.focus(x: 0.25, y: 0.5, aspect: 2, direction: home) == Direction(yaw: -90), "left")
    try require(
      panorama.focus(x: 0.5, y: 0, aspect: 2, direction: home) == Direction(pitch: 90), "north")
    try require(
      panorama.focus(x: 0.5, y: 1, aspect: 2, direction: home) == Direction(pitch: -90), "south")
    try require(panorama.focus(x: 0.05, y: 0.5, aspect: 3, direction: home) == nil, "wide bar")
    try require(panorama.focus(x: 0.5, y: 0.05, aspect: 1, direction: home) == nil, "tall bar")
    for (sample, url) in urls.enumerated() {
      let movie = try await Movie(url)
      let frame = try await movie.frame(movie.count / 2)
      let image = try Surfaces(frame, movie.calibration, cache: gpu.cache)
      func pixels(_ w: Int, _ h: Int, _ d: Direction, _ mode: ViewMode) throws -> [Pixel] {
        let config = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        config.storageMode = .shared
        config.usage = .renderTarget
        guard let texture = gpu.device.makeTexture(descriptor: config) else {
          throw PreviewError("Texture allocation")
        }
        let cmd = try gpu.encode(image, direction: d, target: texture, mode: mode)
        cmd.commit()
        cmd.waitUntilCompleted()
        try require(cmd.status == .completed, "GPU error")
        var data = Array(repeating: Pixel.zero, count: w * h)
        data.withUnsafeMutableBytes { p in
          texture.getBytes(
            p.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return data
      }
      var count = 0
      var peak = 0
      func compareFocus(_ mode: ViewMode, _ d: Direction) throws {
        // Odd drawable dimensions also exercise the exact center of the projection.
        let w = 487
        let h = 275
        let actual = try pixels(w, h, d, mode)
        for x in [0, 47, 121, 222, 243, 302, 365, 441, 486] {
          for y in [17, 76, 137, 205, 256] {
            guard
              let focus = mode.focus(
                x: (Double(x) + 0.5) / Double(w), y: (Double(y) + 0.5) / Double(h),
                aspect: Double(w) / Double(h), direction: d)
            else { throw PreviewError("Lost target") }
            try require(focus.fov == d.fov, "Changed zoom")
            let reference = try pixels(1, 1, focus, .single)[0]
            for k in 0..<4 { peak = max(peak, abs(Int(actual[y * w + x][k]) - Int(reference[k]))) }
            count += 1
          }
        }
      }
      for d in [home, Direction(yaw: 107, pitch: -23, fov: 66)] {
        let sideBySide = try pixels(640, 240, d, .dual)
        let left = try pixels(320, 240, d, .single)
        var reverse = d
        reverse.rotate(180, 0)
        let right = try pixels(320, 240, reverse, .single)
        try require(left != right, "Repeated hemisphere")
        var mismatch = 0
        var maxColorError = 0
        for y in 0..<240 {
          for x in 0..<640 {
            let ref = x < 320 ? left[320 * y + x] : right[320 * y + x - 320]
            let px = sideBySide[640 * y + x]
            if ref != px {
              mismatch += 1
              for k in 0..<4 { maxColorError = max(maxColorError, abs(Int(px[k]) - Int(ref[k]))) }
            }
          }
        }
        print("dual mismatches", mismatch, "peak", maxColorError)
        try require(maxColorError <= 4, "Dual pixels differ")
        let world = try pixels(512, 256, d, .panorama)
        for (w, h) in [(512, 340), (600, 256)] {
          let out = try pixels(w, h, d, .panorama)
          for y in 0..<h {
            for x in 0..<w {
              let u = x - (w - 512) / 2
              let v = y - (h - 256) / 2
              let expected =
                (0..<512).contains(u) && (0..<256).contains(v)
                ? world[512 * v + u] : Pixel(0, 0, 0, 255)
              try require(out[w * y + x] == expected, "Panorama stretched or border leaked")
            }
          }
        }
        try compareFocus(.dual, d)
        try compareFocus(.panorama, d)
      }
      print(
        "sample", sample + 1, "dual and panorama pixel checks OK, focus points", count,
        "peak channel difference", peak)
      try require(peak <= 4, "Click and single-view center disagree")
    }
  }
}
