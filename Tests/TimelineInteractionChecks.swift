// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

/// Send events only to this private, transparent window. No system event tap.
@main @MainActor enum TimelineInteractionChecks {
    struct Rack: View {
        @ObservedObject var editor: ClipEditor
        var body: some View {
            if let state = editor.timeline {
                EditStripClips(editor: editor, state: state).id(editor.revision)
            }
        }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await exercise(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 55) { exit(7) }
        NSApp.run()
    }

    static func exercise() async throws {
        precondition(ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil)
        let urls = ["red", "blue", "lime"].map { URL(fileURLWithPath: $0 + ".mp4").standardizedFileURL }
        let editor = ClipEditor()
        editor.player.isMuted = true
        defer { editor.shutdown() }
        func settle() async throws {
            for _ in 0..<900 where editor.busy != nil { try await Task.sleep(for: .milliseconds(16)) }
            guard editor.busy == nil, editor.error == nil, editor.timeline != nil else {
                print("FAIL", editor.busy as Any, editor.error as Any)
                exit(1)
            }
            try await Task.sleep(for: .milliseconds(160))
        }
        editor.load(urls[0], at: 0)
        try await settle()
        editor.addClips(Array(urls.dropFirst()))
        try await settle()
        let original = editor.timeline!.clips
        precondition(original.map(\.url) == urls && editor.sourceDurations.count == 3)
        let rail = EditStripLayout(original, width: 900)
        precondition(rail.target(0, translation: 600) == 2 && rail.target(1, translation: -600) == 0)
        let short = EditStripLayout.trimmed(original[0], part: .start, delta: 9, duration: 4)
        precondition(short.startSeconds > 3.9 && short.startSeconds < 4)
        let full = EditStripLayout.trimmed(short, part: .start, delta: -20, duration: 4)
        precondition(full == original[0])
        let right = EditStripLayout.trimmed(full, part: .end, delta: -3, duration: 4)
        precondition(right.endSeconds == 1)
        precondition(EditStripLayout.trimmed(right, part: .end, delta: 20, duration: 4) == full)
        precondition(EditStripLayout.trimmed(full, part: .end, delta: .nan, duration: 4) == full)
        precondition(EditStripLayout.removing(0, from: [full]) == nil)
        precondition(EditStripLayout.removing(-1, from: original) == nil)
        precondition(EditStripLayout.removing(1, from: original) == [original[0], original[2]])
        print("PASS source bounds, opposite-edge clamp, drag targets, subset removal and last clip protection")

        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 980, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.center()
        let host = NSHostingView(rootView: Rack(editor: editor))
        host.sizingOptions = []
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await settle()

        func drag(_ start: Double, _ delta: Double) async throws {
            func event(_ type: NSEvent.EventType, _ fraction: Double) -> NSEvent {
                let p = host.convert(CGPoint(x: start + fraction * delta, y: host.bounds.midY), to: nil)
                return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            window.sendEvent(event(.leftMouseDown, 0))
            try await Task.sleep(for: .milliseconds(50))
            if delta != 0 {
                for step in [0.1, 0.6, 1.0] {
                    window.sendEvent(event(.leftMouseDragged, step))
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
            window.sendEvent(event(.leftMouseUp, 1))
            try await settle()
            host.layoutSubtreeIfNeeded()
        }
        try await drag(425, 0)
        if editor.selectedClip == nil { try await drag(425, 0) }
        guard editor.selectedClip == 1 && editor.timeline!.time == 4 else {
            let point = CGPoint(x: 425, y: 50)
            print("FAIL click", editor.selectedClip as Any, editor.timeline!.time, host.bounds, host.isFlipped,
                  host.hitTest(point) as Any, window.isKeyWindow, NSApp.isActive)
            exit(1)
        }
        let history = editor.history.back.count
        try await drag(140, 605)
        precondition(editor.timeline!.clips.map(\.url) == [urls[1], urls[2], urls[0]])
        precondition(editor.history.back.count == history + 1)
        editor.undo()
        try await settle()
        precondition(editor.timeline!.clips == original)
        try await drag(7, 80)
        let first = editor.timeline!.clips[0]
        precondition(first.startSeconds > 0.8 && first.startSeconds < 1.4 && first.endSeconds == 4)
        precondition(editor.timeline!.clips[1] == original[1])
        try await drag(7, -175)
        precondition(editor.timeline!.clips[0] == original[0])
        print("PASS hosted click selection, drag first to last, undo, trim and re-extend source start")
        func shortcut(_ modifiers: NSEvent.ModifierFlags, repeating: Bool = false) -> Bool {
            let arrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
            return editor.editStripShortcut(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: arrow, charactersIgnoringModifiers: arrow, isARepeat: repeating, keyCode: 124)!)
        }
        precondition(!shortcut([]))
        precondition(shortcut(.option) && editor.selectedClip == 1)
        precondition(shortcut([.shift, .option]))
        try await settle()
        precondition(editor.timeline!.clips.map(\.url) == [urls[0], urls[2], urls[1]])
        let edits = editor.history.back.count
        precondition(shortcut([.shift, .option], repeating: true) && editor.history.back.count == edits)
        editor.undo()
        try await settle()
        precondition(editor.timeline!.clips == original)
        print("PASS keyboard selection, movement, repeat isolation and undo")
    }
}
