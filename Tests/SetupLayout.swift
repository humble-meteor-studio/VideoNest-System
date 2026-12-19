// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum SetupLayout {
    struct Failure: Error { let message: String }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                print("PASS SetupLayout")
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { exit(7) }
        NSApp.run()
    }

    static func run() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let model = ProjectSetupModel(defaults: defaults)
        let root = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let source = URL.currentDirectory().appending(path: "Roxen_001.mov").standardizedFileURL
        let name = "Lake Roxen"
        let location = URL(filePath: "/Movies/VideoNest", directoryHint: .isDirectory)
        model.name = name
        model.location = location
        var cancelled = false
        model.onCancel = { cancelled = true }
        let panel = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 710, height: 440),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        var host = NSHostingView(rootView: ProjectSetupView(model: model))
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw Failure(message: message) }
        }
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(300))
            panel.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try check(host.bounds.width == 710 && host.bounds.height <= 660, "sheet bounds \(host.bounds)")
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
            try await settle()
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
        func preserved(_ mode: ProjectSetupMode) throws {
            try check(model.mode == mode, "expected \(mode), got \(model.mode)")
            try check(model.name == name && model.location == location && model.media == [source] && model.preview != nil,
                      "common fields or source lost while switching to \(mode)")
        }

        try await settle()
        try check(model.mode == .automatic && model.canCreate, "empty automatic timeline")
        try snapshot("empty")
        model.addMedia([source])
        for _ in 0..<100 where model.preview == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await settle()
        try preserved(.automatic)
        try check(model.autoMatched && model.settings.width == 480 && model.settings.fpsNumerator == 25, "auto detection")
        try snapshot("automatic")
        let compact = host.bounds.height
        try await click(250, 333)
        try check(host.bounds.height > compact + 100, "expand advanced")
        try snapshot("advanced")
        try await click(355, 141)
        try preserved(.preset)
        try snapshot("browser")
        try await click(264, 285)
        try check(model.settings.width == 3840 && model.settings.height == 2160, "4K UHD")
        try snapshot("preset")
        try await click(389, 285)
        try check(model.favoriteNames.contains("4K UHD"), "favorite the active format")
        try await click(80, 204)
        try snapshot("favorites")
        try await click(264, 204)
        guard let field = panel.firstResponder as? NSTextView else { throw Failure(message: "search field focus") }
        field.insertText("podcast", replacementRange: field.selectedRange())
        try await settle()
        try check(model.presetName == "4K UHD", "search changed the selected preset")
        try await click(264, 242)
        try snapshot("search")
        try check(model.presetName == "Video Podcast" && model.settings.fpsNumerator == 30, "search all categories")
        let podcast = model.production
        try await click(355, 501)
        try preserved(.preset)
        try check(model.presetName == "Video Podcast" && model.production == podcast && model.settings.width == 1920 &&
                  model.settings.height == 1080 && model.settings.fpsNumerator == 25, "use rate alone")
        try snapshot("rate-only")
        try await click(80, 316)
        try snapshot("social")
        try await click(264, 242)
        try check(model.settings.width == 1080 && model.settings.height == 1920, "Vertical HD")
        try check(model.mismatch != nil, "aspect warning")
        try snapshot("portrait")
        try await click(575, 141)
        try preserved(.custom)
        try check(model.settings.height == 1920, "custom from preset")
        try await click(304, 222)
        try check(model.settings.width == 1920 && model.settings.height == 1080, "swap dimensions")
        try snapshot("custom")
        model.copyMedia = true
        model.settings.width = 1919
        try await settle()
        try check(!model.canCreate && model.validation != nil, "odd resolution")
        try snapshot("invalid")
        try await click(135, 141)
        try preserved(.automatic)
        try check(model.copyMedia && model.canCreate && model.settings.width == 480, "automatic restored")
        try await click(250, 333)
        try check(host.bounds.height == compact, "collapse advanced")
        try await click(666, 232)
        try check(model.media.isEmpty && !model.copyMedia && model.preview == nil, "clear media")
        try await click(510, host.bounds.height - 34)
        try check(cancelled, "cancel")

        let kept = ProjectSetupModel(defaults: defaults, kept: [source])
        kept.location = location
        // A new sheet gets a distinct view hierarchy, as in the actual app.
        host = NSHostingView(rootView: ProjectSetupView(model: kept))
        panel.contentView = host
        for _ in 0..<100 where kept.preview == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await settle()
        try check(kept.fromReview && kept.preview != nil && kept.media == [source], "review media")
        try await click(666, 232)
        try check(kept.media == [source], "review source locked")
        try snapshot("review")
        try await click(355, 141)
        try check(kept.mode == .preset && kept.media == [source], "review preset, mode \(kept.mode), loading \(kept.loading), protected \(kept.media == [source])")
        try await click(80, 342)
        try await click(264, 242)
        try snapshot("production")
        try check(kept.presetName == "Documentary" && kept.startWorkspace == "Media" && kept.settings.bitDepth == 10, "select template")
        try check(kept.media == [source] && kept.fromReview, "review media lost on selecting template")
        try await click(484, 459)
        try snapshot("duplicate")
        try check(kept.mode == .custom && kept.suggestedName == "Documentary Copy", "customize production copy")
        try check(kept.preferredDelivery == "proRes" && kept.videoTracks == 4, "keep production settings")
        try await click(355, 141)
        let original = kept.production, before = kept.settings
        func confirmSwitch(_ accept: Bool) async throws {
            try await click(616, 501)
            guard let sheet = panel.attachedSheet, let view = sheet.contentView else { throw Failure(message: "switch preview") }
            sheet.alphaValue = 0
            try check(kept.settings == before && kept.production == original, "switch changed fields before confirmation")
            if !accept, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: root.appending(path: "switch-review.png"))
            }
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: accept ? view.bounds.width - 80 : 55, y: 33),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure(message: "switch event") }
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
                else {
                    sheet.sendEvent(event)
                    if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast,
                                                inMode: .default, dequeue: true) { sheet.sendEvent(up) }
                }
            }
            for _ in 0..<20 where panel.attachedSheet != nil { try await Task.sleep(for: .milliseconds(50)) }
            try await settle()
            try check(panel.attachedSheet == nil, "sheet not dismissed · accept \(accept), \(kept.presetName)")
        }
        try await confirmSwitch(false)
        try check(kept.settings == before && kept.production == original, "cancel switch")
        try await confirmSwitch(true)
        try check(kept.presetName == kept.recommendation?.name && kept.mismatch == nil, "accept suggested preset")
        try await click(570, 501)
        try check(kept.settings.width == 480 && kept.settings.height == 270 && kept.settings.fpsNumerator == 25, "match frame size and rate")
        kept.name = String(repeating: "Very long project name ", count: 15)
        kept.location = location.appending(path: String(repeating: "A long folder name ", count: 8))
        try await settle()
        try check(!kept.canCreate && kept.validation != nil, "long invalid project name")
        try snapshot("long")
        kept.cancel()
    }
}
