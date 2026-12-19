// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

@main @MainActor
enum VisualReviewChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain([PlayerPreferences.startPaused: true, "reviewAdvance": true, "resumeFolder": false,
                                    ReviewKey.keep.setting: "j"], forName: UserDefaults.argumentDomain)
        precondition(VisualReviewState.command("J", repeating: false) == .keep)
        precondition(VisualReviewState.command("k", repeating: false) == nil)
        precondition(VisualReviewState.command("x", repeating: false) == .remove)
        precondition(VisualReviewState.command("x", repeating: true) == nil)
        precondition(!VisualReviewState.commands.contains(.trash))
        for n in [12, 24, 48] {
            let samples = VisualTimeline.samples(in: 204...384, count: n)
            precondition(samples.count == n && samples.first == 204 && samples.last! < 384)
            precondition(VisualTimeline.samples(in: 0...0.2, count: n) == [0])
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil)
        let fm = FileManager.default
        var clips: [VisualSource] = []
        for (n, input) in CommandLine.arguments.dropFirst(2).enumerated() {
            let url = URL(fileURLWithPath: input)
            let target = root.appendingPathComponent("\(n).\(url.pathExtension)")
            try fm.copyItem(at: url, to: target)
            let file = target.standardizedFileURL
            let source = VisualSource(file, identity: ReviewStore.identity(for: file)!)!
            let reader = await VisualReader.open(source, compatible: true)
            let frame = await reader?.frame(at: 2)
            if n < 2 { precondition(frame != nil && reader!.duration >= 4) }
            print("Sample", file.pathExtension, frame == nil ? "unavailable" : "decoded")
            clips.append(source)
        }
        let a = clips[0], b = clips[1]
        let preview = VisualPreview()
        preview.toggle(a)
        for _ in 0..<150 where preview.image == nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(preview.image != nil && preview.playing)
        preview.toggle(a)
        precondition(!preview.playing)
        preview.hover(a, fraction: 0.4)
        preview.hover(b, fraction: 0.6)
        try await Task.sleep(for: .milliseconds(500))
        precondition(preview.source == b && preview.image != nil)
        preview.stop()
        try await Task.sleep(for: .milliseconds(100))
        precondition(preview.image == nil && preview.source == nil)
        let store = VisualBookmarks(source: a, directory: root)
        let mark = VisualBookmark(id: UUID(), name: "Scene", time: 2)
        try store.save([mark])
        let marks = try store.read()
        precondition(marks == [mark])
        let p = Playback()
        p.player.isMuted = true
        p.open([a.url, b.url], expandSingle: false)
        for _ in 0..<500 where p.phase != .ready { try await Task.sleep(for: .milliseconds(16)) }
        p.enterWorkspace(.visual)
        for _ in 0..<500 where p.preparingReviews { try await Task.sleep(for: .milliseconds(16)) }
        guard p.visibleFiles == [a.url, b.url] else { print("FAIL", p.visibleFiles, a.url, b.url, p.phase, p.openError as Any); exit(1) }
        let state = p.visualState
        state.restore(p.visibleFiles, session: p.queueID, active: a.url)
        state.choose(b.url, in: p.visibleFiles)
        state.offset = 340
        state.restore([a.url], session: p.queueID, active: nil)
        precondition(state.selected == a.url && state.offset == 340)
        state.offset = 0
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 596),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: VisualReviewView(playback: p, close: {}, openVideo: { _, _ in }, cleanup: {}))
        host.sizingOptions = []
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(1000))
        func key(_ repeated: Bool) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: repeated, keyCode: 7) else { return }
            window.sendEvent(event)
        }
        precondition(p.workspace == .visual && !p.showsDuplicates && p.duplicates.shortcut == nil)
        let identities = try [a.url, b.url].map(MediaSelection.init)
        key(false)
        try await Task.sleep(for: .milliseconds(150))
        key(true)
        precondition(p.reviews.status(for: a.url) == .removeLater && state.selected == b.url)
        precondition(p.reviews.status(for: b.url) == .unreviewed)
        let afterX = try [a.url, b.url].map(MediaSelection.init)
        // The shared Undo stack should hold a rating, never a file move.
        precondition(afterX == identities && !p.fileOperation && p.duplicateUndoID == nil)
        precondition(p.undoTitle == "Undo " + ReviewStatus.removeLater.rawValue + " · " + a.url.lastPathComponent)
        print("PASS hosted Visual Review X marks Remove Later only, repeat isolated, both originals in place")
        precondition(fm.fileExists(atPath: a.url.path))
        precondition(p.visualRate(nil, file: a.url, expectedID: a.identity))
        precondition(p.reviews.status(for: a.url) == .removeLater)
        p.fileQuery = "1.mov"
        var filter = SmartFilter()
        filter.formats = "mov"
        p.applyFilter(filter)
        for _ in 0..<500 where p.filterProgress != nil || p.phase != .ready {
            try await Task.sleep(for: .milliseconds(16))
        }
        precondition(p.visibleFiles == [b.url])
        host.removeFromSuperview()
        p.inspectVisual(b.url, seconds: 2)
        for _ in 0..<500 where p.phase != .ready || abs(PlayerTransport(playback: p).currentTime - 2) > 0.15 {
            try await Task.sleep(for: .milliseconds(16))
        }
        precondition(p.activeFile == b.url && abs(PlayerTransport(playback: p).currentTime - 2) < 0.15)
        p.enterWorkspace(.visual)
        window.contentView!.addSubview(host)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        precondition(p.currentFilter == filter && p.fileQuery == "1.mov" && state.selected == b.url)
        precondition(host.bounds.width <= 880 && host.bounds.height <= 596)
        host.removeFromSuperview()
        var returned = false
        let board = NSHostingView(rootView: VisualStoryboard(source: b, playback: p, back: { returned = true },
            jump: { _ in preconditionFailure("ESC must not seek") }))
        board.sizingOptions = []
        board.frame = window.contentView!.bounds
        window.contentView!.addSubview(board)
        board.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        window.sendEvent(esc)
        try await Task.sleep(for: .milliseconds(100))
        precondition(returned && abs(PlayerTransport(playback: p).currentTime - 2) < 0.15)
        print("PASS hosted 880×596, selection, query and filter return, storyboard Escape")
        board.removeFromSuperview()
        p.clearAllFilters()
        precondition(p.visibleFiles.contains(a.url))
        try fm.moveItem(at: a.url, to: root.appending(path: "old.mp4"))
        try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[2]), to: a.url)
        precondition(!p.visualRate(.keep, file: a.url, expectedID: a.identity))
        let replacement = VisualSource(a.url, identity: ReviewStore.identity(for: a.url)!)!
        let empty = try VisualBookmarks(source: replacement, directory: root).read()
        precondition(!a.current && empty.isEmpty && (try? store.read()) == nil)
        await p.shutdown()
        print("PASS custom keys, time sampling, preview cancellation, rating, skip, jump, bookmark identity")
    }
}
