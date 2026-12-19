// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum RampUI56 {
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
        if name == "Graph" {
            for (type, x, top) in [(NSEvent.EventType.leftMouseDown, 98.0, 60.0),
                                    (.leftMouseDragged, 125, 68), (.leftMouseDragged, 170, 72), (.leftMouseUp, 170, 72)] {
                guard let e = NSEvent.mouseEvent(with:type, location: CGPoint(x:x,y:host.bounds.height-top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Issue(message: "event") }
                panel.sendEvent(e)
                try await Task.sleep(for:.milliseconds(75))
            }
            host.layoutSubtreeIfNeeded()
            guard let after = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { throw Issue(message: "no view") }
            host.cacheDisplay(in: host.bounds, to: after)
            guard let changed = after.representation(using: .png, properties: [:]) else { throw Issue(message:"png") }
            try changed.write(to: root.appending(path:"Dragged.png"))
            try check(bytes != changed, "Draft graph unchanged")
            print("PASS offscreen drag changes the draft")
        }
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
        let source = try await NLEImport.scan(media)
        let s = NLETime.scale
        var v = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 2*s)
        v.ramp = .bend(.init(first: 0.4, middle: 1.6, last: 0.4, position: 0.37))
        let seq = NLESequence(name:"Clock", tracks:[.init(name:"V1",kind:.video,clips:[v])])
        let p = NLEProject(sources:[source], sequences:[seq])
        let ed = try SequenceEditor(p, store:store, pristine:true)
        defer { ed.shutdown(discard:true) }
        ed.selection = [v.id]
        let graph = SequenceRateCurve(model: ed, scope:.selected, initial:v).controlSize(.small).padding(10).frame(width:250)
            .background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.dark)
        try await image("Graph",graph)
        try check(ed.project.sequences[0].tracks[0].clips[0] == v, "draft committed before Apply")
        _ = try store.saveDraft(p)
        try await image("Recovery", RecoveryBrowser(store: store) { _ in })
        let setup = ProjectSetupModel(store:store, kept:[media,root.appending(path:"Offline.mov")])
        try await wait("media check") { !setup.loading }
        try check(setup.compatibility?.ready == [media], "missing source")
        try await image("Preflight",ProjectSetupView(model:setup))
    }
}
