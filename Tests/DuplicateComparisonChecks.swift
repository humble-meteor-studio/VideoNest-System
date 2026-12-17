// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

@main @MainActor enum DuplicateComparisonChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!)
        let a = DuplicateFile(scratch.appendingPathComponent("long.mp4"))!
        let b = DuplicateFile(scratch.appendingPathComponent("short.mp4"))!
        let player = DuplicateComparisonPlayer()
        defer { player.stop() }
        func wait(_ label: String, _ condition: () -> Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            fatalError("\(label): \(player.position), \(player.sides.map { $0.player.currentTime().seconds }), \(player.failure ?? "no error")")
        }
        func aligned(at time: Double) -> Bool {
            player.sides.allSatisfy { abs($0.player.currentTime().seconds - $0.start - time) < 0.003 }
        }
        await player.load([a, b], offsets: [a.url: 0.5, b.url: -0.5], selected: a.url)
        precondition(player.ready && !player.playing && player.sides.count == 2)
        let left = player.sides[0], right = player.sides[1]
        precondition(left.start == 1 && right.start == 0 && abs(player.duration - 4) < 0.05)
        precondition(left.info.videoTracks.first?.width == 320 && right.info.videoTracks.first?.width == 160)
        precondition(left.info.subtitleTracks.count == 1 && right.info.subtitleTracks.isEmpty)
        precondition(!left.player.isMuted && right.player.isMuted)
        player.listen(to: b.url)
        precondition(left.player.isMuted && !right.player.isMuted)
        player.listen(to: nil)
        precondition(left.player.isMuted && right.player.isMuted)
        try await wait("initial alignment") { aligned(at: 0) }
        print("PASS silent load, metadata, sound selection and shared interval")

        player.seek(to: 1)
        player.step(1)
        try await wait("forward") { aligned(at: 1.04) }
        player.step(-1)
        try await wait("back") { aligned(at: 1) }
        player.switchSide()
        precondition(player.solo && player.focus == b.url && aligned(at: 1))
        player.switchSide()
        precondition(player.focus == a.url && aligned(at: 1))
        player.show(nil)
        precondition(!player.solo)
        player.togglePlayback()
        try await wait("playing") { player.position > 1.25 }
        func checkSync(_ phase: String) async throws {
            var peak = 0.0
            var rawPeak = 0.0
            let host = CMClockGetHostTimeClock()
            let clockA = left.player.currentItem!.timebase!
            let clockB = right.player.currentItem!.timebase!
            for _ in 0..<8 {
                let t = CMClockGetTime(host)
                let a = CMSyncConvertTime(t, from: host, to: clockA).seconds - left.start
                let b = CMSyncConvertTime(t, from: host, to: clockB).seconds - right.start
                let raw = abs(left.player.currentTime().seconds - right.player.currentTime().seconds - 1)
                rawPeak = max(rawPeak, raw)
                let drift = abs(a - b)
                precondition(drift < 0.04 && left.player.rate == 1 && right.player.rate == 1,
                    "\(phase) drift=\(drift) s; A=\(a) B=\(b); rates \(left.player.rate) \(right.player.rate); sequential=\(raw)")
                peak = max(peak, drift)
                try await Task.sleep(for: .milliseconds(20))
            }
            print("PASS \(phase) peak drift \(peak) s (sequential reads \(rawPeak) s)")
        }
        try await checkSync("start")
        // A genuine clock divergence must not persist to the next scene.
        let before = player.position
        right.player.rate = 0.5
        precondition(right.player.rate == 0.5)
        try await wait("resync") { right.player.rate == 1 && player.position > before + 0.30 }
        try await checkSync("resync")
        player.scrub(true)
        for i in 1...20 { player.seek(to: Double(i) / 10) }
        try await wait("scrub") { left.player.rate == 0 && right.player.rate == 0 }
        player.scrub(false)
        try await wait("resume") { player.position > 2.15 }
        try await checkSync("resume")
        player.togglePlayback()
        try await wait("pause") { aligned(at: player.position) && !player.playing }
        player.skip(-9)
        try await wait("clamp") { aligned(at: 0) }
        print("PASS stepping, A/B, coordinated playback, scrub, pause and skip")

        player.seek(to: player.duration - 0.25)
        player.togglePlayback()
        try await wait("end of overlap") { !player.playing && player.position == player.duration }
        player.togglePlayback()
        try await wait("replay") { player.position > 0.1 && player.position < 1 }
        let copy = scratch.appendingPathComponent("third.mp4")
        try FileManager.default.copyItem(at: b.url, to: copy)
        let c = DuplicateFile(copy)!
        player.togglePlayback()
        player.seek(to: 1)
        player.show(b.url)
        await player.load([a, c], offsets: [a.url: 0.5], selected: c.url)
        precondition(player.solo && player.focus == c.url && player.audio == nil)
        try await wait("new B at same A time") { aligned(at: 1.5) }
        print("PASS replacing B preserves A time, solo and mute")
        await player.load([b], offsets: [:], selected: b.url)
        precondition(player.ready && !player.playing && player.sides.count == 1)
        precondition(left.player.currentItem == nil && right.player.currentItem == nil)
        print("PASS end of overlap, replay and single preview")

        let url = scratch.appendingPathComponent("unsupported.mp4")
        try Data([0, 1, 2]).write(to: url, options: .withoutOverwriting)
        let unsupported = DuplicateFile(url)!
        await player.load([unsupported], offsets: [:], selected: url)
        precondition(!player.ready && !player.loading)
        await player.load([unsupported, b], offsets: [:], selected: url)
        precondition(player.ready && player.sides.count == 1 && player.sides.first?.url == b.url)
        player.togglePlayback()
        player.stop()
        try await Task.sleep(for: .milliseconds(200))
        precondition(!player.playing && player.sides.isEmpty && player.position == 0)
        try Data([0, 1, 2, 3]).write(to: url)
        await player.load([unsupported], offsets: [:], selected: url)
        precondition(player.stamps[url] == nil && !player.ready)
        print("PASS unavailable or changed media and stale seek teardown")

        // No visible window, input events, saved preferences or user media.
        let view = DuplicateComparisonView(player: player, files: [a, b], offsets: [a.url: 1],
            selected: .constant(a.url), health: HealthScan(), expanded: false, toggleExpanded: {})
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 670, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func layers(_ view: NSView) -> [AVPlayerLayer] {
            [view.layer as? AVPlayerLayer].compactMap { $0 } + view.subviews.flatMap { layers($0) }
        }
        try await wait("side by side") {
            host.layoutSubtreeIfNeeded()
            return layers(host).filter { $0.player != nil && $0.bounds.width > 300 && $0.bounds.height > 150 }.count == 2
        }
        let items = player.sides.map { $0.player.currentItem }
        player.switchSide()
        try await wait("solo") {
            host.layoutSubtreeIfNeeded()
            return layers(host).contains { $0.player === player.sides.last?.player && $0.bounds.width > 640 }
        }
        window.setContentSize(NSSize(width: 1080, height: 640))
        try await wait("expanded") {
            host.layoutSubtreeIfNeeded()
            return layers(host).contains { $0.player === player.sides.last?.player && $0.bounds.width > 1060 }
        }
        precondition(items.elementsEqual(player.sides.map { $0.player.currentItem }, by: { $0 === $1 }))
        precondition(!window.isVisible)
        print("PASS offscreen split, solo and expanded layout; both player items retained")
    }
}
