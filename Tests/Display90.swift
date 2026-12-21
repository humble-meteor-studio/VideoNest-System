// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Display90 {
    static let delegate = VideoNestApp()
    static var app: Playback { delegate.playback }
    static var host: NSWindow { delegate.window }
    static var manager: VideoDisplays { VideoDisplays.shared }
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
                print("FAIL", error, app.phase, "ready", app.displayReady,
                      "needsReceipt", app.needsDisplayReceipt, "external", app.externalReview,
                      "assignments", manager.assignments, "focus", delegate.window?.isKeyWindow == true)
                print("Focus status", NSApp.isActive, NSApp.keyWindow === host, NSApp.keyWindow == nil)
                let layer = delegate.playerView.currentVideoLayer
                print("Local active", delegate.window?.isVisible == true, delegate.window?.occlusionState.contains(.visible) == true,
                      "surface", layer != nil, layer?.isReadyForDisplay == true,
                      "buffer", layer?.displayedReadOnlyPixelBuffer() != nil, "rate", app.player.rate)
                print("Review", app.reviewing, app.canRate, app.canArchive, app.canTrash,
                      app.activeFile?.lastPathComponent ?? "-", app.reviewHint ?? "-")
                code = 1
            }
            manager.stop()
            await app.shutdown()
            delegate.window?.orderOut(nil)
            if let prior, !prior.isTerminated { _ = prior.activate() }
            fflush(nil)
            exit(code)
        }
        ns.run()
    }

    static func screenshot(_ name: String, _ window: NSWindow) throws {
        // Only this process' own preselected fixture windows. Never capture a desktop.
        guard window.isVisible, window.windowNumber > 0 else { throw Failure(message: "missing fixture window") }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-o", "-l", String(window.windowNumber), name + ".png"]
        try tool.run()
        tool.waitUntilExit()
        print("capture", name, tool.terminationStatus)
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(filePath: env["VN_DISPLAY_RUN"] ?? "/", directoryHint: .isDirectory)
        try check(root.lastPathComponent.hasPrefix("vn-screen.") &&
                  env["VIDEONEST_REGRESSION_DIR"] == root.appending(path: "session").path &&
                  env["CFFIXED_USER_HOME"] == root.appending(path: "home").path, "isolated run required")
        let one = root.appending(path: "clips/A.mp4"), two = root.appending(path: "clips/B.mp4")
        let mkv = root.appending(path: "clips/C.mkv")
        try await wait("main window") { delegate.window != nil }
        NSApp.activate()
        host.makeKeyAndOrderFront(nil)
        app.player.isMuted = true
        try await wait("active") { host.isKeyWindow }
        guard let secondary = manager.screens.first(where: { $0.vnID != manager.controlID }) else {
            throw Failure(message: "no second physical screen")
        }
        let id = secondary.vnID
        print("Displays", manager.screens.map { ($0.localizedName, $0.frame.size, $0.backingScaleFactor) })
        func output(_ role: DisplayRole) throws -> NSWindow {
            guard let win = NSApp.windows.first(where: { $0.title == "VideoNest · " + role.rawValue && $0.isVisible }),
                  win.screen?.vnID == id, manager.assignments[id] == role else { throw Failure(message: role.rawValue) }
            return win
        }
        let avi = root.appending(path: "clips/D.avi")
        if FileManager.default.fileExists(atPath: avi.path) {
            guard let camera = try FileManager.default.contentsOfDirectory(at: root.appending(path:"clips"), includingPropertiesForKeys: nil)
                .first(where: { $0.lastPathComponent.contains("_00_") && $0.pathExtension == "insv" }) else { throw Failure(message:"no camera pair") }
            for url in [camera, mkv, avi] {
                print("route",url.lastPathComponent)
                app.open([url], expandSingle: false)
                try await wait("local route picture") { app.phase == .ready && (url == camera ? app.camera?.image != nil : app.activeFile == url) }
                if !app.externalReview { manager.apply([id:.video]) }
                print("route status",app.phase,app.itemSource?.label ?? "360",app.externalReview)
                do {
                    try await wait("external route picture") { app.externalReview && !app.needsDisplayReceipt }
                } catch {
                    print("image", app.engine.hevc?.image != nil, app.workspace, app.isHome, app.hasVideo)
                    try? screenshot("Probe-" + url.pathExtension, output(.video))
                    throw error
                }
                print("route canArchive",app.canArchive,app.activeFile?.lastPathComponent ?? "?")
                if url == mkv { try check(app.engine.hevc != nil,"HEVC direct") }
                if let camera = app.camera { camera.direction.yaw += 25 }
                app.engine.hevc?.muted = true
                app.camera?.muted = true
                app.player.isMuted = true
                if PlayerTransport(playback:app).duration >= 1.75 {
                    if app.isPaused { app.togglePlaying() }
                    try await wait("play") { !app.isPaused }
                    app.skip(1)
                    try await wait("skipped") { PlayerTransport(playback:app).currentTime >= 0.9 }
                    try await pause(250)
                    if !app.isPaused { app.togglePlaying() }
                }
                try await pause(150)
                if app.canStepFrame(1) { app.stepFrame(1) }
                try await pause(300)
                try screenshot("P04-" + url.pathExtension, output(.video))
                try check(host.isKeyWindow, "focus")
                print("PASS",app.itemSource?.label ?? "360", "time", PlayerTransport(playback:app).currentTime)
                if url == camera {
                    manager.stop()
                    try check(!app.canArchive, "360 needs new local confirmation")
                    try await wait("new local 360") { app.canArchive && !app.externalReview }
                    manager.apply([id:.video])
                    try await wait("360 restored") { app.canArchive && app.externalReview }
                    print("PASS 360 reverified after switching to local and back")
                }
            }
            let failed = root.appending(path: "clips/missing-frames.mp4")
            try Data().write(to: failed, options: .withoutOverwriting)
            app.open([failed], expandSingle: false)
            try await wait("failed clip") { app.activeFile == failed && app.failureChoiceRequired }
            try check(!app.canArchive, "failed clip must wait for named choice")
            let generation = app.reviewGeneration
            app.allowFileAction(mkv, generation: generation)
            try check(!app.canArchive, "wrong named choice")
            app.allowFileAction(failed, generation: generation)
            try await wait("named choice") { app.canArchive }
            app.open([one], expandSingle: false)
            try await wait("reset choice") { app.activeFile == one && app.canArchive }
            print("PASS failed clip requires correct named choice")
            func space() throws {
                try check(host.isKeyWindow, "no focus theft")
                for type: NSEvent.EventType in [.keyDown,.keyUp] {
                    guard let event = NSEvent.keyEvent(with:type, location:.zero, modifierFlags:[],
                        timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:host.windowNumber,
                        context:nil, characters:" ", charactersIgnoringModifiers:" ", isARepeat:false, keyCode:49)
                        else { throw Failure(message:"event unavailable") }
                    NSApp.postEvent(event, atStart:false)
                }
            }
            if !app.isPaused { app.togglePlaying() }
            try space()
            try await wait("space play") { !app.isPaused }
            try space()
            try await wait("space pause") { app.isPaused }
            try check(host.isKeyWindow && app.externalReview, "focus retained after keys")
            print("PASS local space events play/pause on dual display")
            manager.stop()
            let pair = DuplicateComparisonPlayer()
            guard let sideA = DuplicateFile(one), let sideB = DuplicateFile(two) else { throw Failure(message:"pair") }
            app.showsDuplicates = true
            try await pause()
            manager.comparison = pair
            await pair.load([sideA,sideB], offsets: [:], selected: one)
            defer { pair.stop() }
            for side in pair.sides { side.player.volume = 0 }
            pair.listen(to: two)
            try check(pair.audio == two, "B requires audio in synthetic MP4")
            manager.apply([id:.a])
            pair.togglePlayback()
            try await wait("A starts") { pair.position > 0.3 }
            for role: DisplayRole in [.b,.comparison] {
                manager.apply([id:role])
                try await pause(250)
                _ = try output(role)
                try check(pair.audio == two && pair.playing, "audio B retained")
            }
            try check(pair.sides.count == 2, "both sides")
            let skew = abs(pair.sides[0].player.currentTime().seconds - pair.sides[1].player.currentTime().seconds)
            try check(skew < 0.04, "pair sync")
            print("PASS A->B->Both retains audio B, end skew (s)", skew)
            return
        }
        app.open([one,two], expandSingle: false)
        try await wait("local presentation") { app.activeFile == one && app.canArchive }
        manager.apply([id: .video])
        try check(!app.canArchive, "new display must wait")
        try await wait("external presentation") { app.canArchive && app.externalReview }
        try check(host.isKeyWindow, "no focus stolen")
        let win = try output(.video)
        try screenshot("P04-Clean", win)
        print("PASS dual MP4 presented, key window retained")
        let old = app.reviewGeneration
        app.archiveCurrent()
        app.archiveCurrent()
        try check(!app.canArchive, "second command blocked")
        app.acknowledgePicture(one, generation: old, external: true, window: win)
        try check(!app.canArchive, "stale receipt")
        try await wait("next file") { app.activeFile == two && app.canArchive }
        try check(!FileManager.default.fileExists(atPath: one.path) &&
                  FileManager.default.fileExists(atPath: two.path), "only one moved")
        app.undoTrash()
        try await wait("undo") { FileManager.default.fileExists(atPath: one.path) && app.canArchive }
        manager.stop()
        try check(!app.canArchive, "local receipt required")
        try await wait("local after stop") { app.canArchive && !app.externalReview }
        print("PASS double Archive, stale receipt refused, Undo and new local receipt")
        if FileManager.default.fileExists(atPath: mkv.path) {
            app.open([mkv], expandSingle: false)
            try await wait("MKV") { app.activeFile == mkv && app.canArchive }
            manager.apply([id:.video])
            try await wait("external MKV") { app.externalReview && app.canArchive }
            print("PASS MKV", app.itemSource?.label ?? "?")
            manager.stop()
        }
        app.open([one,two], expandSingle: false)
        try await wait("review folder") { app.activeFile == one && app.canArchive && app.visibleFiles.count == 2 }
        app.startReview()
        try await wait("local review ready") { app.canRate }
        manager.apply([id:.video])
        let feed = try output(.video)
        guard let surface = feed.contentView else { throw Failure(message:"no receiver") }
        surface.isHidden = true
        let first = app.reviewGeneration
        app.select(two)
        try await wait("second local picture") { app.activeFile == two && app.phase == .ready && app.displayReady }
        try await pause(300)
        try check(app.externalReview && app.needsDisplayReceipt, "hidden surface is not a displayed frame")
        app.acknowledgePicture(one, generation: first, external: true, window:feed)
        app.acknowledgePicture(two, generation: app.reviewGeneration, external: true, window:host)
        try check(!app.canArchive && !app.canTrash && !app.canRate, "wrong window or stale frame accepted")
        ReviewKey.keep.run(app)
        app.archiveCurrent()
        app.trashCurrent()
        try check(app.activeFile == two && app.reviewCount(.keep) == 0 &&
                  FileManager.default.fileExists(atPath:two.path), "action during delayed picture")
        surface.isHidden = false
        try await wait("second visible picture") { app.externalReview && app.canRate && app.canArchive && app.canTrash }
        ReviewKey.keep.run(app)
        try check(app.reviews.status(for:two) == .keep && app.reviews.status(for:one) == .unreviewed, "wrong rating")
        app.undoTrash()
        try await wait("undo review") { app.reviewCount(.keep) == 0 && app.canRate }
        print("PASS Review delayed external picture, stale source and wrong window refused, Keep/Archive/Trash blocked, correct Keep and undo")

        manager.stopVideoOutput()
        try check(!feed.isVisible && !app.externalReview && !app.canRate, "stop must require new local receipt")
        try await wait("local review restored") { app.canRate }
        if app.isPaused { app.togglePlaying() }
        try await wait("moving review") { app.player.rate > 0 }
        manager.apply([id:.video])
        try await wait("moving frame") { app.externalReview && app.canRate && app.player.rate > 0 }
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object:NSApp)
        try check(app.isPaused && manager.assignments.isEmpty && !app.canRate, "display-first interruption")
        try await wait("interrupted local review") { app.canRate && app.isPaused }
        try check(app.reviewHint?.contains("Display changed") == true, "missing route notice")
        print("PASS Stop Video Output, fresh local receipt, moving frame, simulated display-first loss pauses and requires local review")
        app.endReview()
        app.open([one], expandSingle: false)
        try await wait("edit ready") { app.activeFile == one && app.canEditVideo && app.canArchive }
        app.beginEditing()
        try await wait("quick edit") { app.clipEditor?.timeline != nil && app.clipEditor?.busy == nil }
        guard let editor = app.clipEditor else { throw Failure(message: "editor") }
        editor.player.isMuted = true
        manager.apply([id:.video])
        try await pause()
        _ = try output(.video)
        manager.stop()
        editor.multitrack()
        try await wait("Studio") { editor.busy == nil && editor.sequenceEditor?.player.frame != nil }
        guard let model = editor.sequenceEditor else { throw Failure(message: "no Studio") }
        model.player.muted = true
        model.mode = .precision
        try await pause()
        var master = model.audioDrafts.settings(model.sequence)
        master.trimDB = -4
        model.audioDrafts.set(master, for: model.sequence)
        let project = model.project, selection = model.selection, undo = model.history.canUndo
        for role: DisplayRole in [.video,.timeline,.media,.source,.inspector,.effects,.color,.mixer] {
            manager.apply([id:role])
            try await pause(220)
            let panel = try output(role)
            if role == .timeline { try screenshot("P03-Timeline", panel) }
            if role == .mixer {
                let sheet = NSAlert()
                sheet.messageText = "Synthetic mixer sheet"
                sheet.addButton(withTitle:"Close")
                sheet.beginSheetModal(for: panel) { _ in }
                try await wait("mixer sheet") { panel.attachedSheet != nil }
                manager.stopVideoOutput()
                try check(panel.isVisible && panel.attachedSheet === sheet.window && manager.detached == .mixer,
                          "video stop closed an unrelated sheet")
                panel.endSheet(sheet.window)
                try await wait("sheet closed") { panel.attachedSheet == nil }
                print("PASS independent mixer sheet survived video stop")
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
            } else { manager.stop() }
            try await pause()
            try check(!panel.isVisible && manager.detached == nil && model.project == project &&
                      model.audioDrafts.settings(model.sequence) == master && selection == model.selection &&
                      model.history.canUndo == undo, "preserve draft & project: " + role.rawValue)
            print("PASS", role.rawValue, "returned, project, undo availability, selection, draft retained")
        }
        print("PASS real dual display and simulated configuration event")
        app.endEditing(nil)
        try await pause()
        let comparison = DuplicateComparisonPlayer()
        guard let left = DuplicateFile(one), let right = DuplicateFile(two) else { throw Failure(message:"pair") }
        app.showsDuplicates = true
        try await pause()
        manager.comparison = comparison
        await comparison.load([left,right], offsets: [:], selected: one)
        comparison.listen(to:nil)
        defer { comparison.stop() }
        try check(comparison.ready && comparison.sides.count == 2, "pair loaded")
        manager.apply([id:.comparison])
        comparison.togglePlayback()
        try await wait("pair starts") { comparison.position > 0.3 }
        let pairOutput = try output(.comparison)
        try screenshot("P04-Pair", pairOutput)
        comparison.show(one)
        try await pause()
        comparison.show(two)
        try await pause()
        comparison.show(nil)
        try await pause()
        let drift = abs(comparison.sides[0].player.currentTime().seconds - comparison.sides[1].player.currentTime().seconds)
        try check(drift < 0.04 && comparison.audio == nil && pairOutput.isVisible, "A/B sync and route")
        print("PASS A/B, both, no output sound, endpoint drift (s)",drift)
    }
}
