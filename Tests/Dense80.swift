// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Dense80 {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("Dense80 PASS"); exit(0) }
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
        let other = try await NLEImport.scan(root.appending(path: "vertical.mp4"))
        let tick = NLETime.scale / 25
        var absent = project.sources[0]
        absent.id = UUID()
        absent.url = root.appending(path: "offline.mov")
        let sources = [project.sources[0], other, absent]
        var tracks = [NLETrack]()
        for layer in 0..<12 {
            var row = NLETrack(name: "Long track name for field recording " + String(layer + 1), kind: layer < 4 ? .video : .audio)
            for i in 0..<6 {
                let src = layer == 3 && i == 5 ? absent : (layer < 4 && i % 2 == 1 ? other : sources[0])
                var part = NLEClip(sourceID: src.id, start: Int64(i) * tick * 8, sourceIn: 0, sourceOut: tick * 8)
                part.name = "Extremely long location and microphone name · instrument \(layer) take \(i)"
                if layer < 4 {
                    part.keyframes = [.init(property: .x, source: tick * 2, value: 0), .init(property: .x, source: tick * 6, value: 10)]
                    if i == 1 { part.transition = .init(kind: NLETransition.Kind.allCases[0], duration: tick * 2, color: "#FFFFFF") }
                } else { part.audio = NLEAudioSettings(fadeIn: tick * 2, fadeOut: tick * 3) }
                row.clips.append(part)
            }
            tracks.append(row)
        }
        let seq = NLESequence(name: "Project B · Dense", settings: project.sequences[0].settings, tracks: tracks)
        let next = NLEProject(sources: sources, sequences: [seq], activeSequenceID: seq.id)
        let editor = ClipEditor()
        let first = try SequenceEditor(project, store: store)
        editor.activateProject(first)
        first.studioViewports[first.sequence.id] = (2, tick * 3)
        first.selection = [first.sequence.tracks[0].clips[0].id]
        let previous = first.selection
        defer { first.shutdown(discard: true) }
        let model = try SequenceEditor(next, store: store)
        editor.activateProject(model)
        defer { model.shutdown(discard: true) }
        try await Task.sleep(for: .milliseconds(500))
        print("DRAFT", first.draftIssue ?? "A ok", model.draftIssue ?? "B ok")
        try check(first.draftRevision != nil && model.draftRevision != nil, "missing draft")
        try check(first.draftRevision?.url != model.draftRevision?.url, "draft collision")
        try check(try store.inspect(first.draftRevision!.url).project == project, "draft A contents")
        try check(try store.inspect(model.draftRevision!.url).project == next, "draft B contents")
        try check(!model.ready && model.offline.contains(absent.id), "missing original")
        model.selection = [tracks[3].clips[1].id]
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
        for size in [NSSize(width: 1280, height: 800), NSSize(width: 860, height: 620), NSSize(width: 1920, height: 1080)] {
            panel.setContentSize(size)
            try await settle()
            try snapshot("Dense-\(Int(size.width))")
        }
        let accessible = NSHostingView(rootView: SequenceWorkspace(editor: editor, model: model, player: model.player, close: {})
            .environment(\.dynamicTypeSize, .accessibility2)
            .environment(\.legibilityWeight, .bold))
        panel.contentView = accessible
        panel.setContentSize(NSSize(width: 1024, height: 768))
        try await settle()
        accessible.layoutSubtreeIfNeeded()
        if let rep = accessible.bitmapImageRepForCachingDisplay(in: accessible.bounds) {
            accessible.cacheDisplay(in: accessible.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: root.appending(path: "Accessibility.png"))
        }
        editor.activateProject(first)
        try check(first.project == project && first.studioViewports[first.sequence.id]?.zoom == 2 && first.selection == previous, "A changed")
        try check(model.project == next && model.selection == [tracks[3].clips[1].id], "B changed")
        print("PASS 72 clips / V4 A8 / 25 fps / mov landscape + mp4 portrait / 1 offline / two editors")
    }
}
