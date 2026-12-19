// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

/// Host the actual editor. Send pointer events only to our own test window,
/// then use the same shortcut callback as the app's local event monitor.
@main @MainActor enum PrecisionInput {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(message: message) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await exercise(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { exit(7) }
        NSApp.run()
    }

    static func exercise() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        try check(root.lastPathComponent.hasPrefix("vn-edit-input.") &&
                  ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil, "Run via PrecisionInput.sh")
        let editor = ClipEditor()
        defer { editor.shutdown() }
        editor.player.isMuted = true
        func settle() async throws {
            let end = ContinuousClock.now.advanced(by: .seconds(30))
            while editor.busy != nil {
                try check(.now < end, "editor timeout")
                try await Task.sleep(for: .milliseconds(16))
            }
            try await Task.sleep(for: .milliseconds(180))
            try check(editor.error == nil && editor.timeline != nil, editor.error ?? "missing timeline")
        }

        editor.load(root.appendingPathComponent("Sample25.mp4"), at: 0)
        try await settle()
        // 900 pt compact strip plus two layers of 14 pt padding on each side.
        let interactive = ProcessInfo.processInfo.environment["VN_PRECISION_UI"] == "1"
        let frame = NSRect(x: 0, y: 0, width: 956, height: 660)
        let window: NSWindow
        if interactive {
            window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "VideoNest · Precision input test"
        } else {
            window = NSPanel(contentRect: frame, styleMask: [.titled, .nonactivatingPanel],
                             backing: .buffered, defer: false)
            window.alphaValue = 0
        }
        window.center()
        let host = NSHostingView(rootView: ClipEditorView(editor: editor, close: { _ in }))
        host.sizingOptions = []
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        // The first click on an inactive scroll view may be consumed just
        // to focus it. Request app activation only in the explicit UI run.
        if interactive {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
            window.makeKey()
        }
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await settle()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !window.isKeyWindow {
            try check(.now < deadline, "test panel did not receive focus")
            try await Task.sleep(for: .milliseconds(25))
        }

        func rail(_ view: NSView) -> NSRect? {
            if view is EditStripPointer.Surface { return view.convert(view.bounds, to: nil) }
            for child in view.subviews { if let frame = rail(child) { return frame } }
            return nil
        }

        func pointer(_ seconds: Double, fromEnd: Bool = false) async throws {
            host.layoutSubtreeIfNeeded()
            guard let track = rail(host), let state = editor.timeline else { throw Failure(message: "no clip rail") }
            let y = track.maxY + 5 + 23 // Filmstrip center above the clip rail.
            let width = host.bounds.width - 2 * track.minX
            let x = track.minX + seconds * width / state.duration
            func send(_ type: NSEvent.EventType, _ at: Double) {
                let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: at, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
            let start = fromEnd ? track.minX + width - 6 : x
            send(.leftMouseDown, start)
            try await Task.sleep(for: .milliseconds(50))
            if fromEnd {
                for fraction in [0.1, 0.6, 1.0] {
                    send(.leftMouseDragged, start + fraction * (x - start))
                    try await Task.sleep(for: .milliseconds(45))
                }
            }
            send(.leftMouseUp, x)
            try await Task.sleep(for: .milliseconds(100))
            if !fromEnd {
                let hit = window.contentView?.hitTest(CGPoint(x: x, y: y))
                try check(abs(editor.timeline!.time - seconds) < 1e-6,
                          "click at \(x),\(y) expected \(seconds) s, got \(editor.timeline!.time) s, active \(NSApp.isActive), key \(window.isKeyWindow), rail \(track), hit \(String(describing: hit))")
            }
        }

        func key(_ text: String, _ code: UInt16) async throws {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            try check(editor.shortcut?(event) == true, "unhandled shortcut \(text)")
            try await Task.sleep(for: .milliseconds(50))
        }

        func export(_ clips: [EditTimeline.Clip], _ filename: String, duration: Double) async throws {
            let plan = try await ClipExport.prepare(clips)
            try check(abs(plan.duration - duration) < 1e-6, "incorrect export duration \(plan.duration)")
            let preview = plan.playerItem()
            let previewDuration = try await preview.asset.load(.duration)
            try check(abs(previewDuration.seconds - duration) < 1e-6, "incorrect preview duration \(previewDuration.seconds)")
            try await ClipExport.save(plan, to: root.appendingPathComponent(filename), allowReencoding: true)
        }

        for start in [10.0, 40.0] {
            try await pointer(start)
            try await key("i", 34)
            try await pointer(start + 10)
            try await key("o", 31)
            try await key("m", 46)
        }
        let first = editor.timeline!
        try check(first.ranges.map(\.start) == [10, 40] && first.ranges.map(\.end) == [20, 50], "I/O/M ranges")
        try await export(first.sequence, "Joined.mp4", duration: 20)
        print("PASS hosted editor mouse clicks + I/O/M, 10–20 and 40–50 s at 25 fps, preview and joined export")

        editor.addClips([root.appendingPathComponent("Sample60.mp4")])
        try await settle()
        try check(editor.timeline!.duration == 120, "mixed timeline")
        try await pointer(70)
        try await key("i", 34)
        try await key(String(UnicodeScalar(NSRightArrowFunctionKey)!), 124)
        try await key("o", 31)
        try await key("m", 46)
        let mixed = editor.timeline!
        try check(mixed.start == 70 && abs(mixed.end - 70 - 1.0/60) < 1e-6 &&
                  mixed.ranges.last?.start == mixed.start && mixed.ranges.last?.end == mixed.end, "mixed I/O/M mark")
        try await export(mixed.range(mixed.start, mixed.end), "One.mp4", duration: 1.0/60)
        print("PASS hosted editor mouse + I/right arrow/O/M at 70 s after 25 + 60 fps, one-frame preview and export")

        // Reset the out point by marking a later in point, then drag the
        // physical end handle onto it. It must preserve exactly one frame.
        try await pointer(80)
        try await key("i", 34)
        try await pointer(70)
        try await key("i", 34)
        try await pointer(70, fromEnd: true)
        try check(editor.timeline!.start == mixed.start && editor.timeline!.end == mixed.end, "dragged handle clamp")
        print("PASS dragging Out onto In at 70 s preserves one 60 fps frame")
    }
}
