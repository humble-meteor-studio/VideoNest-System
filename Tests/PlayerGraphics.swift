// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import MetalKit
import SwiftUI

/// Observe the real HEVC view's callbacks. No additional renders or blocking GPU waits.
enum GraphicsTrace {
    @MainActor static var sequence = 0

    @MainActor static func track(_ pts: Double, _ buffer: MTLCommandBuffer,
                                 _ drawable: CAMetalDrawable, _ size: CGSize) {
        sequence += 1
        let id = sequence
        print("DRAW", id, Int64((pts * 1e9).rounded()), Int(size.width), Int(size.height))
        buffer.addCompletedHandler { @Sendable command in
            print("GPU", id, command.status == .completed, command.gpuStartTime, command.gpuEndTime)
        }
        drawable.addPresentedHandler { @Sendable surface in
            print("SHOWN", id, surface.presentedTime)
        }
    }
}

@main @MainActor enum PlayerGraphics {
    struct Failure: Error { let message: String }
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        // Keep ownership of the run loop. A stopped iteration of the asynchronous
        // main executor can otherwise exit with status 0 before measurement.
        // Deliver AppKit visibility events without activating the test app.
        while true {
            autoreleasepool {
                if let event = app.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.05),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
                app.updateWindows()
            }
        }
    }

    static func wait(_ key: String, _ ready: () -> Bool) async throws {
        let until = now + 30
        while !ready() {
            if now > until { throw Failure(message: "Timeout " + key) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, let duration = Int(args[2]), (1...3600).contains(duration),
              let iterations = Int(args[3]), (0...100).contains(iterations),
              ["left", "right"].contains(args[4]),
              ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil
        else { throw Failure(message: "Expected sandbox, duration, switches and side") }
        let dir = URL(fileURLWithPath: args[1], isDirectory: true).standardizedFileURL
        let movie = dir.appendingPathComponent("clips/short.mp4")
        let long = dir.appendingPathComponent("long.mkv")
        // The entire 25 fps source, including joins, must have consecutive PTS.
        let index = try HEVCIndex.read(long, videoOnly: false)
        guard index.video.count == (duration + 6) * 25, !index.audio.isEmpty,
              let first = index.presentationOrder.first else { throw Failure(message: "Fixture size") }
        let origin = index.video[first].pts
        for (i, packet) in index.presentationOrder.enumerated() {
            guard index.video[packet].pts == origin + Int64(i) * 40_000_000 else {
                throw Failure(message: "Fixture PTS at \(i)")
            }
        }
        print("FIXTURE", index.video.count, origin, duration)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true,
            "resumeFolder": false, "sidebarRecursive": false], forName: UserDefaults.argumentDomain)
        let p = Playback()
        p.player.isMuted = true
        p.player.volume = 0
        let player = ZoomablePlayerView()
        player.player = p.player
        player.controlsStyle = .none
        guard let screen = NSScreen.main, screen.visibleFrame.width >= 930 else {
            throw Failure(message: "Screen missing or too narrow")
        }
        let region = screen.visibleFrame
        let left = args[4] == "left"
        let frame = NSRect(x: left ? region.minX + 8 : region.maxX - 464, y: region.minY + 8,
                           width: 456, height: 304)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        // Two small nonactivating probes need actual display callbacks
        // throughout the hour. Keep the visibility check below strict.
        window.level = .floating
        window.hasShadow = false
        let host = PlayerView(playback: p, playerView: player, fullScreenFooter: FullScreenFooter(mouseButtonDown: { false }),
            chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        print("SCREEN", screen.localizedName, screen.maximumFramesPerSecond, window.frame, window.backingScaleFactor)
        if iterations > 0 {
            p.open([movie])
            try await wait("initial") { p.phase == .ready && p.canEditVideo && p.activeFile == movie }
            let editors = NSHashTable<ClipEditor>.weakObjects()
            func visitEditor() async throws {
                p.beginEditing()
                guard p.workspace == .editor, p.isPaused, let editor = p.clipEditor else { throw Failure(message: "Edit") }
                editors.add(editor)
                editor.player.isMuted = true
                try await wait("editor preview") {
                    editor.error != nil || (editor.busy == nil && editor.timeline != nil && editor.player.currentItem?.status == .readyToPlay)
                }
                if let error = editor.error { throw Failure(message: error) }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
                p.endEditing(nil)
            }
            for _ in 0..<iterations {
                p.enterWorkspace(.visual)
                try await wait("Review") { p.workspace == .visual && p.reviewing && !p.preparingReviews }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
                let state = p.visualState
                state.restore(p.visibleFiles, session: p.queueID, active: p.activeFile)
                state.choose(movie, in: p.visibleFiles)
                guard state.selected == movie else { throw Failure(message: "Review lost selection") }
                p.inspectVisual(movie, seconds: nil)
                try await wait("edit available") { p.canEditVideo && p.workspace == .player }
                try await visitEditor()
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(30))
                guard p.workspace == .player, p.activeFile == movie, p.phase == .ready, p.clipEditor == nil else {
                    throw Failure(message: "Lost Player after Edit")
                }
            }
            try await Task.sleep(for: .seconds(1))
            print("SWITCHES", iterations, "remainingEditors", editors.allObjects.count)
        }
        p.open([long], expandSingle: false)
        try await wait("HEVC") { p.activeFile == long && p.phase == .ready && p.engine.hevc != nil && !p.engine.preparing }
        guard let direct = p.engine.hevc, p.engine.itemSource == .hevc, p.player.currentItem == nil,
              direct.muted, direct.volume == 0, direct.hasAudio, direct.currentTime < 1 else {
            throw Failure(message: "Expected muted direct HEVC with AAC")
        }
        if p.isPaused { p.togglePlaying() }
        try await wait("preroll") { direct.isPlaying && direct.currentTime >= 1 && direct.audioEnqueuedThrough != nil }
        let end = Double(duration + 3)
        let start = now
        var next = 1.0
        while direct.currentTime < end {
            guard direct.isPlaying, direct.muted, direct.volume == 0, p.engine.hevc === direct,
                  p.phase == .ready, p.workspace == .player, p.clipEditor == nil,
                  window.occlusionState.contains(.visible), !window.isKeyWindow, !NSApp.isActive,
                  now - start < end + 5 else {
                print("STOP", direct.isPlaying, direct.muted, direct.volume, p.engine.hevc === direct,
                      p.phase, p.workspace, p.clipEditor == nil, window.isVisible,
                      window.occlusionState.rawValue, window.isKeyWindow, NSApp.isActive, now - start)
                throw Failure(message: "Interrupted or occluded at \(direct.currentTime)")
            }
            if direct.currentTime >= next {
                print("CLOCK", now, direct.currentTime, direct.audioEnqueuedThrough ?? -1, window.isKeyWindow, NSApp.isActive)
                next += 30
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        // Measurement ends at 2 + duration. Leave at least one extra second
        // for asynchronous presentation callbacks before stopping playback.
        print("DONE", now, direct.currentTime, direct.audioEnqueuedThrough ?? -1)
        await p.shutdown()
    }
}
