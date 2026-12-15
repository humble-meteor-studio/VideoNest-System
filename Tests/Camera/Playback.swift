import AVFoundation
import Combine
import Darwin
// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import MetalKit

func now() -> Double { ProcessInfo.processInfo.systemUptime }
func footprint() -> Int {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(
    MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
  let result = withUnsafeMutablePointer(to: &info) { p in
    p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { q in
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), q, &count)
    }
  }
  return result == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : -1
}

@main @MainActor struct PlaybackCheck {
  static func main() async {
    do {
      try await run()
      print("PASS")
    } catch {
      print("FAIL", error.localizedDescription)
      exit(1)
    }
  }
  static func require(_ value: Bool, _ what: String) throws {
    if !value { throw PreviewError(what) }
  }
  static func wait(_ p: Player, _ reason: String, _ predicate: () -> Bool) async throws {
    let deadline = now() + 5
    while !predicate() {
      if let message = p.message { throw PreviewError(message) }
      try require(now() < deadline, "timeout: " + reason)
      try await Task.sleep(for: .milliseconds(2))
    }
  }
  static func run() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    let p = Player(gpu: gpu)
    p.muted = true
    defer { p.closeIntegrated() }
    let desc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 2120, height: 1300, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .private
    let texture = gpu.device.makeTexture(descriptor: desc)!
    var collecting = false
    var samples = [Double]()
    var rendered = 0
    var missed = 0
    var last = -1
    var gpuError = false
    let subscription = p.$image.sink { value in
      guard let surfaces = value else { return }
      do {
        let cmd = try gpu.encode(surfaces, direction: p.direction, target: texture)
        cmd.commit()
        cmd.waitUntilCompleted()
        if cmd.status != .completed { gpuError = true }
        if collecting && !surfaces.isProxy, let clock = p.audio, clock.isRunning {
          let n = surfaces.pair.index
          missed += max(0, n - last - 1)
          last = n
          rendered += 1
          samples.append(abs(clock.seconds - pts(n).seconds) * 1000)
        }
      } catch { gpuError = true }
    }
    defer { subscription.cancel() }
    let counts = [6783, 281, 53974, 28933]
    let takes = try await TakeScan.scan(folder)
    try require(takes.count == counts.count, "expected four recordings")
    if let option = CommandLine.arguments.dropFirst(2).first, ["--full-shortest", "--full-all"].contains(option) {
      let selected = option == "--full-all" ? takes : [takes.min { $0.count < $1.count }!]
      for take in selected {
        p.openIntegrated(take)
        try await wait(p, "initial master") { p.image?.isProxy == false && p.index == 0 }
        try require(p.audio?.muted == true && p.current == take && !gpuError, "opening frame")
        samples.removeAll(keepingCapacity: true)
        rendered = 1  // First master rendered while paused. Measure sync from the next frame.
        last = 0
        missed = 0
        collecting = true
        let baseline = footprint()
        var peak = baseline
        var peakGPU = 0
        var next = 0.0
        let start = now()
        p.toggle()
        while p.playing {
          try await Task.sleep(for: .milliseconds(50))
          let elapsed = now() - start
          try require(!p.audioUnavailable && p.audio?.muted == true && elapsed < p.duration + 8, "clock")
          let memory = footprint()
          let gpuMB = gpu.device.currentAllocatedSize / 1_048_576
          peak = max(peak, memory)
          peakGPU = max(peakGPU, gpuMB)
          if elapsed >= next {
            print("full sec", Int(elapsed), "footprint_MiB", memory, "gpu_MiB", gpuMB)
            next += 5
          }
        }
        collecting = false
        let elapsed = now() - start
        try require(p.index == take.count - 1 && p.audio?.isRunning == false &&
                    p.image?.isProxy == false && !gpuError && !samples.isEmpty, "last frame")
        try require(abs(elapsed - p.duration) < 2, "wall time")
        try require(peak > 0 && peak - baseline < 512 && peakGPU < 1024, "memory budget")
        samples.sort()
        let p95 = samples[samples.count * 95 / 100]
        print("full duration", elapsed, "frames", take.count, "rendered", rendered,
              "missed", missed, "median_ms", samples[samples.count/2], "p95_ms", p95,
              "peak_MiB", peak, "peak_gpu_MiB", peakGPU)
        try require(p95 < 1000 / frameRate && rendered + missed == take.count, "full sync")
        p.closeIntegrated()
        try require(p.audio == nil && p.image == nil && p.proxy == nil, "full release")
      }
      return
    }
    for (i, n) in counts.enumerated() {
      let before = now()
      p.openIntegrated(takes[i])
      try await wait(p, "load") { p.total == n && p.image != nil }
      print("sample", i + 1, "open_ms", Int((now() - before) * 1000))
      try require(p.audio?.muted == true && p.index == 0, "missing audio")
      try await wait(p, "compatible LRV") { p.proxy != nil }
      p.rotate(32, 12)
      p.zoom(0.75)
      let dir = p.direction
      let start = now()
      p.scrub(n / 4, final: false)
      try await wait(p, "drag") { p.index == n / 4 && p.image?.isProxy == true }
      print("sample", i + 1, "first_proxy_ms", Int((now() - start) * 1000))
      for j in 1...40 {
        p.scrub(j * 17 % n, final: false)
        try await Task.sleep(for: .milliseconds(3))
      }
      p.scrub(n / 2, final: true)
      try await wait(p, "release") { !p.playing && p.index == n / 2 && p.image?.isProxy == false }
      try require(p.direction == dir && p.audio?.isRunning == false, "drag state")
      let baseline = p.index
      for delta in [-1, 1, -1, 1] {
        let to = p.index + delta
        p.step(delta)
        try await wait(p, "step") { p.index == to && p.image?.isProxy == false }
      }
      try require(p.index == baseline && p.audio?.isRunning == false, "step")
      for ms in [0, 10, 25, 55] {
        for delta in [-1, 1] {
          let goal = p.index + delta * 2
          p.step(delta)
          if ms > 0 { try await Task.sleep(for: .milliseconds(ms)) }
          p.step(delta)
          try await wait(p, "two successive steps") { p.index == goal && p.position == goal }
        }
      }
      try require(p.index == baseline && !p.playing, "rapid steps keep accurate position")
      p.toggle()
      try await wait(p, "start") { p.index >= baseline + 5 && p.audio?.isRunning == true }
      for j in 1...20 {
        p.seek(j * 137 % n, resume: true)
        try await Task.sleep(for: .milliseconds(4))
      }
      let dest = n / 3
      let jump = now()
      p.seek(dest, resume: true)
      try await wait(p, "latest") { p.index == dest }
      let imageMS = Int((now() - jump) * 1000)
      try await wait(p, "audio") { p.audio?.isRunning == true }
      print("sample", i + 1, "burst_final_ms", imageMS, "audio_ms", Int((now() - jump) * 1000))
      try require(p.direction == dir && p.playing && p.audio?.muted == true, "resumed")
      p.scrub(n / 2, final: false)
      try await wait(p, "moving drag") { p.index == n / 2 && p.image?.isProxy == true }
      p.scrub(n / 4, final: true)
      try await wait(p, "resume") {
        p.playing && p.index >= n / 4 && p.index < n / 4 + 5 && p.audio?.isRunning == true
      }
      try require(p.image?.isProxy == false && p.direction == dir, "source restore")
      last = p.index
      collecting = true
      let duration = i == 2 ? Double(CommandLine.arguments.dropFirst(2).first ?? "10")! : 2
      let t0 = now()
      var measure = 0
      while now() - t0 < duration {
        try await Task.sleep(for: .milliseconds(50))
        try require(p.playing && p.audio?.isRunning == true && !p.audioUnavailable, "clock stopped")
        if now() - t0 >= Double(measure) {
          print(
            "sample", i + 1, "sec", measure, "footprint_MiB", footprint(), "gpu_MiB",
            gpu.device.currentAllocatedSize / 1_048_576)
          measure += 5
        }
      }
      collecting = false
      p.pause()
      let frozen = p.image
      let time = p.audio?.seconds
      try await Task.sleep(for: .milliseconds(120))
      try require(
        p.image === frozen && p.audio?.seconds == time && p.direction == dir, "drift paused")
      p.seek(n - 5, resume: true)
      try await wait(p, "tail") { p.index == n - 1 && !p.playing }
      try require(
        p.audio != nil && p.audio?.isRunning == false && p.image?.isProxy == false, "tail")
      p.toggle()
      try await wait(p, "replay") { p.index < 10 && p.playing && p.audio?.isRunning == true }
      p.seek(n - 12, resume: true)
    }
    p.openIntegrated(takes[2])
    try await wait(p, "cancel on switch") { p.total == counts[2] && p.index == 0 && p.audio != nil }
    try await Task.sleep(for: .milliseconds(250))
    try require(!p.playing && p.index == 0 && p.audio?.isRunning == false, "stale seek")
    try require(!gpuError && rendered > 100, "render")
    samples.sort()
    print(
      "rendered", rendered, "skipped", missed, "median_ms", samples[rendered / 2], "p95_ms",
      samples[rendered * 95 / 100], "max_ms", samples.last!)
    try require(samples[rendered * 95 / 100] < 1000 / frameRate, "sync")
  }
}
