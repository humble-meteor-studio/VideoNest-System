// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit

/// Exercise the transport and AVKit without showing a window, changing
/// system settings, or posting gestures to the user's desktop.
@main @MainActor enum PlayerNavigation {
    struct Failure: Error { let why: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(why: why) }
    }
    static func wait(_ why: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            if ContinuousClock.now > deadline { throw Failure(why: why) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(
            [
                PlayerPreferences.startPaused: true,
                PlayerPreferences.loadMatchingSubtitles: true, PlayerPreferences.skipInterval: 3,
                "resumeFolder": false,
            ], forName: UserDefaults.argumentDomain)
        let p = Playback()
        p.player.isMuted = true
        do {
            try await run(p)
            await p.shutdown()
            print("PASS all")
            fflush(nil)
        } catch {
            print("FAIL", error)
            await p.shutdown()
            exit(1)
        }
    }
    static func run(_ p: Playback) async throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        let a = dir.appendingPathComponent("A.mp4")
        let b = dir.appendingPathComponent("B.mp4")
        let view = ZoomablePlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        view.player = p.player
        view.controlsStyle = .none
        let host = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        host.alphaValue = 0
        host.ignoresMouseEvents = true
        host.contentView = view
        defer { host.orderOut(nil) }
        p.open([a, b], expandSingle: false)
        try await wait("ready") {
            p.phase == .ready && p.activeFile == a && p.canMove(1) && p.audioTracks.options.count == 2
        }
        p.move(1)
        try await wait("next") { p.activeFile == b && p.phase == .ready && p.canMove(-1) }
        p.move(-1)
        try await wait("previous") { p.activeFile == a && p.phase == .ready && p.audioTracks.options.count == 2 }
        try check(p.isPaused && p.player.isMuted, "unwanted state")
        print("PASS next, previous, start paused, mute")
        let panel = PlayerTransport(playback: p)
        guard let item = p.player.currentItem else { throw Failure(why: "no item") }
        guard let audio = try await item.asset.loadMediaSelectionGroup(for: .audible),
            let subs = try await item.asset.loadMediaSelectionGroup(for: .legible)
        else { throw Failure(why: "no tracks") }
        try await wait("tracks") { p.subtitles.options.contains { $0.id == .native(0) } }
        for index in [1, 0, 1] {
            p.audioTracks.select(index)
            try await wait("actual audio selection") {
                item.currentMediaSelection.selectedMediaOption(in: audio) == audio.options[index]
                    && p.audioTracks.selection == index
            }
        }
        p.subtitles.select(.native(0))
        try await wait("embedded text selection") {
            item.currentMediaSelection.selectedMediaOption(in: subs) == subs.options[0]
        }
        // Foundation may return /private/var for a directory opened via
        // /var. Use the discovered menu identity after matching the file.
        let expected = dir.appendingPathComponent("A.sv.srt").resolvingSymlinksInPath()
        var external: SubtitlePlayback.Selection?
        try await wait("external choice") {
            external = p.subtitles.options.first { option in
                guard case .external(let url) = option.id else { return false }
                return url.resolvingSymlinksInPath() == expected
            }?.id
            return external != nil
        }
        guard let external else { throw Failure(why: "missing SRT") }
        p.subtitles.select(external)
        panel.seek(to: 2)
        try await wait("first text") { p.subtitles.text == "First" && abs(panel.currentTime - 2) < 0.05 }
        p.subtitles.setDelay(2)
        try check(p.subtitles.text.isEmpty, "caption delay not applied")
        p.subtitles.setDelay(0)
        try check(p.subtitles.text == "First", "caption delay not cleared")
        panel.seek(to: 6)
        try await wait("second text") { p.subtitles.text == "Second" }
        p.subtitles.select(.off)
        try await wait("text off") { p.subtitles.text.isEmpty && p.subtitles.selection == .off }
        print(
            "PASS AVPlayer audio 1/0/1 and native text confirmed by currentMediaSelection, SRT first/second, delay 2/0, off"
        )
        let output = FrameExport.output()
        item.add(output)
        defer { item.remove(output) }
        func picture(_ target: Double, _ label: String, tolerance: Double = 0.06) async throws {
            var received: Double?
            try await wait(label) {
                let t = item.currentTime()
                guard abs(t.seconds - target) < tolerance, output.hasNewPixelBuffer(forItemTime: t) else {
                    return false
                }
                let s = output.pixelBufferAndDisplayTime(forItemTime: t)
                guard s.pixelBuffer != nil else { return false }
                received = s.itemTimeForDisplay.seconds
                return abs(s.itemTimeForDisplay.seconds - target) < tolerance
            }
            print("PASS", label, "target", target, "decoded", received ?? -1)
        }
        panel.seek(to: 2)
        try await picture(2, "baseline")
        let gesture = TrackpadScrubber(footer: FullScreenFooter())
        try check(gesture.update(p, dx: 80, dy: 0, phase: .began), "begin")
        try await picture(6, "two fingers forward before release")
        try check(gesture.update(p, dx: -40, dy: 0, phase: .changed), "change")
        try await picture(4, "two fingers backward before release")
        try check(gesture.update(p, dx: 0, dy: 0, phase: .ended), "end")
        try await wait("pause") { panel.canStep(1) && !panel.isPlaying }
        panel.step(1)
        try await picture(4.04, "frame forward", tolerance: 0.01)
        panel.step(-1)
        try await picture(4, "frame backward", tolerance: 0.01)
        panel.togglePlaying()
        try await wait("playing") { panel.canSkip && panel.currentTime > 4.1 }
        panel.setRate(1.5)
        try await wait("rate") { panel.rate == 1.5 && p.player.rate == 1.5 }
        panel.setRate(1)
        try await wait("rate restore") { panel.rate == 1 && p.player.rate == 1 }
        try check(PlayerPreferences.skipSeconds == 3, "custom skips")
        for direction in [1, -1] {
            let jump = Double(direction * PlayerPreferences.skipSeconds)
            let expected = panel.currentTime + jump
            panel.skip(jump)
            try await picture(expected, "configured skip \(jump)", tolerance: 0.16)
        }
        panel.togglePlaying()
        try await wait("paused") { !panel.isPlaying && p.isPaused }
        try check(
            p.player.isMuted && item.currentMediaSelection.selectedMediaOption(in: audio) == audio.options[1],
            "after seeks")
        print("PASS 1.5x and 1x, pause, active audio kept across seeks")
        view.layoutSubtreeIfNeeded()
        print("PAN STATE", view.isReadyForDisplay, view.videoBounds, host.isVisible, host.isKeyWindow)
        try await wait("video surface, hidden host") { view.isReadyForDisplay && !view.videoBounds.isEmpty }
        view.magnification = 2
        try await Task.sleep(for: .milliseconds(240))
        func scroller(_ v: NSView) -> NSScrollView? {
            if let s = v as? NSScrollView, s.magnification == view.magnification { return s }
            for child in v.subviews { if let s = scroller(child) { return s } }
            return nil
        }
        guard let sc = scroller(view) else { throw Failure(why: "no scroller") }
        var previous = sc.contentView.bounds.origin
        let time = panel.currentTime
        for sign: Int32 in [1, -1] {
            guard
                let cg = CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                    wheel1: sign * 36, wheel2: sign * 60, wheel3: 0)
            else { throw Failure(why: "no scroll") }
            cg.location = CGPoint(x: 320, y: (NSScreen.screens.first?.frame.height ?? 0) - 180)
            guard let event = NSEvent(cgEvent: cg) else { throw Failure(why: "no event") }
            print("PAN", event.locationInWindow, view.frame, view.magnification, sc.contentView.bounds.origin)
            try check(view.pan(with: event), "pan event rejected")
            let current = sc.contentView.bounds.origin
            print("PAN END", current)
            try check(current != previous, "no movement")
            previous = current
        }
        try check(
            abs(time - panel.currentTime) < 0.001 && !panel.isPlaying && !host.isVisible && !host.isKeyWindow,
            "pan changed playback")
        print("PASS pan while zoomed, fixed paused position, no focus")
        let footer = FullScreenFooter(mouseButtonDown: { false })
        for fullScreen in [false, true] {
            footer.setFullScreen(fullScreen)
            footer.updateSidebarPointer(isAtEdge: true, isInsideSidebar: false)
            try check(footer.isSidebarVisible, "left edge")
            footer.pointerLeftWindow()
            try await Task.sleep(for: .milliseconds(500))
            try check(footer.isSidebarVisible, "sidebar left early")
            footer.updateSidebarPointer(isAtEdge: false, isInsideSidebar: true)
            try await Task.sleep(for: .milliseconds(750))
            try check(footer.isSidebarVisible, "sidebar hid under pointer")
            footer.pointerLeftWindow()
            try await Task.sleep(for: .milliseconds(1200))
            try check(!footer.isSidebarVisible, "sidebar stayed visible")
            footer.setPinned(true)
            try await Task.sleep(for: .milliseconds(1200))
            try check(footer.isSidebarVisible, "pinned sidebar hidden")
            footer.setPinned(false)
            footer.resetSidebar()
            print("PASS sidebar timer, hover and pin model, full screen flag", fullScreen)
        }
    }
}
