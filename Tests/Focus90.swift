// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Focus90 {
    static let delegate = VideoNestApp()
    static var app: Playback { delegate.playback }
    static var host: NSWindow { delegate.window }

    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func pause(_ ms: Int = 150) async throws {
        try await Task.sleep(for: .milliseconds(ms))
    }
    static func wait(_ reason: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            try check(ContinuousClock.now < deadline, reason)
            try await pause(25)
        }
    }

    static func main() {
        let ns = NSApplication.shared
        let prior = NSWorkspace.shared.frontmostApplication
        ns.setActivationPolicy(.regular)
        ns.delegate = delegate
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true,
            "resumeFolder": false, SequenceDependencies.legacyKey: false], forName: UserDefaults.argumentDomain)
        Task {
            var code: Int32 = 0
            do { try await run() }
            catch {
                print("FAIL", error, app.phase, "focus", delegate.window?.isKeyWindow == true)
                code = 1
            }

            await app.shutdown()
            delegate.window?.orderOut(nil)
            if let prior, !prior.isTerminated { _ = prior.activate() }
            fflush(nil)
            exit(code)
        }
        ns.run()
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(filePath: env["VN_DISPLAY_RUN"] ?? "/", directoryHint: .isDirectory)
        try check(root.lastPathComponent.hasPrefix("vn-screen.") &&
                  env["VIDEONEST_REGRESSION_DIR"] == root.appending(path: "session").path &&
                  env["CFFIXED_USER_HOME"] == root.appending(path: "home").path, "isolated run required")
        let one = root.appending(path: "clips/A.mp4")

        try await wait("main window") { delegate.window != nil }
        NSApp.activate()
        host.makeKeyAndOrderFront(nil)
        app.player.isMuted = true
        try await wait("active") { host.isKeyWindow }
        app.open([one],expandSingle:false)
        try await wait("first frame") { app.phase == .ready && app.activeFile == one && app.canStepFrame(1) }
        try await pause(250)
        print("tracks",app.audioTracks.options.map(\.title), "AV",app.player.currentItem?.tracks.count ?? -1)
        try await wait("two audio tracks") { app.audioTracks.options.count == 2 }
        for option in app.audioTracks.options.reversed() {
            app.audioTracks.select(option.id)
            try await wait("track") { app.audioTracks.selection == option.id }
            print("track",option.title)
        }
        let transport = PlayerTransport(playback:app)
        let before = transport.currentTime
        let now = ProcessInfo.processInfo.systemUptime
        app.stepFrame(1)
        try await wait("step forward") { transport.currentTime > before && app.canStepFrame(-1) }
        print("step seconds",transport.currentTime-before,"elapsed",ProcessInfo.processInfo.systemUptime-now)
        app.stepFrame(-1)
        try await wait("step back") { abs(transport.currentTime-before)<0.003 }
        for full in [true,false] {
            host.toggleFullScreen(nil)
            try await wait("fullscreen") { host.styleMask.contains(.fullScreen) == full }
            try await pause(900)
            try check(host.isKeyWindow && host.firstResponder != nil,"key focus")
            print("PASS focus",full)
        }
        print("PASS P09")
    }
}
