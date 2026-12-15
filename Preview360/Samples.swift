// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

enum TourStyle: String, CaseIterable, Sendable {
  case guided, pan
}

struct SampleClip: Sendable, Equatable {
  let start: Int
  let end: Int  // Exclusive
  fileprivate let heading: Double
  fileprivate let degreesPerFrame: Double

  // Frame-based angles stay deterministic after pauses and dropped frames.
  func yaw(at frame: Int) -> Double {
    let offset = min(max(frame, start), end - 1) - start
    return heading + Double(offset) * degreesPerFrame
  }
}

struct SamplePlan: Sendable {
  let clips: [SampleClip]

  init(count: Int, style: TourStyle) {
    guard count > 0 else {
      clips = []
      return
    }

    // Round to the closest frame at each tenth of the recording's duration.
    // Prefer the earlier frame on ties, so a five-frame take visits all five.
    let starts = [1, 3, 5, 7, 9].map { tenth in
      min(count - 1, (count / 10) * tenth + ((count % 10) * tenth + 4) / 10)
    }
    let limit = Int((4 * frameRate).rounded())
    var ranges = [Range<Int>]()
    for (start, next) in zip(starts, starts.dropFirst() + [count]) where start < next {
      ranges.append(start..<(start + min(limit, next - start)))
    }

    // Use identical footage for both styles. Skip gaps in source time when
    // computing the pan, so a seek cannot produce a jump in heading.
    let frameCount = ranges.reduce(0) { $0 + $1.count }
    let step = style == .pan && frameCount > 1 ? 360.0 / Double(frameCount - 1) : 0
    var offset = 0
    clips = ranges.enumerated().map { index, range in
      defer { offset += range.count }
      let fixed = (index * (ranges.count == 2 ? 180 : 90)) % 360
      return SampleClip(
        start: range.lowerBound, end: range.upperBound,
        heading: style == .guided ? Double(fixed) : Double(offset) * step,
        degreesPerFrame: step)
    }
  }
}
