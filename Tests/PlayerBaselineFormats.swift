// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI

/// Separate display-PTS instrument for compatibility routes. The main 10k run
/// remains independent, with its own profile, timings and test material.
@main @MainActor enum PlayerBaselineFormats {
    struct Failure: Error { let message: String }
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let n = Int(args[2]), (1...100).contains(n),
              ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil
        else { throw Failure(message: "Expected isolated folder and iteration count") }
        let folder = URL(fileURLWithPath: args[1], isDirectory: true).standardizedFileURL
        let format = args[3]
        let needsVT = format == "hevc"
        let needsASF = format == "asf" || format == "wmv"
        NSApplication.shared.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: false,
            "resumeFolder": false, "allowLosslessRemux": true], forName: UserDefaults.argumentDomain)
        let p = Playback()
        // Both settings are local to this test player. playHEVC copies them
        // to the AAC renderer before starting its clock.
        p.player.volume = 0
        p.player.isMuted = true
        let view = ZoomablePlayerView()
        view.player = p.player
        view.controlsStyle = .none
        let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 1160,height: 780),
                              styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = PlayerView(playback: p, playerView: view, fullScreenFooter: FullScreenFooter(mouseButtonDown: { false }),
            chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()

        var maxPollMS = 0.0
        var pollCount = 0
        func wait(_ key: String, _ ready: () -> Bool) async throws {
            let deadline = now + 15
            maxPollMS = 0
            pollCount = 0
            while !ready() {
                if case .failed(let reason) = p.phase { throw Failure(message: key + " " + reason) }
                if now > deadline {
                    print("TIMEOUT", key, p.phase, "time", p.engine.hevc?.currentTime ?? p.player.currentTime().seconds,
                          "picturePTS", p.engine.hevc?.pictureTime ?? -1,
                          "rate", p.player.rate, "preparing", p.engine.preparing)
                    throw Failure(message: key)
                }
                let beforeSleep = now
                try await Task.sleep(for: .milliseconds(1))
                pollCount += 1
                maxPollMS = max(maxPollMS, (now - beforeSleep) * 1000)
            }
        }
        func picture(_ output: AVPlayerItemVideoOutput, _ item: AVPlayerItem) -> Double? {
            guard p.phase == .ready, p.player.currentItem === item else { return nil }
            let t = item.currentTime()
            guard t.isNumeric, output.hasNewPixelBuffer(forItemTime:t) else { return nil }
            let frame = output.pixelBufferAndDisplayTime(forItemTime:t)
            let pts = frame.itemTimeForDisplay.seconds
            guard frame.pixelBuffer != nil, abs(pts - t.seconds) < 0.045 else { return nil }
            return pts
        }
        func validSource(_ url: URL) -> Bool {
            guard p.activeFile == url, p.phase == .ready, p.workspace == .player,
                  p.clipEditor == nil, !p.engine.reviewingWithoutAudio,
                  p.player.isMuted, p.player.volume == 0 else { return false }
            if needsVT {
                guard p.engine.itemSource == .hevc, p.player.currentItem == nil,
                      let direct = p.engine.hevc else { return false }
                return direct.hasAudio && direct.muted && direct.volume == 0
            }
            return p.engine.hevc == nil && p.player.currentItem != nil &&
                (!needsASF || p.engine.itemSource == .repackaged)
        }
        func picturePTS(_ direct: HEVCPlayback) -> Double? {
            // currentTime can optimistically return the requested target for
            // seeks. Only a decoded image and its real presentation time count.
            guard p.engine.hevc === direct, direct.image != nil, let pts = direct.pictureTime,
                  abs(pts - direct.currentTime) < 0.045 else { return nil }
            return pts
        }
        func audioEnabled() -> Bool {
            if let direct = p.engine.hevc { return direct.hasAudio && direct.audioTime != nil }
            return p.player.currentItem?.tracks.contains {
                $0.isEnabled && $0.assetTrack?.mediaType == .audio
            } == true
        }
        func audioRunning() -> Bool {
            guard audioEnabled() else { return false }
            guard let direct = p.engine.hevc else { return true }
            guard direct.isPlaying, let clock = direct.audioTime, let pts = direct.pictureTime,
                  let from = direct.audioEnqueuedFrom, let through = direct.audioEnqueuedThrough else { return false }
            return through > from && from <= clock + 0.025 && through >= clock - 0.025 && abs(pts - clock) < 0.1
        }
        func switched(_ url: URL, _ before: AVPlayerItem?, _ prior: HEVCPlayback?) async throws -> Double {
            if needsVT {
                var shown = Double.nan
                try await wait(url.lastPathComponent) {
                    guard validSource(url), let direct = p.engine.hevc, direct !== prior,
                          let pts = picturePTS(direct) else { return false }
                    shown = pts
                    return true
                }
                return shown
            }
            var attached: AVPlayerItem?
            let output = FrameExport.output()
            defer { attached?.remove(output) }
            var shown = Double.nan
            try await wait(url.lastPathComponent) {
                guard validSource(url), let item = p.player.currentItem,
                      item !== before else { return false }
                if attached !== item {
                    attached?.remove(output)
                    item.add(output)
                    attached = item
                }
                guard let pts = picture(output, item) else { return false }
                shown = pts
                return true
            }
            return shown
        }

        p.open([folder])
        try await wait("list") { p.visibleFiles.count == n + 1 }
        guard let first = p.activeFile else { throw Failure(message: "No first file") }
        _ = try await switched(first, nil, nil)
        var active = first
        try await wait("first audio") { validSource(first) && audioRunning() }
        for file in p.visibleFiles where file != first {
            let old = p.player.currentItem
            let prior = p.engine.hevc
            let start = now
            p.select(file)
            let pts = try await switched(file, old, prior)
            let latency = (now - start)*1000
            print("POLL switch", pollCount, maxPollMS)
            try await wait("switch audio") { validSource(file) && audioRunning() }
            active = file
            print("MEASURE", "switch", latency, file.lastPathComponent, pts)
        }

        // Opening sections can be replaced during preparation. Measure the
        // complete item for transport and require enabled audio throughout.
        try await wait("complete movie") {
            guard validSource(active), !p.engine.preparing, audioRunning() else { return false }
            if let direct = p.engine.hevc { return direct.duration > 60 }
            return p.player.timeControlStatus == .playing && (p.player.currentItem?.duration.seconds ?? 0) > 60
        }
        let item = p.player.currentItem
        let direct = p.engine.hevc
        guard let route = p.engine.itemSource, let duration = direct?.duration ?? item?.duration.seconds else {
            throw Failure(message:"No complete playback route")
        }
        print("ROUTE", format, route.label, duration)
        let output = FrameExport.output()
        item?.add(output)
        defer { item?.remove(output) }
        func unchanged() -> Bool {
            validSource(active) && p.engine.itemSource == route &&
                p.player.currentItem === item && p.engine.hevc === direct
        }
        func displayed() -> Double? {
            if let direct { return picturePTS(direct) }
            guard let item else { return nil }
            return picture(output, item)
        }
        func playing() -> Bool {
            if let direct { return direct.isPlaying }
            return p.player.timeControlStatus == .playing
        }
        func measure(_ key: String, _ target: Double, tolerance: Double, action: () -> Void) async throws {
            var shown = Double.nan
            let start = now
            action()
            try await wait(key) {
                guard let pts = displayed(), abs(pts - target) < tolerance else { return false }
                shown = pts
                return true
            }
            let latency = (now - start)*1000
            // Report scheduler delays separately. Keep every observed latency.
            print("POLL", key, pollCount, maxPollMS)
            guard unchanged(), audioEnabled() else {
                throw Failure(message: "Playback state or audio changed")
            }
            // Preview seeks deliberately flush and pause the AAC renderer.
            // Check packet submission after a committed seek, outside timing.
            if needsVT && !key.hasPrefix("scrub.") {
                try await wait("seek audio") { unchanged() && audioRunning() }
            }
            print("MEASURE", key, latency, target, shown)
        }
        try await measure("anchor",15,tolerance:0.15) { p.engine.seek(to: 15) }
        for i in 0..<n {
            for step in [4.0, -4.0] {
                try await Task.sleep(for: .milliseconds(40))
                try await wait("playing") { unchanged() && playing() }
                guard let time = direct?.currentTime ?? item?.currentTime().seconds else {
                    throw Failure(message: "No playback clock")
                }
                let target = time + step
                guard (5...60).contains(target) else { throw Failure(message: "Skip target out of bounds") }
                try await measure(step > 0 ? "skip.forward" : "skip.back",target,tolerance:0.05) { p.skip(step) }
            }
            if i % 10 == 9 { fflush(nil) }
        }
        for i in 0..<n {
            for target in [35.0 + Double(i%10)*0.32, 12.0 + Double(i%10)*0.28] {
                try await measure(target > 30 ? "scrub.forward" : "scrub.back",target,tolerance:0.11) {
                    p.engine.previewSeek(to:target)
                }
            }
        }
        p.engine.seek(to: 12)
        try await wait("resumed") {
            guard unchanged(), playing(), audioRunning(), let pts = displayed() else { return false }
            return (12.06...12.5).contains(pts)
        }
        await p.shutdown()
        print("PASS")
    }
}
