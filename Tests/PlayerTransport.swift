// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Drive the same commands as the floating panel and check each engine independently.
/// No window or synthetic keyboard input is needed.
@main @MainActor
enum PlayerTransportChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        // Different test executables may share a preferences domain on macOS.
        // Set the launch policy only for this process.
        let defaults = UserDefaults.standard
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain([PlayerPreferences.startPaused: true], forName: UserDefaults.argumentDomain)
        let playback = Playback()
        playback.player.isMuted = true
        do {
            try await run(playback, folder: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
            await playback.shutdown()
        } catch {
            print("FAIL", playback.activeFile?.lastPathComponent ?? "open", error)
            await playback.shutdown()
            exit(1)
        }
    }

    static func wait(_ playback: Playback, _ why: String, _ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !done() {
            if case .failed(let reason) = playback.phase { throw Failure(reason) }
            guard ContinuousClock.now < deadline else {
                let t = PlayerTransport(playback: playback)
                throw Failure("Timeout waiting for \(why), phase \(playback.phase), picture \(playback.engine.hevc?.pictureTime ?? -1), time \(t.currentTime)/\(t.duration)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func run(_ playback: Playback, folder: URL) async throws {
        func check(_ condition: Bool, _ why: String) throws {
            guard condition else { throw Failure(why) }
        }
        // An inactive subtitle track must not consult the playback clock.
        // External subtitles still follow jumps, delay and track changes.
        let captions = playback.subtitles
        var clockReads = 0
        var seconds = 0.5
        captions.externalTime = { clockReads += 1; return seconds }
        for _ in 0..<30 { captions.refresh() }
        try check(clockReads == 0, "Read player clock without cues")
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt")
        try "1\n00:00:00,100 --> 00:00:01,000\nProbe\n\n".write(to: fixture, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fixture) }
        captions.select(.external(fixture))
        try await wait(playback, "External cue") { captions.text == "Probe" }
        seconds = 1.5
        captions.refresh()
        try check(captions.text.isEmpty, "Cue persisted after jump")
        captions.setDelay(1)
        try check(captions.text == "Probe", "Subtitle delay")
        let previousReads = clockReads
        captions.select(.off)
        captions.refresh()
        try check(clockReads == previousReads && captions.text.isEmpty, "Inactive cue read clock")
        captions.clearItem()
        captions.reset()
        try check(captions.delay == 0 && captions.selection == .automatic, "Reset captions")
        print("PASS inactive subtitle clock, cue, delay, jump and reset")

        func open(_ name: String) async throws -> PlayerTransport {
            let url = folder.appendingPathComponent(name).standardizedFileURL
            playback.open([url], expandSingle: false)
            try await wait(playback, "ready") {
                playback.phase == .ready && playback.activeFile == url && PlayerTransport(playback: playback).canSeek
            }
            let panel = PlayerTransport(playback: playback)
            try check(!panel.isPlaying && playback.isPaused, "Start Paused")
            return panel
        }
        func stale(_ old: PlayerTransport, _ current: PlayerTransport) async throws {
            try check(old.identity != current.identity && !old.isReady && !old.canSeek, "Stale panel remained active")
            let volume = playback.player.volume
            let rate = playback.player.defaultRate
            old.setRate(2)
            old.step(1)
            old.previewSeek(to: 6)
            old.seek(to: 7)
            old.setVolume(0.75)
            old.toggleMute()
            old.togglePlaying()
            try await Task.sleep(for: .milliseconds(120))
            try check(!current.isPlaying && current.currentTime < 0.1 && playback.player.isMuted &&
                      playback.player.volume == volume && playback.player.defaultRate == rate, "Previous panel changed the next file")
        }

        let native = try await open("native.mp4")
        try check(playback.player.currentItem != nil && playback.engine.hevc == nil, "Expected AVPlayer")
        try await exercise(playback, native, native: true)
        let interrupted = TrackpadScrubber(footer: FullScreenFooter())
        try check(interrupted.update(playback, dx: 40, dy: 0, phase: .began), "Gesture before switch")
        let direct = try await open("direct.mkv")
        interrupted.finish()
        try check(!interrupted.update(playback, dx: 100, dy: 0, phase: .changed), "Old gesture moved the new file")
        try check(playback.engine.hevc != nil && playback.player.currentItem == nil, "Expected VideoToolbox")
        try await stale(native, direct)
        try check(direct.muted && abs(direct.volume - 0.35) < 0.001, "Shared audio settings")
        try await exercise(playback, direct, native: false)
        let silent = try await open("silent.mkv")
        try await stale(direct, silent)
        try check(!silent.hasAudio && !silent.supportsVolume, "Silent MKV offered volume")
        let audio = try await open("sound.m4a")
        try await stale(silent, audio)
        try check(audio.isAudioOnly && audio.canSkip && !audio.canStep(1) && audio.hasAudio, "Audio controls")
        audio.skip(3)
        try await wait(playback, "paused audio skip") { abs(audio.currentTime - 3) < 0.1 && !audio.isPlaying }
        let reopened = try await open("native.mp4")
        try await stale(audio, reopened)
        try await stale(native, reopened)
        print("PASS paused audio skip, silent MKV, mute and volume persistence, stale panel after switching and reopening")

        let cameraFolder = folder.appendingPathComponent("camera", isDirectory: true)
        guard FileManager.default.fileExists(atPath: cameraFolder.path) else { return }
        playback.open([cameraFolder])
        try await wait(playback, "360 recording") { playback.cameraActive && playback.phase == .ready }
        guard let camera = playback.camera else { throw Failure("No camera player") }
        let panel = PlayerTransport(playback: playback)
        try check(panel.muted && !panel.isPlaying && !panel.supportsRate && panel.canSeek, "360 controls")
        try check(panel.duration >= 4, "Use a 360° recording of at least four seconds")
        try check(!panel.supportsSystemControls, "360 offered AVPlayer-only tools")
        if let sound = camera.audio {
            try check(panel.supportsVolume && abs(sound.volume - 0.35) < 0.001, "360 volume persistence")
            panel.setVolume(0.25)
            try check(!sound.muted && abs(sound.volume - 0.25) < 0.001, "360 volume adjustment")
            panel.toggleMute()
            try check(sound.muted && playback.player.isMuted, "360 mute persistence")
        }
        panel.previewSeek(to: 1)
        panel.previewSeek(to: 3)
        panel.seek(to: 2)
        try await wait(playback, "360 final master picture") {
            camera.image?.isProxy == false && camera.frame == Int((frameRate * 2).rounded())
        }
        let before = camera.frame
        panel.step(1)
        try await wait(playback, "360 frame step") { camera.frame == before + 1 && !camera.playing }
        panel.togglePlaying()
        try await wait(playback, "360 playback") { camera.playing && camera.frame > before + 2 }
        panel.previewSeek(to: 0.5)
        panel.seek(to: 1)
        try await wait(playback, "360 scrub and resume") {
            camera.playing && camera.image?.isProxy == false && camera.frame < before
        }
        panel.togglePlaying()
        try await wait(playback, "360 pause") { !camera.playing }
        let after = try await open("native.mp4")
        try await stale(panel, after)
        print("PASS 360° paused and playing scrubs, master handoff, stepping and file change")
    }

    static func exercise(_ playback: Playback, _ panel: PlayerTransport, native: Bool) async throws {
        func picture() -> Double {
            if let direct = playback.engine.hevc { return direct.pictureTime ?? -1 }
            return playback.player.currentTime().seconds
        }
        try await wait(playback, "soundtrack and duration") {
            panel.hasAudio && panel.supportsVolume && abs(panel.duration - 10) < 0.1
        }
        guard panel.supportsRate == native, panel.supportsSystemControls == native else {
            throw Failure("Incorrect speed or system control capability")
        }
        guard !panel.isAudioOnly && !panel.canSkip else { throw Failure("Paused video offered timed skip") }
        panel.setVolume(0.35)
        guard !panel.muted && !playback.player.isMuted && abs(panel.volume - 0.35) < 0.001 else {
            throw Failure("Volume did not restore audio")
        }
        panel.toggleMute()
        guard panel.muted && playback.player.isMuted else { throw Failure("Mute state mismatch") }
        panel.previewSeek(to: 3)
        try await wait(playback, "first scrub picture before release") { abs(picture() - 3) < 0.1 }
        for i in 0...100 { panel.previewSeek(to: Double(i % 9)) }
        panel.previewSeek(to: 6)
        try await wait(playback, "latest picture before release") { abs(picture() - 6) < 0.1 }
        let wheel = TrackpadScrubber(footer: FullScreenFooter())
        func scroll(_ dx: CGFloat, _ phase: NSEvent.Phase, y: CGFloat = 0, allowed: Bool = true) -> Bool {
            wheel.update(playback, dx: dx, dy: y, phase: phase, allowed: allowed)
        }
        panel.seek(to: 2)
        try await wait(playback, "paused seek after preview") { !panel.isPlaying && abs(picture() - 2) < 0.05 }
        guard !scroll(2, .began, y: 30), !scroll(80, .changed), !scroll(0, .ended),
              !scroll(80, .began, allowed: false), !scroll(80, .changed), !scroll(0, .ended),
              scroll(80, .began) else { throw Failure("Gesture ownership") }
        try await wait(playback, "forward gesture before release") { abs(picture() - 6) < 0.15 }
        guard scroll(-40, .changed) else { throw Failure("Gesture changed owner") }
        try await wait(playback, "reverse gesture before release") { abs(picture() - 4) < 0.15 }
        guard scroll(0, .ended), wheel.update(playback, dx: 120, dy: 0, phase: [], momentum: true)
            else { throw Failure("Gesture release or momentum") }
        try await Task.sleep(for: .milliseconds(130))
        guard !panel.isPlaying && abs(picture() - 4) < 0.15 else { throw Failure("Drift after release") }
        // Pass a precise, phase-less scroll through AppKit as well as testing
        // phased touch input above. No event is posted to the user's desktop.
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: 0, wheel2: -40, wheel3: 0),
              let event = NSEvent(cgEvent: cg), event.scrollingDeltaX != 0,
              wheel.scroll(event, playback: playback, allowed: true) else { throw Failure("Precise scroll") }
        let sign = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
        let destination = 4 + sign * event.scrollingDeltaX / 20
        try await Task.sleep(for: .milliseconds(300))
        try await wait(playback, "precise scroll with no phase") { abs(picture() - destination) < 0.15 && !panel.isPlaying }
        // A sweep past either boundary must reverse on the very next
        // delta. Verify a decoded frame before lift-off, not only the clock.
        do {
            let item = playback.player.currentItem
            let output = FrameExport.output()
            item?.add(output)
            defer { item?.remove(output) }
            func decoded(_ goal: Double) -> Bool {
                guard !panel.isPlaying else { return false }
                if !native { return abs(picture() - goal) < 0.1 }
                guard let time = item?.currentTime(), abs(time.seconds - goal) < 0.15,
                      output.hasNewPixelBuffer(forItemTime: time) else { return false }
                let frame = output.pixelBufferAndDisplayTime(forItemTime: time)
                return frame.pixelBuffer != nil && abs(frame.itemTimeForDisplay.seconds - goal) < 0.1
            }
            guard scroll(-1000, .began), scroll(40, .changed) else { throw Failure("Lower edge") }
            try await wait(playback, "reversal after lower edge") { decoded(2) }
            guard scroll(1000, .changed), scroll(-20, .changed) else { throw Failure("Upper edge") }
            let goal = panel.duration - 1
            try await wait(playback, "reversal after upper edge") { decoded(goal) }
            guard scroll(0, .ended) else { throw Failure("Boundary release") }
            try await Task.sleep(for: .milliseconds(130))
            guard !panel.isPlaying && abs(panel.currentTime - goal) < 0.05 && abs(picture() - goal) < 0.05
                else { throw Failure("Drift after reversal") }
            print("PASS", native ? "MP4" : "HEVC MKV", "decoded frames after both edge reversals and paused release")
        }
        panel.seek(to: 8)
        panel.seek(to: 0.25)
        panel.seek(to: 2)
        try await wait(playback, "last paused seek") {
            !panel.isPlaying && abs(panel.currentTime - 2) < 0.05 && abs(picture() - 2) < 0.05 && panel.canStep(1)
        }
        let before = picture()
        panel.step(1)
        try await wait(playback, "next picture") { abs(picture() - before - 0.04) < 0.005 && panel.canStep(-1) }
        panel.step(-1)
        try await wait(playback, "previous picture") { abs(picture() - before) < 0.005 && !panel.isPlaying }
        panel.togglePlaying()
        try await wait(playback, "play") { panel.isPlaying && picture() > 2.15 && panel.canSkip }
        guard !panel.canStep(1) && !panel.canStep(-1) else { throw Failure("Playing video offered frame step") }
        if native {
            panel.setRate(1.5)
            try await wait(playback, "speed") { playback.player.rate == 1.5 && panel.rate == 1.5 }
        }
        panel.previewSeek(to: 7)
        try await wait(playback, "live preview while playing") { abs(picture() - 7) < 0.1 }
        panel.previewSeek(to: 4)
        panel.seek(to: 2)
        try await wait(playback, "resume at chosen rate") {
            panel.isPlaying && picture() > 2.1 && picture() < 3 && (!native || playback.player.rate == 1.5)
        }
        if native { panel.setRate(1) }
        let origin = panel.currentTime
        guard scroll(60, .began) else { throw Failure("Running scrub") }
        try await wait(playback, "gesture while playing") { abs(picture() - (origin + 3)) < 0.1 }
        guard scroll(-60, .changed), scroll(0, .cancelled) else { throw Failure("Gesture interrupted") }
        try await wait(playback, "resume after interruption") { panel.isPlaying && picture() > origin + 0.12 && picture() < origin + 0.8 }
        print("PASS", native ? "MP4" : "HEVC MKV", "live scrub, gesture direction, cancellation, momentum and resume")
        panel.skip(2)
        try await wait(playback, "skip forward") { panel.isPlaying && picture() > 4 }
        panel.skip(-2)
        try await wait(playback, "skip back") { panel.isPlaying && picture() < 3 }
        panel.seek(to: 6)
        try await wait(playback, "seek while playing") { panel.isPlaying && picture() > 6.05 }
        panel.togglePlaying()
        try await wait(playback, "pause") { playback.isPaused && !panel.isPlaying }
        panel.seek(to: panel.duration)
        try await wait(playback, "end") { panel.currentTime >= panel.duration - 0.01 && !panel.isPlaying }
        panel.togglePlaying()
        try await wait(playback, "restart from end") { panel.isPlaying && picture() < 1 && picture() > 0.04 }
        panel.togglePlaying()
        try await wait(playback, "pause after restart") { !panel.isPlaying }
        playback.quickReview.start(playback, plan: .init(count: 2, seconds: 2, minimum: 0, sound: false))
        try await wait(playback, "samples") { playback.quickReview.isRunning && panel.isPlaying }
        panel.seek(to: 5)
        try await wait(playback, "manual seek ends samples") { !playback.quickReview.isRunning && abs(picture() - 5) < 0.15 }
        guard panel.muted else { throw Failure("Quick Review changed mute") }
        print("PASS", native ? "MP4" : "HEVC MKV", "play, pause, skip, scrub, steps, audio, speed availability and Quick Review")
    }
}
