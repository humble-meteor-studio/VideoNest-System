// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
@testable import PlayerCore

@main @MainActor enum ProjectLaunchChecks {
    struct Issue: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }

    static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: "Timeout waiting for editor")
    }

    static func homeEditor(_ movie: URL, root: URL) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let playback = Playback()
        playback.player.isMuted = true
        defer { playback.close() }
        func exerciseEscape(_ editor: ClipEditor, dirty: Bool, cancelOpening: Bool = false) async throws {
            let frame = NSRect(x: -30000, y: -30000, width: 900, height: 560)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.hidesOnDeactivate = false
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            defer { panel.orderOut(nil); panel.close() }
            let host = NSHostingView(rootView: ClipEditorView(editor: editor, close: playback.endEditing))
            host.sizingOptions = []
            panel.contentView = host
            host.frame = NSRect(origin: .zero, size: frame.size)
            panel.order(.below, relativeTo: 0)
            host.layoutSubtreeIfNeeded()
            try await wait { editor.shortcut != nil }
            try await Task.sleep(for: .milliseconds(200))
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
            if cancelOpening {
                // Start loading immediately before Escape on the main actor.
                // This covers cancellation even on a very fast machine.
                guard let session = editor.sequenceEditor else { throw Issue(message: "No open panel") }
                session.shutdown()
                editor.closeProject(session)
                editor.load(movie, at: 0)
                try check(editor.busy != nil, "opening expected")
            }
            try check(!panel.isKeyWindow && editor.shortcut?(escape) == true, "Escape event was ignored")
            if dirty {
                // Check the decision gate and exercise Keep Editing before SwiftUI presents a sheet.
                try check(editor.discard && playback.workspace == .editor && editor.dirty, "dirty exit")
                editor.discard = false
                editor.undo(redo: false)
                try await wait { editor.busy == nil }
                try check(!editor.dirty && editor.shortcut?(escape) == true, "escape after undo")
            }
            try await wait { playback.workspace == .player && playback.clipEditor == nil }
            try check(playback.isHome, "escape returned to wrong destination")
        }
        playback.beginProjectLaunch(.blank)
        guard let blank = playback.clipEditor, blank.returnsHome else { throw Issue(message: "no blank workspace") }
        try await exerciseEscape(blank, dirty: false)
        playback.beginProjectLaunch(.blank)
        guard let loading = playback.clipEditor else { throw Issue(message: "No editor to cancel") }
        try await exerciseEscape(loading, dirty: false, cancelOpening: true)
        try await wait { loading.busy == nil }
        try check(loading.timeline == nil, "cancelled load installed a timeline")
        playback.openFromHome(movie, action: .quickEdit)
        guard let editor = playback.clipEditor, editor.returnsHome else { throw Issue(message: "no Quick Edit") }
        editor.player.isMuted = true
        try await wait { editor.busy == nil }
        guard editor.timeline != nil else { throw Issue(message: editor.error ?? "quick timeline") }
        editor.boundary(false, 1)
        try check(editor.dirty, "expected trim")
        editor.confirmSave()
        try await wait { editor.busy == nil }
        try check(editor.confirming, editor.error ?? "no confirm")
        editor.confirming = false
        let target = root.appendingPathComponent("Trim.mov")
        editor.save(to: target)
        try await wait { editor.busy == nil }
        try check(editor.saved == target, editor.error ?? "save failed")
        editor.saved = nil
        let output = AVURLAsset(url: target)
        let (playable, length, tracks) = try await output.load(.isPlayable, .duration, .tracks)
        try check(playable && abs(length.seconds - 1) < 0.05 && tracks.contains { $0.mediaType == .audio }
                  && tracks.contains { $0.mediaType == .video }, "incorrect trim output")
        try await exerciseEscape(editor, dirty: true)
        print("PASS blank escape, Quick Edit trim/export, dirty guard, cancel, undo and Escape to Home")
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-project."), ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else { exit(2) }
        let a = root.appendingPathComponent("A/Source.mov")
        let b = root.appendingPathComponent("B/Source.mov")
        try await homeEditor(a, root: root)
        let editor = ClipEditor()
        editor.returnsHome = true
        let store = editor.sequenceStore
        editor.startProject(.blank)
        guard let session = editor.sequenceEditor else { throw Issue(message: "no empty editor") }
        try check(!session.dirty && session.sequence.duration == 0 && session.sequence.tracks.count == 4, "empty session")
        try await Task.sleep(for: .milliseconds(280))
        try check(try store.drafts().isEmpty, "empty draft")
        session.append([a])
        try await wait { session.busy == nil }
        try check(session.dirty && session.sequence.duration == NLETime.scale * 2, "first append")
        try await wait { (try? store.drafts().count) == 1 }
        session.undo(redo: false)
        try check(!session.dirty && session.project.sources.isEmpty, "undo empty")
        try await wait { (try? store.drafts().isEmpty) == true }
        session.undo(redo: true)
        try check(session.dirty && !session.project.sources.isEmpty, "redo empty")
        editor.newProject()
        guard let second = editor.sequenceEditor, second !== session else { throw Issue(message: "new tab") }
        second.shutdown()
        editor.closeProject(second)
        try check(editor.sequenceEditor === session && session.dirty, "tab state lost")
        let file = root.appendingPathComponent("Source.vnedit")
        let doc = try store.save(session.project, to: file)
        session.shutdown(discard: true)
        editor.closeProject(session)
        try await wait { (try? store.drafts().isEmpty) == true }
        print("PASS blank Studio, append sound and picture, undo, redo, draft and tab isolation")

        let template = ClipEditor()
        template.startProject(.template(file))
        try await wait { template.busy == nil }
        guard let model = template.sequenceEditor else { throw Issue(message: "layout") }
        try check(!model.dirty && model.document == nil && model.project.id != doc.project.id, "template intent")
        try check(model.project.sources.isEmpty && model.sequence.duration == 0 && model.sequence.tracks.count == 4, "template retained media")
        model.update { doc, index in doc.sequences[index].name = "Edited" }
        try check(model.dirty, "template changed")
        model.shutdown(discard: true)
        try check(try store.inspect(file).revision == doc.revision, "template modified source")
        let opened = ClipEditor()
        opened.loadProject(file)
        try await wait { opened.busy == nil }
        try check(opened.sequenceEditor?.project == doc.project && !opened.dirty, "open with no playing file")
        guard let reopened = opened.sequenceEditor else { throw Issue(message: "failed to reopen") }
        reopened.update { doc, index in doc.sequences[index].name = "Edited" }
        var finished = false
        reopened.save(asNew: false) { finished = true }
        try await wait { reopened.busy == nil }
        let persisted = try store.inspect(file)
        try check(finished && !reopened.dirty && persisted.project.sequences[0].name == "Edited", "Save and Close failed")
        opened.shutdown()
        print("PASS create from template without source writes, reopen saved project with no active player")

        let kept = ClipEditor()
        let expected = [a: ReviewStore.identity(for: a)!, b: ReviewStore.identity(for: b)!]
        kept.startProject(.kept([b, a]), expectedIDs: expected)
        try await wait { kept.busy == nil }
        guard let assembled = kept.sequenceEditor else { throw Issue(message: kept.error ?? "no selection") }
        try check(kept.returnTitle == "Return to Review", "return to review")
        let sequence = assembled.sequence
        try check(assembled.dirty && assembled.document == nil && assembled.project.sources.map(\.url) == [b, a], "review queue order")
        try check(sequence.tracks[0].clips.count == 2 && sequence.duration == NLETime.scale * 5, "range")
        try check(sequence.tracks[2].clips.count == 1 && sequence.tracks[2].clips[0].start == NLETime.scale * 3, "sound alignment")
        try check(sequence.settings.width == 480 && sequence.settings.fpsNumerator == 30, "first source settings")
        assembled.shutdown(discard: true)
        try check(!FileManager.default.fileExists(atPath: SceneCollection.location(in: ReviewStore.storageDirectory).path), "review selection replaced shelf")
        let broken = root.appendingPathComponent("Bad.mov")
        try Data("invalid".utf8).write(to: broken)
        for urls in [[], [b, broken], [a, root.appendingPathComponent("missing.mov")]] {
            let refused = ClipEditor()
            refused.startProject(.kept(urls))
            try await wait { refused.busy == nil }
            try check(refused.sequenceEditor == nil && refused.error != nil, "partial selection")
        }
        let changed = ClipEditor()
        changed.startProject(.kept([a]), expectedIDs: [a: "replacement"])
        try await wait { changed.busy == nil }
        try check(changed.sequenceEditor == nil && changed.error != nil, "replaced file was imported")
        let cancelled = ClipEditor()
        cancelled.startProject(.kept([b, a]))
        cancelled.cancel()
        try await wait { cancelled.busy == nil }
        try check(cancelled.sequenceEditor == nil && cancelled.error == nil, "cancellation")
        print("PASS ordered kept videos, linked audio offset, first-source format, all-or-none and cancellation")
    }
}
