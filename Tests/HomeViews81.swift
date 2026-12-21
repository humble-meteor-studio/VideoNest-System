// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main @MainActor enum HomeViews81 {
    struct Failure: Error { let message: String }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        Task { @MainActor in
            do {
                let env = ProcessInfo.processInfo.environment
                let root = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
                guard root.lastPathComponent.hasPrefix("vn-home81."),
                      env["HOME"] == root.path + "/home",
                      env["CFFIXED_USER_HOME"] == env["HOME"],
                      env["VIDEONEST_REGRESSION_DIR"] == root.path + "/profile" else {
                    throw Failure(message: "Isolated home required \(root.path) \(env["HOME"] ?? "-") \(env["CFFIXED_USER_HOME"] ?? "-")")
                }
                let sampleOnly = env["VN_SAMPLE_ONLY"] == "1"
                if !sampleOnly {
                    try await render(width: 900, height: 560)
                    try await render(width: 440, height: 262)
                    try await motion()
                }
                if env["VN_VIEWS_ONLY"] != "1" && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    try await sampleControls()
                }
                print("PASS HomeViews81")
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45) { exit(7) }
        NSApp.run()
    }

    /// Exercise the animation inputs independently of activation. A prohibited,
    /// transparent test process must never take focus from the user's window.
    static func motion() async throws {
        let report = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let sections: [HomeSection] = [.watch, .cleanUp, .review, .quickEdit, .studio]
        let play = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let layout = HomeLayout(CGSize(width: 900, height: 560))
        func artwork(_ section: HomeSection, _ enabled: Bool) -> AnyView {
            if section == .watch { return AnyView(HomeCinema81(layout: layout, motionAllowed: enabled, height: 250, perform: { _ in })) }
            if section == .studio { return AnyView(StudioDemo82(height: 340, compact: true, motionAllowed: enabled, perform: { _ in })) }
            return AnyView(HomeIllustration81(section: section, motionAllowed: enabled)
                .background(EditSurfaceStyle.base))
        }
        let panels = sections.map { section in
            let bounds = CGRect(x: 0, y: 0, width: 420, height: section == .studio ? 340 : section == .watch ? 250 : 120)
            let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.alphaValue = 0
            panel.hidesOnDeactivate = false
            let view = NSHostingView(rootView: artwork(section, play))
            view.sizingOptions = []
            panel.contentView = view
            view.frame = bounds
            panel.orderFrontRegardless()
            return (section, panel, view)
        }
        defer { for (_, panel, _) in panels { panel.orderOut(nil); panel.contentView = nil } }
        func sample(_ stage: String) throws -> [Data] {
            try panels.map { section, _, view in
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    throw Failure(message: "Missing motion bitmap")
                }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let data = rep.representation(using: .png, properties: [:]) else {
                    throw Failure(message: "Missing motion pixels")
                }
                try data.write(to: report.appending(path: "motion-\(section.rawValue)-\(stage).png"),
                               options: .withoutOverwriting)
                return data
            }
        }
        try await Task.sleep(for: .milliseconds(90))
        let initial = try sample("start")
        try await Task.sleep(for: .milliseconds(620))
        let middle = try sample("middle")
        try await Task.sleep(for: .milliseconds(1850))
        let late = try sample("late")
        for (section, _, view) in panels { view.rootView = artwork(section, false) }
        // Allow the 340 ms Review selection transition to finish before comparing steady frames.
        try await Task.sleep(for: .milliseconds(460))
        let stopped = try sample("stopped")
        try await Task.sleep(for: .milliseconds(920))
        let still = try sample("still")
        for (i, section) in sections.enumerated() {
            let changed = initial[i] != middle[i] || initial[i] != late[i]
            let stable = stopped[i] == still[i]
            print("Motion", section.rawValue, "allowed", play, "changed", changed, "stable when disabled", stable)
            guard changed == play && stable else { throw Failure(message: "Motion \(section)") }
        }
    }

    static func sendClick(_ panel: NSPanel, _ x: CGFloat, _ top: CGFloat, _ dragTo: CGFloat? = nil) throws {
        let events: [NSEvent.EventType] = dragTo == nil ? [.leftMouseUp, .leftMouseDown] : [.leftMouseUp, .leftMouseDragged, .leftMouseDown]
        for type in events {
            let position = type == .leftMouseDown ? x : (dragTo ?? x)
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: position, y: panel.contentView!.bounds.height - top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1) else { throw Failure(message: "event") }
            if type != .leftMouseDown { NSApp.postEvent(event, atStart: true) }
            else { panel.sendEvent(event) }
        }
    }

    static func sampleControls() async throws {
        let shots = StudioDemo82.shots
        guard shots.count == StudioReel83.cues.count, Set(shots).count == shots.count,
              shots.allSatisfy({ HomeArtwork.image($0) != nil }) else {
            throw Failure(message: "Sample needs a distinct image for every clip")
        }
        let bounds = CGRect(x: 0, y: 0, width: 650, height: 416)
        let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        var commands = [HomeAction]()
        let host = NSHostingView(rootView: StudioDemo82(height: 416, compact: false, motionAllowed: true,
                                                        perform: { commands.append($0) }))
        host.sizingOptions = []
        panel.contentView = host
        host.frame = bounds
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        func shot(_ name: String) async throws -> Data {
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure(message: "Bitmap") }
            host.cacheDisplay(in: bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure(message: "Pixels") }
            let report = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
            try data.write(to: report.appending(path: "sample-" + name + ".png"), options: .withoutOverwriting)
            return data
        }
        _ = try await shot("playing")
        try sendClick(panel, 27, 312)
        let paused = try await shot("paused")
        guard try await shot("held") == paused else { throw Failure(message: "Pause") }
        try sendClick(panel, 27, 312)
        guard try await shot("resumed") != paused else { throw Failure(message: "Resume") }
        try await Task.sleep(for: .seconds(6))
        let end = try await shot("end")
        guard try await shot("stopped") == end else { throw Failure(message: "Auto stop") }
        try sendClick(panel, 185, 312)
        guard try await shot("original") != end else { throw Failure(message: "Effects off") }
        try sendClick(panel, 185, 312)
        guard try await shot("restored") == end else { throw Failure(message: "Effects on") }
        try sendClick(panel, 27, 312)
        guard try await shot("replay") != end, commands.isEmpty else { throw Failure(message: "Replay") }
        for (i, name) in ["title", "grade", "dissolve", "sunset", "aurora"].enumerated() {
            let frame = [16, 51, 72, 92, 144][i]
            try sendClick(panel, min(634, 47 + CGFloat(frame) * 588 / 144), 380)
            let current = try await shot(name)
            if frame == 144 && current != end { throw Failure(message: "End differs after scrub") }
        }
        guard commands.isEmpty else { throw Failure(message: "Effects invoked project") }
        print("PASS Studio pause, resume, one pass, effects off/on, replay and scrub without a project command")
    }

    static func render(width: CGFloat, height: CGFloat) async throws {
        let normal = width == 900
        let model = GraphiteModel()
        model.previewsHidden = false
        let report = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        var commands = [HomeAction]()
        let host = NSHostingView(rootView: GraphiteHome(model: model, targeted: false) { commands.append($0) })
        host.sizingOptions = []
        panel.contentView = host
        host.frame = bounds
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(260))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        func click(_ x: CGFloat, _ top: CGFloat, dragTo: CGFloat? = nil, expect: HomeAction? = nil) async throws {
            commands.removeAll()
            try sendClick(panel, x, top, dragTo)
            try await settle()
            guard commands == (expect.map { [$0] } ?? []) else {
                throw Failure(message: "click at \(x),\(top) expected \(String(describing: expect)), got \(commands)")
            }
        }
        @discardableResult func snapshot(_ name: String) throws -> Data {
            guard host.bounds == bounds, let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw Failure(message: "Unexpected hosting bounds")
            }
            host.cacheDisplay(in: bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                throw Failure(message: "Missing pixels")
            }
            let file = "\(Int(width))-\(name).png"
            try data.write(to: report.appending(path: file), options: .withoutOverwriting)
            print("Rendered", file)
            return data
        }
        try await settle()
        let routes: [HomeAction] = [.files, .duplicates, .startReview, .quickEdit, .newProject]
        for (index, section) in HomeSection.allCases.enumerated() {
            if normal { try await click(90, 102 + CGFloat(index) * 57) }
            else { model.section = section; try await settle() }
            guard model.section == section, model.primaryAction == routes[index] else {
                throw Failure(message: "Route \(section) resolved to \(model.primaryAction)")
            }
            try snapshot(section.rawValue)
            // Let AppKit finish the off-screen cacheDisplay transaction before input.
            try await Task.sleep(for: .milliseconds(90))
            if normal && section == .review {
                try await click(490, 387, expect: .startReview)
                try await click(630, 387, expect: .scenes)
            }
            if normal && section == .quickEdit {
                try await click(555, 387, expect: .quickEdit)
                try await click(555, 187, expect: .quickEdit)
            }
            if normal && section == .cleanUp {
                try await click(490, 373, expect: .duplicates)
                try await click(625, 373, expect: .health)
                try await click(562, 409, expect: .library)
            }
            if section == .watch {
                try await click(normal ? 315 : 185, normal ? 445 : 190, expect: .files)
                try await click(normal ? 470 : 315, normal ? 445 : 190, expect: .folder)
                print("PASS Watch Open Video / Open Folder", width)
            }
            if section == .studio {
                try await click(normal ? 325 : 190, normal ? 315 : 185, expect: .newProject)
                try await click(normal ? 480 : 325, normal ? 315 : 185, expect: .openProject)
                print("PASS Studio New Project / Open Project", width)
            }
            if normal && section == .watch {
                try await click(565, 170, expect: .files)
                for (i, action) in [HomeAction.files, .folder, .openProject, .newProject].enumerated() {
                    try await click((CGFloat(i) + 0.5) * width / 4, height - 32, expect: action)
                }
            }
        }
        if normal {
            try await click(540, 150, expect: .newProject)
            try await click(305, 428)
            let start = try snapshot("studio-before-drag")
            try await click(305, 428, dragTo: 660)
            let end = try snapshot("studio-scrub")
            guard start != end, model.recent.isEmpty else { throw Failure(message: "Studio scrub") }
            try await click(305, 428)
            guard try snapshot("studio-return") == start else { throw Failure(message: "Studio return") }
            print("PASS Studio sample scrub both ways, no project command")
        }

        let entries = try zip(["Northern Lights", "Atlantic", "Coastal drive", "A long project name for Northbound"],
                              ["studio", "surf4", "road2", "cabin"]).map { name, art in
            guard let source = Bundle.main.url(forResource: art, withExtension: "jpg", subdirectory: "Home"),
                  let image = NSImage(contentsOf: source) else { throw Failure(message: "Missing sample \(art)") }
            return HomeItem(url: report.appending(path: name + ".vnedit"), title: name,
                            detail: "1920 × 1080 · 25 fps · 01:24", image: image, modified: "Today")
        }
        model.recent = entries
        try await settle()
        try snapshot("studio-recent")
        guard model.primaryAction == .project(entries[0].url) else { throw Failure(message: "Resume route") }
        if normal {
            try await click(540, 150, expect: .project(entries[0].url))
            try await click(330, 395, expect: .project(entries[1].url))
        }

        model.previewsHidden = true
        try await settle()
        let hidden = try snapshot("studio-private")
        model.recent = []
        try await settle()
        let empty = try snapshot("studio-private-empty")
        guard hidden == empty && model.primaryAction == .newProject else {
            throw Failure(message: "Hidden history differs from empty history at width \(width)")
        }
        if normal {
            model.previewsHidden = false
            model.section = .watch
            host.rootView = GraphiteHome(model: model, targeted: true) { commands.append($0) }
            try await settle()
            try snapshot("watch-drop")
            model.busy = true
            try await settle()
            try snapshot("busy")
            try await click(120, 526)
        }
        print("PASS \(Int(width))×\(Int(height)) empty routes, project resume and private history")
    }
}
