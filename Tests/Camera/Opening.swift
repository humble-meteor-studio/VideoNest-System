// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Metal

@main @MainActor enum Opening {
  static func main() async throws {
    guard CommandLine.arguments.count == 3 else { throw PreviewError("Expected shader and lens 00.") }
    let shader = URL(fileURLWithPath: CommandLine.arguments[1])
    let movie = try await Movie(URL(fileURLWithPath: CommandLine.arguments[2]))
    guard movie.count >= 15 else { throw PreviewError("The clip needs at least 15 frames.") }
    let renderer = try Renderer(shader: shader, prepareInBackground: true)
    let obsolete = Task { try await renderer.prepare() }
    obsolete.cancel()
    do {
      try await obsolete.value
      throw PreviewError("A cancelled opening published its pipeline.")
    } catch is CancellationError {}

    async let sound = AudioClock.open(movie.masterURL, count: movie.count)
    let pair = try await movie.frame(0)
    try await renderer.prepare()
    try await renderer.prepare()
    let direct = try Renderer(shader: shader)
    let a = try Surfaces(pair, movie.calibration, cache: renderer.cache)
    let b = try Surfaces(pair, movie.calibration, cache: direct.cache)
    for view in [Direction(), Direction(yaw: 75), Direction(pitch: 30)] {
      guard try pixels(renderer, a, view) == pixels(direct, b, view) else {
        throw PreviewError("The first frame differs from synchronous rendering.")
      }
    }
    print("PASS cancelled opening, reuse and identical first frame at three angles")
    let resumed = try await Movie(movie.masterURL, preparing: 5)
    for index in [5, 6, 1, 0] {
      let expected = try await movie.frame(index)
      let actual = try await resumed.frame(index)
      let baseline = try Surfaces(expected, movie.calibration, cache: direct.cache)
      let candidate = try Surfaces(actual, resumed.calibration, cache: renderer.cache)
      guard actual.left.index == index, actual.right.index == index,
            try pixels(renderer, candidate, Direction()) == pixels(direct, baseline, Direction()) else {
        throw PreviewError("The prepared lenses diverged at frame \(index).")
      }
    }
    print("PASS both prepared lenses, resume, advance and backwards seek")

    let clock = try await sound
    let unused = try await AudioClock.open(movie.masterURL, count: movie.count)
    unused.close()
    unused.close()
    guard (try? await unused.start(at: 0)) == nil else {
      throw PreviewError("An unopened clock restarted after close.")
    }
    clock.volume = 0.25
    clock.muted = true
    defer { clock.close() }
    let starting = Task.immediate { try await clock.start(at: 0) }
    clock.pause()
    clock.pause()
    do { try await starting.value } catch is CancellationError {}
    guard !clock.isRunning else { throw PreviewError("Cancelled audio restarted.") }
    for frame in [5, 1] {
      try await clock.start(at: frame)
      guard clock.isRunning, clock.seconds >= pts(frame).seconds else {
        throw PreviewError("Failed to resume audio at the requested frame.")
      }
      clock.pause()
      clock.pause()
    }
    try await clock.start(at: 0)
    let begun = clock.seconds
    let time = ProcessInfo.processInfo.systemUptime
    try await Task.sleep(for: .milliseconds(220))
    let elapsed = ProcessInfo.processInfo.systemUptime - time
    let drift = (clock.seconds - begun - elapsed) * 1000
    guard clock.muted, clock.volume == 0.25, abs(drift) < 40 else {
      throw PreviewError("Audio timing or settings changed after first start.")
    }
    print("PASS muted clock, volume and drift (ms)", drift)
    clock.close()
    guard (try? await clock.start(at: 0)) == nil else {
      throw PreviewError("A closed clock started a new player.")
    }
    guard !clock.isRunning else { throw PreviewError("Closed audio is still running.") }
    print("PASS interrupted audio startup, repeated pause, seeks and close")
  }

  private static func pixels(_ renderer: Renderer, _ surfaces: Surfaces, _ view: Direction) throws -> Data {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 448, height: 280, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .renderTarget
    guard let texture = renderer.device.makeTexture(descriptor: descriptor) else {
      throw PreviewError("Texture allocation failed.")
    }
    let command = try renderer.encode(surfaces, direction: view, target: texture)
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw PreviewError("GPU error.") }
    var data = Data(count: 448 * 280 * 4)
    data.withUnsafeMutableBytes { p in
      texture.getBytes(p.baseAddress!, bytesPerRow: 448 * 4, from: MTLRegionMake2D(0, 0, 448, 280), mipmapLevel: 0)
    }
    return data
  }
}
