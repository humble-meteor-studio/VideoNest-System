// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Metal

@main @MainActor
enum StudioExportChecks {
  static func main() async {
    do { try await run() }
    catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? (error as NSError).domain,
            (error as NSError).code)
      exit(1)
    }
  }

  static func run() async throws {
    let args = CommandLine.arguments
    let folder = URL(fileURLWithPath: args[1], isDirectory: true)
    let shader = URL(fileURLWithPath: args[2])
    let output = URL(fileURLWithPath: args[3], isDirectory: true)
    let sources = try await TakeScan.scan(folder).filter { $0.reviewable && $0.count > 180 }
    guard let take = sources.min(by: { $0.count < $1.count }), let master = take.master
    else { throw PreviewError("Need a complete recording of at least six seconds.") }
    let frames = 55..<145
    var path = StudioMotion(base: .init())
    path.set(Direction(yaw: -137, pitch: 20, fov: 65), at: 144)
    path.set(Direction(yaw: 148, pitch: 0, fov: 95), at: 69)
    path.set(Direction(yaw: 0), at: 144)
    path.set(Direction(yaw: -137, pitch: 20, fov: 65), at: 144)
    path.set(Direction(yaw: 5), at: 75)
    path.remove(at: 75)
    guard path.points.count == 2, path.view(at: 0) == path.view(at: 69),
      path.view(at: 99) == Direction(yaw: 178, pitch: 8, fov: 83),
      path.view(at: 104).yaw == 183,
      path.view(at: 144) == path.view(at: 1000)
    else { throw PreviewError("Motion interpolation mismatch") }
    print("PASS static pose, point update, removal, shortest arc and zoom")
    let snapshot = path
    let direction: @Sendable (Int) -> Direction = { snapshot.view(at: $0) }
    let stage = output.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: stage) }
    let movie = stage.appendingPathComponent("pan.mov")
    try await StudioExport.save(take: take, frames: frames, direction: direction,
                                shader: shader, to: movie, progress: { _ in })
    let original = AVURLAsset(url: master, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    let result = AVURLAsset(url: movie)
    let gpu = try Renderer(shader: shader)
    let pair = try await Movie(master)
    let player = AVAssetImageGenerator(asset: result)
    player.requestedTimeToleranceBefore = .zero
    player.requestedTimeToleranceAfter = .zero
    for i in [0, 14, 47, 89] {
      let index = i + frames.lowerBound
      let image = try await player.image(at: pts(i)).image
      let source = try await pair.frame(index)
      try checkPixels(gpu, source, pair.calibration, direction(index), image)
    }
    for i in [3, 42, 78] {
      let a = try await AudioCheck.pcm(original, at: i + frames.lowerBound)
      let b = try await AudioCheck.pcm(result, at: i)
      var xx = 0.0, yy = 0.0, xy = 0.0
      for (x, y) in zip(a.1, b.1) {
        xx += Double(x) * Double(x)
        yy += Double(y) * Double(y)
        xy += Double(x) * Double(y)
      }
      let correlation = xy / sqrt(xx * yy)
      print("Audio", i, correlation, "delta", b.0 + pts(frames.lowerBound).seconds - a.0)
      guard correlation > 0.8, abs(b.0 + pts(frames.lowerBound).seconds - a.0) < 0.00005 else { throw PreviewError("Audio mismatch") }
    }
    print("PASS 90-frame reframed movie and audio")
    do {
      try await StudioExport.save(take: take, frames: frames, direction: direction, shader: shader,
                                  to: movie, progress: { _ in })
      throw PreviewError("Destination was overwritten")
    } catch MovieDestination.Failure.exists {}
    let cancelled = Task {
      try await StudioExport.save(take: take, frames: frames, direction: direction, shader: shader,
                                  to: stage.appendingPathComponent("cancelled.mov")) { percent in
        if percent > 0.15 { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    do {
      try await cancelled.value
      throw PreviewError("Cancellation not respected")
    } catch is CancellationError {}
    guard try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["pan.mov"],
          TakeScan.stillCurrent(take) else { throw PreviewError("Changed source or temporary file left behind") }
    print("PASS no overwrite, original identities, mid-export cancellation and cleanup")
  }

  // Compare decoded frames against the player's Metal projection, including
  // orientation and RGB order. Allow for H.264 and YUV conversion.
  private static func checkPixels(_ gpu: Renderer, _ pair: Pair, _ calibration: Calibration,
                                  _ view: Direction, _ image: CGImage) throws {
    let w = 1280, h = 720
    let config = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    config.storageMode = .shared
    config.usage = .renderTarget
    guard let texture = gpu.device.makeTexture(descriptor: config) else { throw PreviewError.unsupported }
    let source = try Surfaces(pair, calibration, cache: gpu.cache)
    let command = try gpu.encode(source, direction: view, target: texture)
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw PreviewError.unsupported }
    var raw = [UInt8](repeating: 0, count: w * h * 4)
    var copy = raw
    raw.withUnsafeMutableBytes {
      texture.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    }
    try copy.withUnsafeMutableBytes {
      guard let ctx = CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
      else { throw PreviewError.unsupported }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    var sum = 0
    for i in stride(from: 0, to: raw.count, by: 4 * 19) {
      for j in i..<(i + 3) { sum += abs(Int(raw[j]) - Int(copy[j])) }
    }
    let mean = Double(sum * 19) / Double(w * h * 3)
    print("Projection MAE", mean)
    guard mean < 15 else { throw PreviewError("Projection mismatch") }
  }
}
