// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Studio70 {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("Studio70 PASS"); exit(0) }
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
        var row = NLETrack(name: "Stress", kind: .video)
        let step = seed.duration + NLETime.scale
        for i in 0..<4000 {
            var c = seed
            c.id = UUID(); c.linkID = nil; c.start = Int64(i) * step
            row.clips.append(c)
        }
        let index = NLETrackIndex(row)
        let ticks = (0..<8000).map { Int64(($0 * 191) % 4000) * step + ($0.isMultiple(of: 3) ? seed.duration : 0) }
        let clock = ContinuousClock()
        var start = clock.now
        let linear = ticks.map { tick in row.clips.first { $0.start <= tick && $0.end > tick }?.id }
        let elapsed = start.duration(to: clock.now)
        start = clock.now
        let result = ticks.map { index.clip(at: $0)?.id }
        print("4000 clips, 8000 lookups: linear", elapsed, "indexed", start.duration(to: clock.now))
        try check(result == linear, "point lookup")
        for tick in ticks.prefix(80) {
            let span = tick..<(tick + step * 4)
            try check(Array(index.visible(span)) == row.clips.filter { $0.end > span.lowerBound && $0.start < span.upperBound }, "visible span")
        }
        var big = project
        big.sequences[0].tracks = [row]
        start = clock.now
        let large = try store.duplicate(big, to: root.appending(path: "Extended cut.vnedit"))
        try check(try store.inspect(large.revision.url).project == large.project, "large round trip")
        print("4000 clips save and reopen", start.duration(to: clock.now))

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
        let positions: [CGFloat] = (0..<7).map { 640 + CGFloat($0 - 3) * 109 }
        for (i, desk) in StudioDesk.allCases.enumerated() {
            try await click(positions[i], 65)
            try await settle()
            try snapshot(desk.rawValue)
            try check(model.selection == [seed.id] && model.player.position == at && model.project == next, "state " + desk.rawValue)
            try check(model.showLibrary == (desk == .media), "media " + desk.rawValue)
            try check((model.mode == .quick) == (desk == .cut), "quick cut " + desk.rawValue)
        }
        for size in [NSSize(width: 1280, height: 800), NSSize(width: 860, height: 620), NSSize(width: 1024, height: 768), NSSize(width: 1440, height: 900), NSSize(width: 1920, height: 1080), NSSize(width: 1083, height: 768), NSSize(width: 1084, height: 768), NSSize(width: 1085, height: 768)] {
            panel.setContentSize(size)
            try await settle()
            for (i, desk) in StudioDesk.allCases.enumerated() {
                if (1083...1085).contains(Int(size.width)) && desk != .edit { continue }
                let x = host.bounds.width / 2 + CGFloat(i - 3) * (host.bounds.width < 960 ? 92 : 109)
                let start = clock.now
                let before = model.workspaceChoice ?? "-"
                try await click(x, 65)
                try check(model.workspaceChoice == desk.rawValue, "Expected \(desk.rawValue), got \(model.workspaceChoice ?? "-") at \(size)")
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                CATransaction.flush()
                print("COMMAND", Int(size.width), before, desk.rawValue, start.duration(to: clock.now))
                try await Task.sleep(for: .milliseconds(260))
                try check(model.selection == [seed.id] && model.player.position == at && model.project == next, "lost state " + desk.rawValue)
                try snapshot("\(Int(size.width))-\(desk.rawValue)")
            }
        }
        panel.setContentSize(NSSize(width: 860, height: 620))
        try await settle()
        try snapshot("Compact")
        let manager = NSHostingView(rootView: ProjectManager(store: store, current: target, open: { _ in }))
        panel.contentView = manager
        panel.setContentSize(NSSize(width: 782, height: 490))
        try await Task.sleep(for: .milliseconds(550))
        manager.layoutSubtreeIfNeeded()
        if let rep = manager.bitmapImageRepForCachingDisplay(in: manager.bounds) {
            manager.cacheDisplay(in: manager.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: root.appending(path: "Manager.png"))
        }
    }
}
