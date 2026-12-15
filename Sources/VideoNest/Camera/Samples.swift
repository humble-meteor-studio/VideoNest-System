// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif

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

  init(count: Int, style: TourStyle, sections: Int = 5, seconds: Int = 4, minimum: Int = 0) {
    guard count > 0 else {
      clips = []
      return
    }

    if Double(count) < Double(max(0, minimum)) * frameRate {
      clips = [SampleClip(start: 0, end: count, heading: 0, degreesPerFrame: 0)]
      return
    }
    // Place each sample halfway through its interval, preferring earlier frames on ties.
    let n = min(count, max(1, min(20, sections)))
    let denominator = 2 * n
    let starts = (0..<n).map { i in
      let odd = 2 * i + 1
      let whole = (count / denominator) * odd
      return min(count - 1, whole + ((count % denominator) * odd + n - 1) / denominator)
    }
    let limit = Int((Double(min(60, max(1, seconds))) * frameRate).rounded())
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
