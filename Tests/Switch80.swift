// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Switch80 {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("Switch80 PASS"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 85) { exit(7) }
        NSApp.run()
    }

    static func run() async throws {
        NSApp.appearance = NSAppearance(named: .darkAqua)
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
        let empty = try SequenceEditor(ProjectLaunch.emptyProject(), store: store, pristine: true)
        let otherEditor = ClipEditor()
        otherEditor.activateProject(empty)
        defer { empty.shutdown(discard: true) }
        let blank = NSHostingView(rootView: SequenceWorkspace(editor: otherEditor, model: empty, player: empty.player, close: {}))
        let wide = NSSize(width: 1280, height: 800)
        let small = NSSize(width: 860, height: 620)
        func capture(_ view: NSView, _ size: NSSize, _ name: String, _ appearance: NSAppearance.Name) async throws {
            NSApp.appearance = NSAppearance(named: appearance)
            panel.appearance = NSApp.appearance
            if panel.contentView !== view { panel.contentView = view }
            panel.setContentSize(size)
            try await Task.sleep(for: .milliseconds(520))
            view.layoutSubtreeIfNeeded()
            try check(view.bounds.size == size, "layout \(name) \(view.bounds)")
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure(message: "bounds") }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let bytes = rep.representation(using: .png, properties: [:]) else { throw Failure(message: "image") }
            try bytes.write(to: root.appending(path: name + ".png"))
            print("PASS",name,size)
        }
        try check(!empty.ready, "Export on empty sequence")
        try await capture(blank, wide, "Empty", .darkAqua)
        try await capture(blank, small, "EmptyCompact", .darkAqua)
        try await capture(blank, wide, "Light", .aqua)
        // A non-key panel does not inherit macOS accessibility contrast changes.
        // Set the SwiftUI test environment only, leaving the user's settings alone.
        let contrasted = NSHostingView(rootView: SequenceWorkspace(editor: otherEditor, model: empty, player: empty.player, close: {})
            .environment(\._colorSchemeContrast, .increased))
        try await capture(contrasted, wide, "ContrastLight", .accessibilityHighContrastAqua)
        try await capture(contrasted, wide, "ContrastDark", .accessibilityHighContrastDarkAqua)
        try await capture(host, small, "Compact", .darkAqua)
        try await capture(host, wide, "Populated", .darkAqua)
        try check(model.ready, "Export should be enabled")
        try check(model.player.position == at, "frame changed")
        let positions: [CGFloat] = (0..<7).map { 640 + CGFloat($0 - 3) * 109 }
        for (i, desk) in StudioDesk.allCases.enumerated() {
            try await click(positions[i], 65)
            try await settle()
            try snapshot(desk.rawValue)
            try check(model.selection == [seed.id] && model.player.position == at && model.project == next, "state " + desk.rawValue)
            try check(model.showLibrary == (desk == .media), "media " + desk.rawValue)
            try check((model.mode == .quick) == (desk == .cut), "quick cut " + desk.rawValue)
        }
        for n in 1...3 {
            for (i, desk) in StudioDesk.allCases.enumerated() {
                let t = clock.now
                let before = model.workspaceChoice ?? "-"
                try await click(positions[i], 65)
                for _ in 0..<120 where model.workspaceChoice != desk.rawValue || model.player.frameTick != at {
                    try await Task.sleep(for: .milliseconds(1))
                }
                try check(model.workspaceChoice == desk.rawValue && model.player.frameTick == at, "wrong desk or frame")
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                CATransaction.flush()
                print("COMMAND", n, before, desk.rawValue, t.duration(to: clock.now))
                try check(model.selection == [seed.id] && model.project == next, "project changed")
                try await Task.sleep(for: .milliseconds(290))
            }
        }
        try await click(positions[2], 65)
        try await settle()
        for (frame, title) in [(16, "DarkScene"), (22, "BrightScene")] {
            let time = model.tick * Int64(frame)
            model.player.seek(time)
            for _ in 0..<90 where model.player.frameTick != time { try await Task.sleep(for: .milliseconds(20)) }
            try check(model.player.frameTick == time, title)
            try await settle()
            try snapshot(title)
        }
        try check(!model.history.canUndo, "workspace change made an edit")
    }
}
