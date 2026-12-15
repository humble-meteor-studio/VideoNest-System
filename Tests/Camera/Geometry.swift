// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import Metal

func draw(_ gpu: Renderer, _ surfaces: Surfaces, _ view: Direction, _ w: Int = 448, _ h: Int = 280)
  throws -> [UInt8]
{
  let descriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
  descriptor.storageMode = .shared
  descriptor.usage = .renderTarget
  let texture = gpu.device.makeTexture(descriptor: descriptor)!
  let cmd = try gpu.encode(surfaces, direction: view, target: texture)
  cmd.commit()
  cmd.waitUntilCompleted()
  guard cmd.status == .completed else { throw PreviewError("GPU error") }
  var data = [UInt8](repeating: 0, count: w * h * 4)
  data.withUnsafeMutableBytes { p in
    texture.getBytes(
      p.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
  }
  return data
}
func sheet(_ tiles: [[UInt8]], _ name: String) throws {
  let w = 448
  let h = 280
  let cols = 3
  let rows = tiles.count / 3
  let image = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: w * cols, pixelsHigh: h * rows, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: w * 4 * cols, bitsPerPixel: 32)!
  let dest = image.bitmapData!
  for (n, tile) in tiles.enumerated() {
    for y in 0..<h {
      for x in 0..<w {
        let s = (y * w + x) * 4
        let d = ((y + n / cols * h) * cols * w + n % cols * w + x) * 4
        dest[d] = tile[s + 2]
        dest[d + 1] = tile[s + 1]
        dest[d + 2] = tile[s]
        dest[d + 3] = 255
      }
    }
  }
  try image.representation(using: .jpeg, properties: [.compressionFactor: 0.93])!.write(
    to: URL(fileURLWithPath: name))
}

@main struct Geometry {
  static func main() async throws {
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    let urls = try FileManager.default.contentsOfDirectory(
      at: URL(fileURLWithPath: CommandLine.arguments[1]), includingPropertiesForKeys: nil
    ).filter { $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv" }.sorted {
      $0.lastPathComponent < $1.lastPathComponent
    }
    precondition(urls.count == 4)
    var delta = 0.0
    for (i, u) in urls.enumerated() {
      let movie = try await Movie(u)
      let n = movie.count / 3
      let pair = try await movie.frame(n)
      let surfaces = try Surfaces(pair, movie.calibration, cache: gpu.cache)
      for k in [n, movie.count / 2, movie.count - 2] {
        let check = try await movie.frame(k)
        let (linear, corrected) = try overlap(Surfaces(check, movie.calibration, cache: gpu.cache))
        delta += corrected - linear
        print("overlap", i + 1, k, "linear", linear, "corrected", corrected)
      }
      var direction = Direction()
      let front = try draw(gpu, surfaces, direction)
      var tiles = [front]
      for angle: Double in [90, 180, 270] {
        tiles.append(try draw(gpu, surfaces, Direction(yaw: angle)))
      }
      for pitch: Double in [90, -90] {
        tiles.append(try draw(gpu, surfaces, Direction(pitch: pitch)))
      }
      if CommandLine.arguments.count == 3 {
        try sheet(tiles, CommandLine.arguments[2] + "/grid\(i).jpg")
      }
      for _ in 0..<36 { direction.rotate(10, 0) }
      let end = try draw(gpu, surfaces, direction)
      precondition(front == end && Set(tiles.map { Data($0) }).count == 6)
      let tall = try draw(gpu, surfaces, Direction(), 280, 448)
      precondition(tall != front)
      direction.zoom(0.5)
      let zoomed = try draw(gpu, surfaces, direction)
      precondition(zoomed != front)
      let reset = try draw(gpu, surfaces, Direction())
      precondition(reset == front)
      print("recording", i + 1, "frame", n, "709", surfaces.hd, "360, poles, zoom and reset OK")
      for angle: Double in [90, 270] {
        var motion = Set<Data>()
        for j in (n + 1)...(n + 15) {
          let next = try await movie.frame(j)
          let s = try Surfaces(next, movie.calibration, cache: gpu.cache)
          let pixels = try draw(gpu, s, Direction(yaw: angle))
          motion.insert(Data(pixels))
        }
        precondition(motion.count == 15)
        print("moving seam", angle, motion.count)
      }
    }
    precondition(delta > 0)
  }
}
