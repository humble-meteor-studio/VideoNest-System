// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import Foundation
import MetalKit

@main @MainActor struct TourCheck {
  static func main() async {
    do {
      try await run()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "test system failure")
      exit(1)
    }
  }
  static func run() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let fm = FileManager.default
    let store = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: store, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: store) }
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    func player() -> Player {
      let p = Player(gpu: gpu)
      p.muted = true
      return p
    }
    let p = player()
    defer { p.closeIntegrated() }
    func check(_ ok: Bool, _ what: String) throws { if !ok { throw PreviewError(what) } }
    func wait(_ reason: String, seconds: Double = 6, _ predicate: () -> Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
      while !predicate() {
        try check(ContinuousClock.now < deadline && p.notice == nil, "timeout " + reason)
        try await Task.sleep(for: .milliseconds(5))
      }
    }
    let takes = try await TakeScan.scan(dir)
    try check(takes.count == 4, "fixture")
    p.openIntegrated(takes[0])
    try await wait("open") { takes.count == 4 && p.image != nil && p.total == 6783 }
    let first = takes[0]
    let short = takes[1]
    let frozen = p.image
    p.setMode(.dual)
    p.focus(x: 0.75, y: 0.5, aspect: 1.6)
    try check(p.image === frozen && p.direction.yaw == 180 && p.mode == .single, "rear view")
    p.setMode(.panorama)
    p.focus(x: 0.5, y: 0.5, aspect: 2)
    try check(p.image === frozen && p.direction.yaw == 180 && p.mode == .single, "panorama")
    p.openIntegrated(short)
    try await wait("advance") { p.image != nil && p.total == 281 }
    let desc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 1280, height: 800, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .private
    let target = gpu.device.makeTexture(descriptor: desc)!
    for group in [short, first] {
      p.openIntegrated(group)
      try await wait("ready") { p.image != nil && p.total == group.count }
      for style in TourStyle.allCases {
        let clips = SamplePlan(count: p.total, style: style).clips
        var valid = true
        var seen = Set<Int>()
        var count = 0
        var previous = -1
        let observation = p.$image.sink { value in
          guard let value else { return }
          let n = value.pair.index
          guard let i = clips.firstIndex(where: { ($0.start..<$0.end).contains(n) }),
            n > previous, abs(p.direction.yaw - clips[i].yaw(at: n)) < 0.00001,
            p.sampleNumber == i + 1,
            !value.isProxy, p.mode == .single, p.tour == style,
            let cmd = try? gpu.encode(value, direction: p.direction, target: target, mode: p.mode)
          else {
            if p.tour != nil {
              if valid {
                print("Unexpected frame", n, "after", previous, "section", p.sampleNumber,
                      "yaw", p.direction.yaw, "proxy", value.isProxy)
              }
              valid = false
            }
            return
          }
          previous = n
          count += 1
          seen.insert(i)
          cmd.commit()
          cmd.waitUntilCompleted()
          if cmd.status != .completed { valid = false }
        }
        let start = ContinuousClock.now
        p.playSamples(style)
        try await wait("tour completion", seconds: 36) { p.tour == nil }
        observation.cancel()
        print(
          style.rawValue, "source", group.count, "frames", count, "sections", seen.count,
          "duration", start.duration(to: .now))
        try check(
          valid && seen.count == 5 && !p.playing && p.index == clips.last!.end - 1
            && p.audio?.isRunning == false && !p.audioUnavailable,
          "Invalid tour. Order and rendering \(valid), sections \(seen.count), playing \(p.playing), "
            + "last frame \(p.index) expected \(clips.last!.end - 1), "
            + "audio stopped \(p.audio?.isRunning == false), unavailable \(p.audioUnavailable)")
      }
    }
    p.playSamples(.guided)
    try await wait("jump") {
      p.index == SamplePlan(count: first.count, style: .guided).clips[0].start
    }
    p.rotate(32, 12)
    let stop = p.index
    let direction = p.direction
    try await Task.sleep(for: .milliseconds(400))
    try check(
      !p.playing && p.tour == nil && p.index == stop && p.direction == direction
        && p.audio?.isRunning == false, "manual input while seeking")
    p.playSamples(.pan)
    try await wait("pan") { p.direction.yaw > 1 && p.audio?.isRunning == true }
    p.rotate(8, -3)
    let frame = p.image
    try await Task.sleep(for: .milliseconds(200))
    try check(p.image === frame && !p.playing && p.tour == nil, "automatic pan not cancelled")
    p.playSamples(.guided)
    p.seek(42, resume: false)
    try await wait("take over") { p.index == 42 && !p.playing && p.tour == nil }
    p.playSamples(.pan)
    p.openIntegrated(short)
    try await wait("cancel switch") {
      p.total == 281 && p.image != nil && p.index == 0 && p.tour == nil
    }
    p.seek(138, resume: false)
    try await wait("checkpoint") { p.index == 138 }
    p.closeIntegrated()
    let next = player()
    defer { next.closeIntegrated() }
    next.openIntegrated(short, at: 138)
    try await wait("resume") { next.current == short && next.image != nil && next.index == 138 }
    try check(!next.playing, "resume paused")
    var completions: [Bool] = []
    next.onSamplesEnded = { completions.append($0) }
    next.muted = false
    next.playSamples(.guided, count: 2, seconds: 1, minimum: 0, sound: false)
    try check(next.sampleTotal == 2 && next.muted, "custom samples and sound")
    try await wait("finished") { completions == [true] }
    try check(!next.muted && !next.playing, "restore audio")
    next.playSamples(.guided, count: 5, seconds: 1, minimum: 30, sound: false)
    try check(next.sampleTotal == 1, "short take should play continuously")
    next.rotate(10, -5)
    try check(completions == [true, false] && !next.muted && !next.playing, "stop on manual control")
    print("rear inspection, cancel on rotation, seek, switch, resume and custom sample settings OK")
  }
}
