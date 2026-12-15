// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import Metal

@main struct ExportCheck {
  typealias Pixel = SIMD4<UInt8>
  static func main() async {
    do {
      try await check()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "fixture or device error")
      exit(1)
    }
  }

  static func require(_ valid: Bool, _ why: String) throws {
    if !valid { throw PreviewError(why) }
  }

  // Decode the written bytes independently, including orientation and color order.
  static func read(_ url: URL, _ w: Int, _ h: Int) throws -> [Pixel] {
    let source = try Data(contentsOf: url)
    guard let file = CGImageSourceCreateWithData(source as CFData, nil),
      CGImageSourceGetType(file) == "public.png" as CFString,
      let image = CGImageSourceCreateImageAtIndex(file, 0, nil), image.width == w, image.height == h
    else { throw PreviewError("Invalid PNG dimensions") }
    var cursor = 8
    while cursor < source.count {
      let size = source[cursor..<(cursor + 4)].reduce(0) { $0 * 256 + Int($1) }
      let chunk = String(decoding: source[(cursor + 4)..<(cursor + 8)], as: UTF8.self)
      try require(
        ["IHDR", "IDAT", "IEND", "sRGB", "iCCP", "gAMA", "cHRM", "pHYs", "cICP"].contains(chunk),
        "Unexpected PNG metadata " + chunk)
      cursor += 12 + size
    }
    try require(cursor == source.count, "Unexpected trailer")
    var pixels = [Pixel](repeating: .zero, count: w * h)
    try pixels.withUnsafeMutableBytes { base in
      guard
        let ctx = CGContext(
          data: base.baseAddress, width: w, height: h,
          bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw PreviewError("Bitmap") }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return pixels
  }

  static func compare(
    _ gpu: Renderer, _ surfaces: Surfaces, _ view: Direction, _ mode: ViewMode,
    _ pixels: [Pixel], _ stride: Int, _ x: Int = 0, _ y: Int = 0, motion: MotionTrack? = nil
  ) throws {
    let w = 480
    let h = 270
    let config = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    config.storageMode = .shared
    config.usage = .renderTarget
    guard let texture = gpu.device.makeTexture(descriptor: config) else {
      throw PreviewError("Texture allocation")
    }
    let cmd = try gpu.encode(surfaces, direction: view, target: texture, mode: mode, motion: motion)
    cmd.commit()
    cmd.waitUntilCompleted()
    try require(cmd.status == .completed, "GPU")
    var raw = [Pixel](repeating: .zero, count: w * h)
    raw.withUnsafeMutableBytes {
      texture.getBytes(
        $0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    }
    for i in raw.indices {
      let p = raw[i]
      let q = pixels[(y + i / w) * stride + x + i % w]
      try require(q == Pixel(p.z, p.y, p.x, 255), "Pixel mismatch")
    }
  }

  static func check() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let shader = URL(fileURLWithPath: "Sphere.metal")
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let gpu = try Renderer(shader: shader)
    let takes = try await TakeScan.scan(folder)
    try require(takes.count == 4, "Expected four recordings")
    for (offset, take) in takes.enumerated() {
      guard let url = take.master else { throw PreviewError("Missing master") }
      let movie = try await Movie(url)
      let frame = try await movie.frame(movie.count / 2)
      let source = try Surfaces(frame, movie.calibration, cache: gpu.cache)
      let view = Direction(yaw: 80, pitch: -15, fov: 72)
      let size = CGSize(width: 480, height: 270)
      let smooth = try MotionTrack(
        movie.masterURL, calibration: movie.calibration, count: movie.count)
      for motion: MotionTrack? in [nil, smooth] {
        let label = motion == nil ? "raw" : "smooth"
        for mode in ViewMode.allCases {
          let path = dir.appendingPathComponent("\(offset)-\(label)-\(mode.rawValue).png")
          try await PNGExport.view(source, view, mode, size).write(
            to: path, shader: shader, motion: motion)
          try compare(gpu, source, view, mode, read(path, 480, 270), 480, motion: motion)
        }
        let sheet = dir.appendingPathComponent("sheet-\(label)-\(offset).png")
        try await PNGExport.sheet(take).write(to: sheet, shader: shader, motion: motion)
        let pixels = try read(sheet, 2136, 1506)
        try require(pixels.prefix(2136 * 72).contains(where: { $0.x > 100 }), "Missing header")
        let clips = SamplePlan(count: movie.count, style: .guided).clips
        for (row, clip) in clips.enumerated() {
          let rowFrame = try await movie.frame(clip.start)
          let pair = try Surfaces(rowFrame, movie.calibration, cache: gpu.cache)
          for column in 0..<4 {
            try compare(
              gpu, pair, Direction(yaw: Double(column * 90)), .single, pixels, 2136,
              156 + 492 * column, 72 + 282 * row, motion: motion)
          }
        }
        print(
          "sample", offset + 1, label,
          "all views + 20 sheet tiles match GPU pixels, no camera metadata")
        if offset != 1 || motion != nil { continue }
        guard let proxy = await ScrubProxy(master: url, count: movie.count) else {
          throw PreviewError("Missing proxy")
        }
        let low = try await proxy.frame(10)
        let scrub = try Surfaces(low, movie.calibration, cache: gpu.cache)
        let blocked = dir.appendingPathComponent("skip.png")
        do {
          try await PNGExport.view(scrub, view, .single, size).write(to: blocked, shader: shader)
        } catch is PreviewError {}
        try require(!fm.fileExists(atPath: blocked.path), "Proxy saved")
        let task = Task { try await PNGExport.sheet(take).write(to: blocked, shader: shader) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do { try await task.value } catch is CancellationError {}
        try require(!fm.fileExists(atPath: blocked.path), "Cancellation")
        let original = try Data(contentsOf: sheet)
        let link = dir.appendingPathComponent("symlink.png")
        try fm.createSymbolicLink(at: link, withDestinationURL: blocked)
        for name in [
          sheet, link, dir.appendingPathComponent("test.insv"),
          dir.appendingPathComponent("VID_20000101_010101_00_001.png"),
        ] {
          do { try PNGExport.checkName(name) } catch { continue }
          throw PreviewError("Unsafe name accepted")
        }
        for name in [sheet, link] {
          do { try PNGExport.commit(Data([1, 2]), to: name) } catch { continue }
          throw PreviewError("Replaced destination")
        }
        let remaining = try fm.contentsOfDirectory(atPath: dir.path)
        try require(
          try Data(contentsOf: sheet) == original && !fm.fileExists(atPath: blocked.path)
            && !remaining.contains(where: { $0.hasSuffix(".tmp") }),
          "Destination changed or partial file")
        print("Proxy, cancellation, invalid names, late collisions and dangling symlinks blocked")
      }
    }
  }
}
