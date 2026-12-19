// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum HomeQuickAG {
    struct Issue: Error { let message: String }
    static let root = URL.currentDirectory().standardizedFileURL
    static let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
    static let media = root.appending(path: "input.mp4")

    static func check(_ pass: Bool, _ why: String) throws {
        if !pass { throw Issue(message: why) }
    }
    static func wait(_ message: String, _ done: () -> Bool) async throws {
        for _ in 0..<1000 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: message)
    }
    static func image<V: View>(_ name: String, _ view: V, _ size: CGSize? = nil, _ appearance: NSAppearance.Name = .darkAqua) async throws {
        NSApp.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: view)
        let panel = NSPanel(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size ?? host.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.appearance = NSApp.appearance
        if size != nil { host.sizingOptions = [] }
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        try await Task.sleep(for: .milliseconds(750))
        panel.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        if let size { try check(host.bounds.size == size, "Geometry changed") }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Issue(message: name) }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let bytes = rep.representation(using: .png, properties: [:]) else { throw Issue(message: name) }
        try bytes.write(to: root.appending(path: name + ".png"), options: .withoutOverwriting)
        print("Rendered", name, host.bounds.size)
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try check(root.lastPathComponent.hasPrefix("vn-home-ag.") &&
                      ReviewStore.storageDirectory.standardizedFileURL.path == root.appending(path: "profile").path, "Isolated profile required")
            NSApp.appearance = NSAppearance(named: .darkAqua)
            PlayerPreferences.registerDefaults()
            try await run()
            exit(0)
        } catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let compact = CGSize(width: 860, height: 620)
        let wide = CGSize(width: 1280, height: 800)
        let model = GraphiteModel()
        model.section = .watch
        try check(model.primaryAction == .files, "watch route")
        try await image("Watch", GraphiteHome(model: model, targeted: false) { _ in }, wide)
        try await image("Drop", GraphiteHome(model: model, targeted: true) { _ in }, compact)
        model.section = .quickEdit
        try check(model.primaryAction == .quickEdit, "quick edit route")
        try await image("Home-Quick", GraphiteHome(model: model, targeted: false) { _ in }, compact, .aqua)
        model.section = .studio
        model.previewsHidden = false
        model.recent = ["Studio study", "Earlier draft", "First cut"].map {
            HomeItem(url: root.appending(path: $0), title: $0, detail: "1920 × 1080 · 29.97 fps · 01:24")
        }
        try check(model.primaryAction == .project(model.recent[0].url), "project route")
        try await image("History-Light", GraphiteHome(model: model, targeted: false) { _ in }, compact, .aqua)
        try await image("History-Dark", GraphiteHome(model: model, targeted: false) { _ in }, wide)
        let playback = Playback()
        defer { playback.close() }
        var collection = SceneCollection()
        let frames = try await SceneFrames.read(media)
        let identity = try NLEMedia.fingerprint(media)
        for i in [0, 1] {
            let span = try frames.range(first: 25 * i, last: 25 * (i + 1) - 1)
            try collection.setRange(span, url: media, name: "Excerpt " + String(i + 1), fingerprint: identity)
        }
        playback.sceneCollection = collection
        try await image("Shelf-Light", SceneShelf(playback: playback), nil, .aqua)
        try await image("Shelf-Dark", SceneShelf(playback: playback))
        try check(playback.sceneCollection.scenes == collection.scenes, "appearance changed the scene collection")
        let setup = ProjectSetupModel(defaults: UserDefaults(suiteName: UUID().uuidString)!, store: store)
        setup.location = root
        setup.name = "Amber review"
        guard let preset = setup.presets.first(where: { $0.name == "Video Podcast" }) else { throw Issue(message: "missing preset") }
        setup.selectPreset(preset)
        try check(setup.canCreate && setup.presetName == preset.name, "preset selection")
        try await image("Preset", ProjectSetupView(model: setup))
        try await image("Preset-Light", ProjectSetupView(model: setup), nil, .aqua)
        try await image("Preset-Contrast", ProjectSetupView(model: setup), nil, .accessibilityHighContrastDarkAqua)
        try check(setup.canCreate && setup.presetName == preset.name, "preset changed with appearance")
        print("PASS AG04 Home routes and template selection retained")
        for (name, size) in [("Compact", compact), ("Precision", wide), ("Focus", wide)] {
            let editor = ClipEditor()
            defer { editor.shutdown() }
            editor.load(media, at: 2)
            try await wait("load clip") { editor.busy == nil }
            try check(editor.timeline != nil && editor.error == nil, editor.error ?? "no timeline")
            editor.select(start: 0.4, end: 1.4)
            editor.markRange()
            editor.select(start: 0.8, end: 3.2)
            editor.nudge(true, by: 1)
            editor.nudge(false, by: -1)
            editor.seek(2)
            guard let state = editor.timeline else { throw Issue(message: "no selection") }
            try check(abs(state.start - 0.84) < 0.00001 && abs(state.end - 3.16) < 0.00001 &&
                      state.ranges.count == 1 && state.ranges[0].start == 0.4 && state.ranges[0].end == 1.4, "frame nudges or range moved")
            editor.expanded = name == "Precision"
            editor.focus = name == "Focus"
            try await image("Quick-" + name, ClipEditorView(editor: editor) { _ in }, size)
            try check(state == editor.timeline && editor.error == nil, "render mutated timeline")
            print("PASS AG12", name, "25 fps, start 0.84, end 3.16, saved range unchanged")
        }
    }
}
