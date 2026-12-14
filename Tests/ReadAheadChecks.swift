// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation

@main @MainActor
enum SkipReadAheadChecks {
    static func main() async throws {
        let start = ContinuousClock.now
        var forward = SkipReadAhead.Prediction(forward: true, now: start)
        for ms in [0, 149, 150, 151, 800, 1150, 2149, 2150, 3000, 3150] {
            let time = 10 + Double(ms) / 1000
            let prediction = forward.next(at: time, duration: 100, interval: 7, now: start + .milliseconds(ms))
            precondition(prediction == ([150, 1150, 2150].contains(ms) ? time + 7 : nil))
        }
        var reverse = SkipReadAhead.Prediction(forward: false, now: start)
        precondition(reverse.next(at: 35, duration: 40, interval: 10, now: start + .seconds(1)) == 25)
        precondition(reverse.next(at: 5, duration: 40, interval: 10, now: start + .seconds(2)) == nil)

        let size: Int64 = 6 << 30
        func window(_ target: Double, indexed: Int64? = nil) -> Range<Int64>? {
            SkipReadAhead.window(size: size, duration: 3600, target: target, indexed: indexed)
        }
        let middle = window(1800)!
        precondition(middle.count == 1 << 20 && middle.contains(size / 2))
        precondition(window(0)?.lowerBound == 0 && window(3599.99)?.upperBound == size)
        precondition(window(1800, indexed: size - 13) == (size - 13)..<size)
        precondition(window(1800, indexed: -1) == nil && window(1800, indexed: size) == nil)
        for invalid in [Double.nan, .infinity, -1, 3600] { precondition(window(invalid) == nil) }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vn-\(UUID()).ts")
        try Data().write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let asset = AVURLAsset(url: url)
        try file.truncate(atOffset: 64 << 20)
        precondition(SkipReadAhead(asset: asset, stamp: CacheStamp(url)!) == nil)
        try file.truncate(atOffset: 80 << 20)
        let stamp = CacheStamp(url)!
        let hints = SkipReadAhead(asset: asset, stamp: stamp)!
        precondition(!hints.isPredicting)
        hints.didSkip(forward: true)
        hints.cancel()
        try await Task.sleep(for: .milliseconds(180))
        precondition(!hints.isPredicting)
        let advised = await SkipReadAhead.advise(asset: asset, stamp: stamp, target: 120, duration: 240)
        precondition(advised && stamp == CacheStamp(url))
        try file.truncate(atOffset: 79 << 20)
        let stale = await SkipReadAhead.advise(asset: asset, stamp: stamp, target: 120, duration: 240)
        precondition(!stale)
        print("PASS local skip hints, bounded windows, cancellation, stale input and 64 MiB threshold")
    }
}
