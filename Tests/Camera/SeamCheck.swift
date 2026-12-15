// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Metal
import simd

// Exercise the real fragment shader with two idealized, opposed lenses. Each
// texture is a one-row strip at the equator. No camera footage is needed.
// Run with the path to Sphere.metal. Pass an older shader as argument two
// to additionally compare against a reference revision.
@main struct SeamCheck {
  struct Metrics {
    var mixed = 0.0
    var exposureStep = 0
    var reverseStep = 0
  }

  static func measure(_ shader: String) throws -> Metrics {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue()
    else { throw PreviewError("Metal unavailable") }
    let library = try device.makeLibrary(
      source: String(contentsOfFile: shader, encoding: .utf8), options: nil)
    let pipeline = MTLRenderPipelineDescriptor()
    pipeline.vertexFunction = library.makeFunction(name: "triangle")
    pipeline.fragmentFunction = library.makeFunction(name: "sphere")
    pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
    let state = try device.makeRenderPipelineState(descriptor: pipeline)
    func texture(_ format: MTLPixelFormat, _ width: Int, _ usage: MTLTextureUsage) -> MTLTexture {
      let d = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: format, width: width, height: 1, mipmapped: false)
      d.storageMode = .shared
      d.usage = usage
      return device.makeTexture(descriptor: d)!
    }

    let width = 129
    let output = texture(.bgra8Unorm, width, .renderTarget)
    let y0 = texture(.r8Unorm, 2880, .shaderRead)
    let y1 = texture(.r8Unorm, 2880, .shaderRead)
    let neutral = texture(.rg8Unorm, 1, .shaderRead)
    let chroma: [UInt8] = [128, 128]
    neutral.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                    withBytes: chroma, bytesPerRow: 2)
    let axis = SIMD3<Float>(0, 1, 0)
    let center = SIMD4<Float>(1440, 1440, 1440, 0)
    let pixels = Float(width)
    // Approximately one output pixel per sensor pixel at the overlap.
    var rig = Rig(
      camera: Direction(yaw: 90).axes,
      a: simd_float3x3(simd_quatf(angle: .pi / 2, axis: axis)),
      b: simd_float3x3(simd_quatf(angle: -.pi / 2, axis: axis)),
      first: center, second: center, projection: [pixels / 1240, 1 / 1240, 0.1725, 1],
      rear: matrix_identity_float3x3, mode: 0)
    var size = SIMD2<Float>(pixels, 1)
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = output
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store

    func draw(_ a: [UInt8], _ b: [UInt8]) throws -> [Int] {
      let region = MTLRegionMake2D(0, 0, 2880, 1)
      y0.replace(region: region, mipmapLevel: 0, withBytes: a, bytesPerRow: 2880)
      y1.replace(region: region, mipmapLevel: 0, withBytes: b, bytesPerRow: 2880)
      let command = queue.makeCommandBuffer()!
      let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
      encoder.setRenderPipelineState(state)
      encoder.setFragmentBytes(&rig, length: MemoryLayout<Rig>.stride, index: 0)
      encoder.setFragmentBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
      for (i, t) in [y0, neutral, y1, neutral].enumerated() {
        encoder.setFragmentTexture(t, index: i)
      }
      encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      encoder.endEncoding()
      command.commit()
      command.waitUntilCompleted()
      guard command.status == .completed else { throw PreviewError("GPU error") }
      var rgb = [SIMD4<UInt8>](repeating: .zero, count: width)
      rgb.withUnsafeMutableBytes { p in
        output.getBytes(p.baseAddress!, bytesPerRow: width * 4,
                        from: MTLRegionMake2D(0, 0, width, 1), mipmapLevel: 0)
      }
      precondition(rgb.allSatisfy { $0.x == $0.y && $0.x == $0.z && $0.w == 255 })
      return rgb.map { Int($0.x) }
    }

    var metrics = Metrics()
    func solid(_ value: UInt8) -> [UInt8] { Array(repeating: value, count: 2880) }
    for value: UInt8 in [0, 32, 127, 224, 255] {
      let row = try draw(solid(value), solid(value))
      precondition(row.allSatisfy { $0 == value }, "Uniform field changed")
    }
    for step in [32, 96] {
      let row = try draw(solid(UInt8(80 + step)), solid(80))
      precondition(row.first == 80 && row.last == 80 + step)
      for (left, right) in zip(row, row.dropFirst()) {
        precondition(right >= left, "Exposure halo")
        metrics.exposureStep = max(metrics.exposureStep, right - left)
      }
    }
    // A dark-to-light vertical edge moves across the overlap by one sensor
    // pixel per frame. The lenses see its boundary four pixels apart.
    // Test both signs of parallax and both brightness directions. Intermediate
    // luma between the two solid surfaces measures the double-exposure band.
    for sign in [-1, 1] {
      for dark in [32, 224] {
        let light = 256 - dark
        var last: [Int]?
        for x in -24...24 {
          func edge(_ at: Int) -> [UInt8] {
            (0..<2880).map { UInt8($0 < at ? dark : light) }
          }
          let row = try draw(edge(102 + x + 2 * sign), edge(2778 + x - 2 * sign))
          precondition(row.first == dark && row.last == light)
          for (i, y) in row.enumerated() {
            precondition((32...224).contains(y))
            metrics.mixed += Double(min(y - 32, 224 - y)) / 192
            // This pixel should fade in just one direction as the edge passes.
            if let last {
              let change = dark < light ? y - last[i] : last[i] - y
              metrics.reverseStep = max(metrics.reverseStep, change)
            }
          }
          last = row
        }
      }
    }
    print("mixed-edge pixel equivalents", metrics.mixed, "peak exposure step",
          metrics.exposureStep, "largest reversal", metrics.reverseStep)
    return metrics
  }

  static func main() throws {
    let args = CommandLine.arguments
    guard (2...3).contains(args.count) else { throw PreviewError("Pass shader and optional reference shader") }
    let sample = try measure(args[1])
    // Tolerate small differences in Metal interpolation between devices.
    precondition(sample.mixed < 90 && sample.exposureStep <= 4 && sample.reverseStep <= 2)
    if args.count == 3 {
      let ref = try measure(args[2])
      precondition(sample.mixed < ref.mixed && sample.exposureStep < ref.exposureStep)
    }
    print("PASS")
  }
}
