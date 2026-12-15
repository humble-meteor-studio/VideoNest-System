// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Muted local integration test. Measure the first new frame available for
/// display at the player clock, not the seek callback or physical scan-out.
@main @MainActor
enum SkipLatency {
    struct Failure: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let playback = PlaybackCoordinator()
        playback.player.isMuted = true
        var failed = false
        let paths = CommandLine.arguments.dropFirst()
        for (index, path) in paths.enumerated() {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let stamp = CacheStamp(url)
            defer { playback.close() }
            do {
                guard stamp != nil else { throw Failure("Missing input") }
                try await check(url, index: index + 1, playback)
                guard CacheStamp(url) == stamp else { throw Failure("Input changed") }
                print("PASS", index + 1)
            } catch {
                print("FAIL", index + 1, (error as? Failure)?.reason ?? "Media error")
                failed = true
            }
        }
        await playback.shutdown()
        if paths.isEmpty || failed { exit(1) }
    }

    static func check(_ url: URL, index: Int, _ playback: PlaybackCoordinator) async throws {
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func wait(_ reason: String, _ done: () throws -> Bool) async throws {
            let deadline = now() + 10
            while try !done() {
                if case .failed = playback.phase { throw Failure("Playback failure during " + reason) }
                guard now() < deadline else { throw Failure("Timeout waiting for " + reason) }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        let env = ProcessInfo.processInfo.environment
        let loops = Int(env["VN_SKIP_LOOPS"] ?? "1") ?? 0
        let settle = Int(env["VN_SKIP_SETTLE_MS"] ?? "500") ?? -1
        let seconds = Int(env["VN_SKIP_SECONDS"] ?? "5") ?? 0
        let reversals = Int(env["VN_SKIP_REVERSALS"] ?? "0") ?? -1
        let burstsOnly = env["VN_SKIP_BURSTS_ONLY"] == "1"
        let hold = env["VN_SKIP_HOLD"] == "1"
        if hold && (burstsOnly || env["VN_SKIP_STRESS"] == "1" || reversals != 0) {
            throw Failure("Run held-key and other skip modes separately")
        }
        let stress = Int(env["VN_SKIP_STRESS"] ?? "0") ?? -1
        let cold = Int(env["VN_SKIP_COLD_MS"] ?? "0") ?? -1
        guard (1...10).contains(loops), (0...5000).contains(settle),
              (1...3600).contains(seconds), (0...1).contains(reversals),
              (0...1).contains(stress), cold == 0 || (!hold && !burstsOnly && stress == 0 && (5500...30_000).contains(cold)) else {
            throw Failure("Check loop count and intervals. Run stress and cold tests separately.")
        }
        UserDefaults.standard.register(defaults: [PlayerPreferences.skipInterval: seconds])
        guard PlayerPreferences.skipSeconds == seconds else { throw Failure("Use an isolated test home") }
        let player = playback.player
        playback.open(url)
        try await wait("open") { playback.phase == .ready && player.timeControlStatus == .playing }
        guard let route = playback.itemSource, let item = player.currentItem,
              let track = try await item.asset.loadTracks(withMediaType: .video).first else {
            throw Failure("Expected a video track")
        }
        print("ROUTE", index, url.pathExtension.lowercased(), route.label)
        if env["VN_SKIP_SYSTEM"] != "1" {
            guard case .decoded = route else { throw Failure("Expected built-in decoder") }
        }
        let fps = Double(try await track.load(.nominalFrameRate))
        guard fps > 0, item.duration.isNumeric, item.duration.seconds >= 60 else {
            throw Failure("Expected a constant-rate clip of at least one minute")
        }
        let interval = 1 / fps
        let layer = AVPlayerLayer(player: player)
        let output = FrameExport.output()
        item.add(output)
        defer { item.remove(output); layer.player = nil }
        func audioEnabled() -> Bool { item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio } }
        func picture(at t: CMTime) -> Double? {
            guard output.hasNewPixelBuffer(forItemTime: t) else { return nil }
            let frame = output.pixelBufferAndDisplayTime(forItemTime: t)
            let pts = frame.itemTimeForDisplay.seconds
            guard frame.pixelBuffer != nil, abs(pts - t.seconds) < interval + 0.003 else { return nil }
            return pts
        }
        try await wait("initial picture and audio") {
            layer.isReadyForDisplay && audioEnabled() && picture(at: item.currentTime()) != nil
        }

        // First frame and .playing can arrive in either order. Sample both,
        // then require another moving frame outside the timing measurement.
        func measure(_ steps: [Int], label: String, stressGap: Int? = nil, clampStart: Bool = false) async throws {
            let startTime = item.currentTime().seconds
            var target = startTime
            let lower = item.seekableTimeRanges.first?.timeRangeValue.start.seconds ?? 0
            for step in steps {
                target += Double(step)
                if clampStart && target < lower {
                    target = lower
                    continue
                }
                guard target >= 1, target < item.duration.seconds - 2 else { throw Failure("Skip outside clip") }
            }
            let gap = stressGap ?? 35
            var key = now()
            let firstKey = key
            for (n, step) in steps.enumerated() {
                if n != 0 && gap > 0 { try await Task.sleep(for: .milliseconds(gap)) }
                key = now()
                playback.skip(Double(step))
            }
            var shown: Double?, playing: Double?, displayTime: Double?
            // Account for playback between presses without ever accepting an
            // entire dropped step, even if the main actor was busy.
            let tolerance = min(Double(seconds) * 0.5, (steps.count == 1 ? 0 : key - firstKey) + interval + 0.01)
            defer {
                if shown == nil || playing == nil {
                    print("INCOMPLETE", label, "target", target, "clock", item.currentTime().seconds,
                          "saw_target_clock", playing != nil, "saw_target_frame", shown != nil,
                          "status", player.timeControlStatus.rawValue)
                }
            }
            try await wait(label) {
                let t = item.currentTime()
                if playing == nil && player.timeControlStatus == .playing && abs(t.seconds - target) < tolerance {
                    playing = now()
                }
                if shown == nil, let pts = picture(at: t), abs(pts - target) < tolerance {
                    shown = now()
                    displayTime = pts
                }
                return shown != nil && playing != nil
            }
            guard let shown, let playing, let displayTime else { throw Failure("Missing observation") }
            func ms(_ seconds: Double) -> Int { Int((seconds * 1000).rounded()) }
            try await wait("motion after " + label) {
                guard player.timeControlStatus == .playing, audioEnabled(),
                      let pts = picture(at: item.currentTime()) else { return false }
                return pts > displayTime && pts - displayTime <= now() - shown + 2 * interval
            }
            let motion = now()
            if stressGap != nil {
                // A stale completion can seek away after the right picture
                // briefly appears. Observe continued playback at the final target.
                try await wait("stable destination after " + label) {
                    let t = item.currentTime()
                    guard player.currentItem === item, t.isNumeric,
                          t.seconds >= displayTime - interval,
                          t.seconds <= displayTime + (now() - shown) + 2 * interval else {
                        throw Failure("Lost final destination after " + label)
                    }
                    guard player.timeControlStatus == .playing, audioEnabled(),
                          let pts = picture(at: t) else { return false }
                    return pts - displayTime >= max(0.2, 3 * interval)
                }
            }
            print(stressGap == nil ? "SKIP" : "STRESS", index, label, "frame_ms", ms(shown - key),
                  "playing_ms", ms(playing - key), "offset_ms", ms(displayTime - target), "motion_ms", ms(motion - key))
        }

        for _ in 0..<loops {
            // Use an interior anchor to avoid clamping at the beginning.
            let anchor = item.duration.seconds * 0.36
            playback.skip(anchor - item.currentTime().seconds)
            try await wait("anchor") {
                guard player.timeControlStatus == .playing, let pts = picture(at: item.currentTime()) else { return false }
                return abs(pts - anchor) < 0.2
            }
            if hold {
                // Cross several coalescing windows and require the complete distance,
                // a frame at the final destination and sustained forward motion.
                for step in [seconds, -seconds] {
                    try await Task.sleep(for: .milliseconds(settle))
                    try await measure(Array(repeating: step, count: 18),
                                      label: step > 0 ? "held-forward" : "held-back", stressGap: 35)
                }
                continue
            }
            if cold != 0 {
                // Let recent skip prediction expire during ordinary playback.
                try await Task.sleep(for: .milliseconds(cold))
                try await measure([seconds], label: "cold-forward")
                continue
            }
            if !burstsOnly {
                for step in [seconds, seconds, -seconds, -seconds] {
                    try await Task.sleep(for: .milliseconds(settle))
                    try await measure([step], label: step > 0 ? "forward" : "back")
                }
            }
            for step in [seconds, -seconds] {
                try await Task.sleep(for: .milliseconds(settle))
                try await measure([step, step, step], label: step > 0 ? "burst-forward" : "burst-back")
            }
            if reversals == 1 {
                try await Task.sleep(for: .milliseconds(settle))
                try await measure([seconds, -seconds, seconds], label: "reversal")
            }
            if stress == 1 {
                // Exercise synchronous accumulation, interruption of a pending
                // seek, and stale completions that refer to the same target.
                let f = seconds, b = -seconds
                try await measure([b, f, b, f, b, b], label: "same-turn", stressGap: 0)
                try await measure([f, f, b, f, b, f, f], label: "latest-forward", stressGap: 7)
                try await measure([b, f, b, f, b, f, b], label: "revisit-back", stressGap: 20)
                try await measure([-Int(item.duration.seconds.rounded(.up)), f],
                                  label: "reverse-at-start", stressGap: 0, clampStart: true)
            }
        }

        if stress == 1, route == .decoded(.matroska) {
            // Override a coalesced repeat from the native timeline. An older
            // key must not pull the clock back or resume a paused player.
            let first = item.currentTime().seconds + Double(seconds)
            playback.skip(Double(seconds))
            try await wait("first burst destination") { abs(item.currentTime().seconds - first) < 0.1 }
            playback.skip(Double(seconds))
            try await Task.sleep(for: .milliseconds(5))
            let manual = CMTime(seconds: item.duration.seconds * 0.6, preferredTimescale: 60_000)
            let accepted = await item.seek(to: manual, toleranceBefore: .zero, toleranceAfter: .zero)
            try await Task.sleep(for: .milliseconds(300))
            guard accepted, player.timeControlStatus == .playing,
                  abs((item.currentTime() - manual).seconds) < 1 else {
                throw Failure("Queued repeat displaced a timeline seek")
            }
            print("TIMELINE", index, "manual seek superseded queued repeat")
        }
        if stress == 1 {
            // A queued key must not move the playhead after pausing and
            // stepping. Keep observing past the MPEG recovery window.
            let initial = item.currentTime().seconds
            playback.skip(Double(seconds))
            player.pause()
            guard playback.canStepFrame(1) else { throw Failure("Cannot step after a burst") }
            playback.stepFrame(1)
            try await wait("step after a queued key") {
                let t = item.currentTime()
                guard player.timeControlStatus == .paused, let pts = picture(at: t) else { return false }
                return pts > initial - 0.003 && pts < initial + 3 * interval
            }
            let paused = item.currentTime()
            try await Task.sleep(for: .milliseconds(400))
            guard player.timeControlStatus == .paused, item.currentTime() == paused else {
                throw Failure("Stale seek displaced a paused frame")
            }
            player.play()
            try await wait("resume after stepping") { player.timeControlStatus == .playing }
            playback.skip(Double(seconds))
            playback.skip(-Double(seconds))
            playback.close()
            try await Task.sleep(for: .milliseconds(50))
            guard player.currentItem == nil && playback.phase == .empty else {
                throw Failure("Stale seek after closing")
            }
            print("LIFECYCLE", index, "pause, step, resume and close")
        }
    }
}
