// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
@testable import SequenceKeyHost

@main @MainActor enum SequenceKeys {
    struct Failure: Error { let why: String }
    static let delegate = VideoNestApp()
    static var host: NSWindow { delegate.window }
    static var app: Playback { delegate.playback }

    static func main() {
        if CommandLine.arguments.contains("--front") {
            print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
            return
        }
        let prior = ProcessInfo.processInfo.environment["VN_PRIOR_PID"].flatMap(Int32.init)
            .flatMap { NSRunningApplication(processIdentifier: $0) }
        let ns = NSApplication.shared
        ns.setActivationPolicy(.regular)
        ns.delegate = delegate
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true, "resumeFolder": false],
                                                forName: UserDefaults.argumentDomain)
        Task {
            var code: Int32 = 0
            do {
                try await run()
                print("PASS all")
            } catch {
                print("FAIL", error, "app", app.openError ?? "-", "edit", app.clipEditor?.error ?? "-",
                      "sequence", app.clipEditor?.sequenceEditor?.message ?? "-", "active", ns.isActive,
                      "key", delegate.window?.isKeyWindow == true, "sheet", delegate.window?.attachedSheet != nil)
                code = 1
            }
            if app.editingVideo { app.endEditing(nil) }
            await app.shutdown()
            let restore = ns.isActive
            delegate.window?.orderOut(nil)
            if restore, let prior, !prior.isTerminated { print("focus restore", prior.activate()) }
            fflush(nil)
            exit(code)
        }
        ns.run()
    }

    static func require(_ value: Bool, _ why: String) throws {
        if !value { throw Failure(why: why) }
    }

    // Exercise the real views independently of toolbar layout and localization.
    // No recording, file chooser, or export is started.
    static func checkPanel<V: View>(_ name: String, _ model: SequenceEditor, _ content: V) async throws {
        let project = model.project, selection = model.selection, position = model.player.position
        let undo = model.history.canUndo, redo = model.history.canRedo
        let dual = model.dual, mode = model.mode
        let panel = NSWindow(contentViewController: NSHostingController(rootView: content))
        panel.isReleasedWhenClosed = false
        host.beginSheet(panel, completionHandler: nil)
        try await wait("show " + name) { panel.isVisible && host.attachedSheet === panel }
        try await Task.sleep(for: .milliseconds(500))
        try require(panel.frame.width > 0 && panel.frame.height > 0, name + " layout")
        host.endSheet(panel)
        try await wait("dismiss " + name) { host.attachedSheet == nil && host.isKeyWindow }
        try await focused()
        try require(model.project == project && selection == model.selection && position == model.player.position &&
                    model.history.canUndo == undo && model.history.canRedo == redo && model.dual == dual &&
                    model.mode == mode, "unexpected edit or view change in " + name)
        print("PASS", name, host.styleMask.contains(.fullScreen) ? "fullscreen" : "windowed",
              "unchanged project, selection, position, undo/redo availability, focus")
    }

    static func wait(_ why: String, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() {
            if ContinuousClock.now > deadline { throw Failure(why: why) }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    static func focused() async throws {
        try await wait("host focus") {
            NSApp.isActive && NSApp.keyWindow === host && host.attachedSheet == nil && NSApp.modalWindow == nil
        }
    }

    static func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws {
        try require(NSApp.isActive && NSApp.keyWindow === host && host.attachedSheet == nil && NSApp.modalWindow == nil,
                    "focus lost before key")
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                characters: flags.contains(.shift) ? text.uppercased() : text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code), event.window === host
            else { throw Failure(why: "key creation") }
            NSApp.sendEvent(event)
        }
    }

    // Exercise runModal and check the actual save panel rather than replacing
    // the command target. Modal NSRunLoop needs an explicitly registered timer.
    @MainActor final class Watcher: NSObject {
        var name = ""
        var title = ""
        var deadline = ContinuousClock.now + .seconds(5)
        @objc func inspect(_ timer: Timer) {
            if let panel = NSApp.modalWindow as? NSSavePanel {
                title = panel.title
                name = panel.nameFieldStringValue
                timer.invalidate()
                panel.cancel(nil)
            } else if ContinuousClock.now > deadline {
                timer.invalidate()
                if NSApp.modalWindow != nil { NSApp.abortModal() }
            }
        }
        func arm() -> Timer {
            let timer = Timer(timeInterval: 0.05, target: self, selector: #selector(inspect(_:)), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .modalPanel)
            return timer
        }
    }

    static func modal(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags,
                      _ suffix: String, _ label: String) async throws {
        try await focused()
        let watcher = Watcher()
        let timer = watcher.arm()
        defer { timer.invalidate() }
        try key(code, text, flags)
        try await wait(label) { !watcher.name.isEmpty }
        try require(watcher.name.hasSuffix(suffix), "wrong destination " + watcher.name)
        print("PASS", label, watcher.title, watcher.name)
        try await focused()
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: env["VIDEONEST_REGRESSION_DIR"] ?? "/", isDirectory: true)
            .deletingLastPathComponent()
        try require(directory.path.hasPrefix("/private/tmp/vn-keys.") &&
                    env["VIDEONEST_REGRESSION_DIR"] == directory.appending(path: "session").path &&
                    env["CFFIXED_USER_HOME"] == directory.appending(path: "home").path, "isolation")
        try await wait("delegate") { delegate.window != nil }
        app.player.isMuted = true
        NSApp.activate()
        host.makeKeyAndOrderFront(nil)
        app.open([directory.appending(path: "source.mp4")], expandSingle: false)
        try await wait("ready") { app.phase == .ready && app.canEditVideo && app.displayReady }
        // Only ask for activation before the first key. A lost focus later is a failure.
        for _ in 0..<4 where !NSApp.isActive {
            NSRunningApplication.current.activate(options: [])
            host.makeKeyAndOrderFront(nil)
            host.makeKey()
            try await Task.sleep(for: .milliseconds(300))
        }
        try await focused()
        app.beginEditing()
        try await wait("Quick Edit") { app.clipEditor?.timeline != nil && app.clipEditor?.shortcut != nil && app.clipEditor?.busy == nil }
        guard let editor = app.clipEditor else { throw Failure(why: "missing editor") }
        editor.player.isMuted = true
        try await modal(1, "s", .command, ".vnedit", "Original Quick ⌘S")
        try await wait("save cancelled") { editor.busy == nil }
        try await modal(1, "s", [.command, .shift], ".vnedit", "Original Quick ⇧⌘S")
        try await wait("save as cancelled") { editor.busy == nil }
        try key(14, "e", .command)
        try await wait("original export confirmation") { editor.confirming }
        editor.confirming = false
        try await Task.sleep(for: .milliseconds(200))
        try await focused()
        let visible = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        try key(14, "e", [.command, .shift])
        try await wait("original export options") {
            NSApp.windows.contains { $0.isVisible && !visible.contains($0.windowNumber) &&
                String(describing: type(of: $0)).localizedCaseInsensitiveContains("popover") }
        }
        print("PASS Original Quick ⌘E confirmation, ⇧⌘E popover")
        editor.multitrack()
        try await wait("migration") { editor.busy == nil && editor.sequenceEditor?.player.frame != nil }
        guard let session = editor.sequenceEditor, let clip = session.sequence.tracks.first?.clips.first else {
            throw Failure(why: "migration result")
        }
        session.player.muted = true
        try require(clip.name.isEmpty && session.document == nil, "unnamed clip")
        session.mode = .quick
        session.selection = [clip.id]
        try await Task.sleep(for: .milliseconds(150))
        session.mode = .trim
        try await wait("Focus Trim") { session.outPoint == clip.end && session.focusStart }
        try await focused()
        try key(124, "\u{F703}")
        try require(session.inPoint == clip.start + session.tick, "trim in")
        try key(48, "\t")
        try require(!session.focusStart, "Tab")
        try key(123, "\u{F702}")
        try require(session.outPoint == clip.end - session.tick, "trim out")
        try key(48, "\t", .shift)
        try require(session.focusStart, "Shift-Tab")
        session.apply(.trim(clip.id, from: session.inPoint, to: session.outPoint!))
        session.mode = .quick
        let after = session.player.position
        try await Task.sleep(for: .milliseconds(100))
        session.mode = .precision
        try await Task.sleep(for: .milliseconds(100))
        try require(session.selected?.start == clip.start + session.tick && session.selected?.end == clip.end - session.tick &&
                    session.player.position == after && after == clip.end - 2*session.tick, "mode transfer")
        try key(6, "z", .command)
        try require(session.selected == clip && session.player.position == after, "undo across modes")
        print("PASS Quick → Focus Trim → Quick → Precision, Tab, Shift-Tab, both edges, position, undo")
        let destination = directory.appending(path: "work.vnedit")
        let store = editor.sequenceStore
        _ = try store.save(session.project, to: destination)
        app.endEditing(nil)
        try await Task.sleep(for: .milliseconds(180))
        app.beginProject(destination)
        try await wait("open saved project directly") {
            app.clipEditor?.shortcut != nil && app.clipEditor?.busy == nil && app.clipEditor?.sequenceEditor?.player.frame != nil
        }
        guard let model = app.clipEditor?.sequenceEditor else { throw Failure(why: "no project") }
        model.player.muted = true
        try require(model.mode == .precision && model.document?.revision.url == destination, "Precision on open")
        print("PASS project opened in Precision")
        for fullScreen in [false, true] {
            if fullScreen {
                host.toggleFullScreen(nil)
                try await wait("fullscreen") { host.styleMask.contains(.fullScreen) }
                try await Task.sleep(for: .milliseconds(850))
            }
            try await focused()
            let before = model.player.position
            model.loadViewer(directory.appending(path: "source.mp4"))
            try await wait("dual source") { model.busy == nil && model.viewer.ready }
            try require(!model.closed, "sequence closed during window transition")
            model.viewer.seek(NLETime.scale)
            model.viewer.setMark(start: true, step: model.tick)
            model.viewer.seek(2 * NLETime.scale - model.tick)
            model.viewer.setMark(start: false, step: model.tick)
            try require(model.player.position == before, "source changed program time")
            for dual in [false, true] {
                model.dual = dual
                model.showInspector = true
                model.composing = true
                let original = model.project
                model.selection = [model.sequence.tracks[0].clips[0].id]
                model.arrange(panel: nil, inset: true)
                try require(model.project != original, "composition did not edit")
                try await focused()
                try key(53, "\u{1b}")
                try await wait("composition exit") { !model.composing }
                model.undo(redo: false)
                model.showInspector = false
                try require(model.dual == dual && model.project == original, "workspace or canvas lost")
            }
            print("PASS Composition exit and undo from Precision and Dual Viewer")
            try await checkPanel("Mixer", model, SequenceMixer(model: model, player: model.player,
                                                               close: {}, sync: {}, record: {}))
            try await checkPanel("Sync", model, SequenceSyncView(model: model))
            try await checkPanel("Color", model, SequenceColorView(model: model))
            try await checkPanel("Titles", model, SequenceTitlesView(model: model))
            try await checkPanel("Delivery", model, SequenceDelivery(model: model, queued: {}))
            try await checkPanel("Proxy", model, SequenceProxyView(model: model))
            model.targetLayer = 2
            model.placeViewer(overwrite: false)
            print("Insert state", model.busy ?? "ready", model.closed, model.viewer.input, model.viewer.output,
                  model.targetLayer, model.sequence.tracks.map { $0.clips.count }, model.message ?? "ok")
            try await wait("insert V2") { model.sequence.tracks[1].clips.count == 1 }
            try require(model.sequence.tracks[1].clips[0].sourceIn == NLETime.scale, "wrong in")
            model.dual = false
            try await Task.sleep(for: .milliseconds(150))
            try await focused()
            try key(6, "z", .command)
            try require(model.sequence.tracks[1].clips.isEmpty, "keyboard undo insert")
            try key(6, "z", [.command, .shift])
            try require(model.sequence.tracks[1].clips.count == 1, "keyboard redo insert")
            try key(6, "z", .command)
            model.targetLayer = 1
            print("PASS dual viewer, V2 insert, focus, undo/redo fullscreen", fullScreen)
        }
        host.toggleFullScreen(nil)
        try await wait("windowed") { !host.styleMask.contains(.fullScreen) }
        try await Task.sleep(for: .milliseconds(850))
        try await focused()
        for mode in [SequenceEditor.Mode.quick, .precision] {
            model.mode = mode
            let label = mode.rawValue
            try await Task.sleep(for: .milliseconds(120))
            try await focused()
            let origin = 2*NLETime.scale
            model.player.seek(origin)
            try key(38, "j")
            try await wait(label + " J") { model.player.playing && model.player.position < origin }
            try key(40, "k")
            try require(!model.player.playing, label + " K reverse")
            let paused = model.player.position
            try key(37, "l")
            try await wait(label + " L") { model.player.playing && model.player.position > paused }
            try key(40, "k")
            try require(!model.player.playing, label + " K forward")
            print("PASS", label, "J K L K")
            let tick = mode == .quick ? NLETime.scale : NLETime.scale*3
            model.player.seek(tick)
            model.notice = nil
            try key(1, "s", .command)
            try await wait(label + " save") { model.busy == nil && model.notice?.hasPrefix("Saved ") == true }
            let saved = try store.open(destination)
            try require(saved.project.playhead == tick, label + " wrong saved playhead")
            print("PASS", label, "⌘S", tick)
            try await modal(1, "s", [.command, .shift], ".vnedit", label + " ⇧⌘S")
            // Both shortcuts now open the same review sheet before choosing a destination.
            for flags: NSEvent.ModifierFlags in [.command, [.command, .shift]] {
                let shortcut = flags.contains(.shift) ? "⇧⌘E" : "⌘E"
                try await focused()
                try key(14, "e", flags)
                try await wait(label + " " + shortcut + " review") {
                    model.exportOptions && host.attachedSheet != nil && !(host.attachedSheet is NSSavePanel)
                }
                try await Task.sleep(for: .milliseconds(200))
                model.exportOptions = false
                try await focused()
                print("PASS", label, shortcut, "export review and focus")
            }
        }
        app.endEditing(nil)
        try await wait("player restored") { app.workspace == .player && app.displayReady }
        try await focused()
        try key(1, "s", [.command, .shift])
        try await wait("PNG sheet") { host.attachedSheet is NSSavePanel }
        guard let panel = host.attachedSheet as? NSSavePanel else { throw Failure(why: "PNG") }
        let name = panel.nameFieldStringValue
        let png = panel.allowedContentTypes.contains(.png)
        panel.cancel(nil)
        try require(name.hasSuffix(".png") && png, "PNG type")
        try await focused()
        print("PASS Player ⇧⌘S", name)
        if !app.isPaused { app.togglePlaying() }
        let transport = PlayerTransport(playback: app)
        transport.seek(to: 1.4)
        try await wait("archive seek") { abs(transport.currentTime - 1.4) < 0.06 }
        let before = app.queueID, files = app.visibleFiles, query = app.fileQuery
        let start = transport.currentTime
        guard let source = app.activeFile else { throw Failure(why: "archive source") }
        delegate.addSceneToEdit()
        try await wait("add from Player") { app.showsSceneShelf && host.attachedSheet != nil }
        try require(app.sceneInput?.url == source && abs((app.sceneInput?.seconds ?? -1) - start) < 0.06, "scene input")
        var collection = app.sceneCollection
        _ = try collection.add(url: source, start: start, end: 3.2, name: "Test")
        collection.lastSource = source
        collection.lastSeconds = start
        try collection.save(directory: ReviewStore.storageDirectory)
        app.showsSceneShelf = false
        try await focused()
        delegate.openSceneCollection()
        try await wait("reopen collection") { app.showsSceneShelf && host.attachedSheet != nil }
        try require(app.sceneCollection.scenes.count == 1 && app.sceneInput == nil, "collection restore")
        let project = try await app.sceneCollection.makeProject()
        app.openCollectedProject(project)
        try await focused()
        try await wait("precision from collection") {
            app.workspace == .editor && app.clipEditor?.sequenceEditor?.mode == .precision &&
                app.clipEditor?.sequenceEditor?.player.frame != nil
        }
        app.endEditing(nil)
        try await focused()
        try require(app.workspace == .player && app.queueID == before && app.activeFile == source &&
                    app.visibleFiles == files && app.fileQuery == query &&
                    abs(transport.currentTime - start) < 0.06, "archive state after collection")
        try key(49, " ")
        try await wait("Space after scene return") { !app.isPaused }
        try key(49, " ")
        try await wait("pause after scene return") { app.isPaused }
        print("PASS Scene Collection → Precision → Player, media, position, queue, focus and Space")
        transport.seek(to: 0)
        try await wait("move away") { transport.currentTime < 0.1 }
        delegate.openSceneCollection()
        try await wait("collection resume") { host.attachedSheet != nil }
        app.resumeSceneSource()
        try await focused()
        try await wait("resume scene position") { abs(transport.currentTime - start) < 0.06 }
        print("PASS last scene position restored")
    }
}
