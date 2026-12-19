// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Gesture80 {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("Gesture80 PASS"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 85) { exit(7) }
        NSApp.run()
    }

    static func run() async throws {
        let root = URL.currentDirectory().standardizedFileURL
        let movies = root.appending(path: "source.mov")
        let store = NLEDocumentStore(directory: root)
        let project = try await ProjectLaunch.selection([movies])
        let target = root.appending(path: "Harbor.vnedit")
        let saved = try store.save(project, to: target)
        let version = try store.saveVersion(project, name: "First cut")
        try check(try store.versions(for: project.id).map { $0.standardizedFileURL.path } == [version.standardizedFileURL.path], "named snapshot")
        try check(try store.recent().map { $0.standardizedFileURL.path } == [target.standardizedFileURL.path], "version in recents")
        do { _ = try store.saveVersion(project, name: "../illegal"); throw Failure(message: "name accepted") }
        catch is CocoaError {}
        var next = project
        next.sequences[0].name = "Second edit"
        let second = try store.save(next, to: target, replacing: saved.revision)
        try check(try store.inspect(version).project == project && second.previous == project, "prior save")
        let copy = try store.duplicate(store.inspect(version).project, to: root.appending(path: "Backup.vnedit"))
        try check(copy.project.id != project.id && copy.project.sequences == project.sequences, "restored copy")
        do { _ = try store.duplicate(project, to: target); throw Failure(message: "overwritten") }
        catch is NLEDocument.Failure {}
        try check(try store.inspect(target).project == next, "original changed")
        let report = try await StudioReport.read(target, store: store)
        try check(report.size > 0 && report.missing.isEmpty, "health")
        try check(try await report.verify().isEmpty, "fingerprint")
        var missing = project
        missing.sources[0].url = root.appending(path: "absent.mov")
        let lost = try store.duplicate(missing, to: root.appending(path: "Missing.vnedit"))
        let offline = try await StudioReport.read(lost.revision.url, store: store)
        try check(offline.missing.count == 1, "offline")
        try check(try await offline.verify().count == 1, "offline fingerprint")
        print("PASS versions, recovery, identity, conflicts, health and offline media")

        let seed = project.sequences[0].tracks.first { $0.kind == .video }!.clips[0]
        let clock = ContinuousClock()
        let editor = ClipEditor()
        let model = try SequenceEditor(next, file: second, store: store)
        editor.activateProject(model)
        defer { model.shutdown(discard: true) }
        for _ in 0..<80 where !model.ready { try await Task.sleep(for: .milliseconds(50)) }
        try check(model.ready, "preview ready")
        model.selection = [seed.id]
        let panel = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 800),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: SequenceWorkspace(editor: editor, model: model, player: model.player, close: {}))
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(340))
            host.layoutSubtreeIfNeeded()
        }
        func click(_ x: CGFloat, _ top: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: host.bounds.height - top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure(message: "event") }
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
                else {
                    panel.sendEvent(event)
                    // Empty space (e.g. the locked Review row) has no button
                    // tracking loop. Deliver any remaining release locally so
                    // the next button cannot consume a stale mouse-up.
                    if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast,
                                                inMode: .default, dequeue: true) {
                        panel.sendEvent(up)
                    }
                }
            }
            for _ in 0..<4 { await Task.yield() }
            host.layoutSubtreeIfNeeded()
        }
        func snapshot(_ title: String) throws {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw Failure(message: "hosting bounds")
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure(message: "render") }
            try data.write(to: root.appending(path: "\(title).png"))
            print(title, host.bounds.size)
        }
        try await settle()
        model.player.seek(model.tick * 4)
        try await settle()
        let at = model.player.position
        try check(at > 0, "playhead")
        try snapshot("Start")
        func send(_ type: NSEvent.EventType, _ x: CGFloat) {
            let at = CGPoint(x: x, y: host.bounds.height - 699)
            let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            panel.sendEvent(event)
        }
        func key(_ code: UInt16) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            return model.handle(event)
        }
        for cancel in [true, false] {
            send(.leftMouseDown, 224)
            try await Task.sleep(for: .milliseconds(50))
            for x: CGFloat in [240, 296, 391] {
                let t = clock.now
                send(.leftMouseDragged, x)
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                CATransaction.flush()
                print("DRAG", x, t.duration(to: clock.now), model.draggingTimeline)
                try await Task.sleep(for: .milliseconds(65))
            }
            try snapshot("Drag")
            try check(model.draggingTimeline, "No drag")
            if cancel { try check(key(53), "Escape") }
            send(.leftMouseUp, 391)
            try await settle()
            if cancel {
                try check(model.project == next && !model.history.canUndo && !model.closeRequested, "escape mutated")
                print("PASS Escape")
            }
        }
        let trimmed = model.project
        let active = model.sequence.tracks.first { $0.kind == .video }!.clips[0]
        print("RESULT", active.start, model.tick)
        try check(active.start == model.tick * 4, "snap to frame 4")
        model.undo(redo: false)
        try await settle()
        try check(model.project == next && !model.history.canUndo, "one undo")
        model.undo(redo: true)
        try await settle()
        try check(model.project == trimmed, "redo")
        model.undo(redo: false)
        try await settle()
        model.selection = [seed.id]
        model.mode = .trim
        try await settle()
        for i in 1...4 {
            let t = clock.now
            try check(key(124), "right key")
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
            let firstUpdate = t.duration(to: clock.now)
            for _ in 0..<120 where model.player.frameTick != model.inPoint {
                try await Task.sleep(for: .milliseconds(1))
            }
            try check(model.player.frameTick == model.inPoint, "stale frame after keyboard trim")
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
            print("KEY", i, t.duration(to: clock.now), model.inPoint, "layout", firstUpdate)
            try await Task.sleep(for: .milliseconds(60))
        }
        try check(model.inPoint == active.start, "keyboard vs drag")
        try check(key(48) && !model.focusStart && key(123), "out trim")
        try check(model.outPoint == seed.end - model.tick, "out frame")
        try check(key(53) && model.project == next, "trim cancelled")
        print("PASS snap, 1 undo, redo, keyboard trim both edges")
    }
}
