// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

@main struct SampleCheck {
  static func main() {
    let recordings = [6783, 281, 53974, 28933]
    let counts =
      Array(-1...1500).filter { !recordings.contains($0) } + recordings + [2_589_411, Int.max]
    for n in counts {
      let guided = SamplePlan(count: n, style: .guided).clips
      let pan = SamplePlan(count: n, style: .pan).clips
      precondition(guided.count == min(max(n, 0), 5) && pan.count == guided.count)
      guard n > 0 else { continue }
      let total = guided.reduce(0) { $0 + ($1.end - $1.start) }
      if n >= 1200 { precondition(total == 600) }
      if n == 281 { precondition(total == 253 && guided.map(\.start) == [28, 84, 140, 197, 253]) }
      var frame = 0
      var previousEnd = 0
      for (i, clip) in guided.enumerated() {
        let moving = pan[i]
        precondition(clip.start >= previousEnd && clip.end > clip.start && clip.end <= n)
        precondition(clip.end - clip.start <= 120)
        precondition(moving.start == clip.start && moving.end == clip.end)
        precondition(moving.yaw(at: Int.min) == moving.yaw(at: clip.start))
        precondition(moving.yaw(at: Int.max) == moving.yaw(at: clip.end - 1))
        if n >= 5 && n < Int.max {
          let ideal = Double(n) * Double(2 * i + 1) / 10
          precondition(abs(Double(clip.start) - ideal) <= 0.5)
        }
        let heading = (n == 2 ? 180.0 : 90.0) * Double(i % 4)
        for k in clip.start..<clip.end {
          precondition(clip.yaw(at: k) == heading)
          let expected = 360 * Double(frame) / Double(max(total - 1, 1))
          precondition(abs(moving.yaw(at: k) - expected) < 1e-10)
          frame += 1
        }
        previousEnd = clip.end
      }
      precondition(frame == total)
      if recordings.contains(n) {
        print(
          "frames", n, "starts", guided.map(\.start), "played", total,
          "seconds", Double(total) / frameRate, "degrees_per_second",
          360 * frameRate / Double(total - 1))
      }
    }
    print("PASS", counts.count, "lengths, both styles, exact anchors, coverage and continuity")
  }
}
