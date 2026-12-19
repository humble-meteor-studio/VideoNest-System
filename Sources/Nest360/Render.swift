// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreVideo
import Foundation
import MetalKit
import simd

public struct Direction: Equatable, Sendable {
  public init(yaw: Double = 0, pitch: Double = 0, fov: Double = 90) {
    self.yaw = yaw
    self.pitch = pitch
    self.fov = fov
  }
  public var yaw: Double = 0
  public var pitch: Double = 0
  public var fov: Double = 90

  public mutating func rotate(_ dx: Double, _ dy: Double) {
    yaw = (yaw + dx).truncatingRemainder(dividingBy: 360)
    pitch = min(90, max(-90, pitch + dy))
  }
  public mutating func zoom(_ factor: Double) { fov = max(30, min(115, fov * factor)) }
  public var axes: simd_float3x3 {
    let y = Float(yaw) * Float.pi / 180
    let p = Float(pitch) * Float.pi / 180
    return simd_float3x3(
      columns: (
        [-sin(y), 0, -cos(y)],
        [sin(p) * cos(y), cos(p), -sin(p) * sin(y)],
        [cos(p) * cos(y), -sin(p), -cos(p) * sin(y)]
      ))
  }
}

public enum ViewMode: String, CaseIterable, Sendable, Codable {
  case single, dual, panorama, planet

  /// Project a point in the view (top-left origin, normalized) back onto the sphere.
  /// Preserve the user's perspective zoom when returning to the single view.
  public func focus(x: Double, y: Double, aspect: Double, direction: Direction) -> Direction? {
    guard (0...1).contains(x), (0...1).contains(y), aspect.isFinite, aspect > 0 else { return nil }
    var view = direction
    switch self {
    case .single:
      return nil
    case .dual:
      let rear = x >= 0.5
      if rear { view.rotate(180, 0) }
      let scale = tan(Float(view.fov) * .pi / 360)
      let dx = Float(4 * x - (rear ? 3 : 1)) * scale
      let dy = Float(2 * y - 1) * scale * 2 / Float(aspect)
      if dx == 0 && dy == 0 { return view }
      let ray = view.axes * SIMD3<Float>(dx, dy, 1)
      let horizontal = hypot(ray.x, ray.z)
      if horizontal > 0.000001 { view.yaw = Double(atan2(-ray.z, ray.x)) * 180 / .pi }
      view.pitch = Double(atan2(-ray.y, horizontal)) * 180 / .pi
    case .planet:
      // Inverse stereographic projection. The center is straight down.
      let scale = 3.2 * tan(direction.fov * .pi / 360)
      let east = (x - 0.5) * max(1, aspect) * scale
      let north = (0.5 - y) * max(1, 1 / aspect) * scale
      let radius = hypot(east, north)
      if radius > 0 { view.rotate(atan2(east, north) * 180 / .pi, 0) }
      view.pitch = 2 * atan(radius) * 180 / .pi - 90
    case .panorama:
      // Fit a full turn into a centered 2:1 rectangle without stretching it.
      let u = (x - 0.5) * max(1, aspect / 2)
      let v = (y - 0.5) * max(1, 2 / aspect)
      guard abs(u) <= 0.5, abs(v) <= 0.5 else { return nil }
      view.rotate(360 * u, 0)
      view.pitch = -180 * v
    }
    return view
  }
}

struct Rig {
  var camera: simd_float3x3
  var a: simd_float3x3
  var b: simd_float3x3
  var first: SIMD4<Float>
  var second: SIMD4<Float>
  var projection: SIMD4<Float>
  var rear: simd_float3x3
  var mode: UInt32
}

// Retain both pixel buffers and the Core Video wrappers through GPU completion.
public final class Surfaces: @unchecked Sendable {
  public let pair: Pair
  public let calibration: Calibration
  let textures: [CVMetalTexture]
  let hd: Bool
  public var isProxy: Bool { CVPixelBufferGetWidth(pair.left.image) != 2880 }
  public init(_ pair: Pair, _ calibration: Calibration, cache: CVMetalTextureCache) throws {
    self.pair = pair
    self.calibration = calibration
    let matrix = CVBufferCopyAttachment(pair.left.image, kCVImageBufferYCbCrMatrixKey, nil)
    hd = matrix as? String != (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String)
    var textures = [CVMetalTexture]()
    for buffer in [pair.left.image, pair.right.image] {
      for plane in 0...1 {
        var out: CVMetalTexture?
        let rc = CVMetalTextureCacheCreateTextureFromImage(
          nil, cache, buffer, nil, plane == 0 ? .r8Unorm : .rg8Unorm,
          CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane),
          plane, &out)
        guard rc == 0, let out, CVMetalTextureGetTexture(out) != nil else {
          throw PreviewError("Cannot map this lens to Metal.")
        }
        textures.append(out)
      }
    }
    self.textures = textures
  }
}

public final class Renderer {
  public let device: MTLDevice
  public let cache: CVMetalTextureCache
  private let queue: MTLCommandQueue
  private var pipeline: MTLRenderPipelineState?
  private var preparation: Task<MTLRenderPipelineState, Error>?
  private let shader: URL

  // Only integrated playback opts in. Export and standalone rendering retain
  // synchronous construction and report shader errors immediately.
  public init(shader: URL, prepareInBackground: Bool = false) throws {
    var cache: CVMetalTextureCache?
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
      CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == 0, let cache
    else { throw PreviewError("Metal is unavailable.") }
    self.device = device
    self.cache = cache
    self.queue = queue
    self.shader = shader
    if prepareInBackground {
      preparation = Self.startPipeline(shader, device)
    } else {
      pipeline = try Self.makePipeline(shader, device)
    }
  }

  private static func startPipeline(_ shader: URL, _ device: MTLDevice) -> Task<MTLRenderPipelineState, Error> {
    Task.detached(priority: .userInitiated) { try makePipeline(shader, device) }
  }

  private static func makePipeline(_ shader: URL, _ device: MTLDevice) throws -> MTLRenderPipelineState {
    let library = try device.makeLibrary(
      source: String(contentsOf: shader, encoding: .utf8), options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "triangle")
    descriptor.fragmentFunction = library.makeFunction(name: "sphere")
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    return try device.makeRenderPipelineState(descriptor: descriptor)
  }

  // This work belongs to the renderer across recording changes. No frames,
  // URLs of recordings or players are retained by a pending compilation.
  @MainActor public func prepare() async throws {
    guard pipeline == nil else { return }
    let job = preparation ?? Self.startPipeline(shader, device)
    preparation = job
    let result = await job.result
    try Task.checkCancellation()
    preparation = nil
    pipeline = try result.get()
  }

  public func encode(
    _ sources: Surfaces, direction: Direction, target: MTLTexture, correction: Float = 0.1725,
    mode: ViewMode = .single, motion: MotionTrack? = nil
  ) throws -> MTLCommandBuffer {
    guard let pipeline else { throw PreviewError("The 360° renderer is not ready.") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    guard let cmd = queue.makeCommandBuffer(),
      let encoder = cmd.makeRenderCommandEncoder(descriptor: pass)
    else { throw PreviewError("Cannot start Metal rendering.") }
    encoder.setRenderPipelineState(pipeline)
    var size = SIMD2<Float>(Float(target.width), Float(target.height))
    if mode == .dual { size.x *= 0.5 }
    let scale = tan(Float(direction.fov) * Float.pi / 360)
    let c = sources.calibration
    let projectionMode: UInt32
    switch mode {
    case .single: projectionMode = 0
    case .dual: projectionMode = 1
    case .panorama: projectionMode = 2
    case .planet: projectionMode = 3
    }
    let view = mode == .panorama || mode == .planet ? Direction(yaw: direction.yaw) : direction
    let level = motion.map { $0.transform(sources.pair.index) * c.level } ?? c.level
    let camera = level * view.axes
    var back = view
    back.rotate(180, 0)
    var rig = Rig(
      camera: camera, a: c.first.rotation, b: c.second.rotation,
      first: c.first.centerRadius, second: c.second.centerRadius,
      projection: [scale, scale * size.y / size.x, correction, sources.hd ? 1 : 0],
      rear: mode == .dual ? level * back.axes : camera,
      mode: projectionMode)
    encoder.setFragmentBytes(&rig, length: MemoryLayout<Rig>.stride, index: 0)
    encoder.setFragmentBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
    for (i, t) in sources.textures.enumerated() {
      encoder.setFragmentTexture(CVMetalTextureGetTexture(t), index: i)
    }
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    cmd.addCompletedHandler { _ in withExtendedLifetime(sources) {} }
    return cmd
  }
}
