// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// The shell fixture runs these phases in separate processes with one isolated
/// profile. The real editor uses a muted AVPlayer. No open/save panel is shown.
@main @MainActor enum EditWorkflowChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
    static let archive = root.appendingPathComponent("Archive", isDirectory: true)
    static let original = archive.appendingPathComponent("Trips/Long.mp4")
    static let excerpt = archive.appendingPathComponent("Trips/Excerpt.mp4")
    static let first = archive.appendingPathComponent("Extras/First.mov")
    static let second = archive.appendingPathComponent("Extras/Second.mov")
    static let untouched = archive.appendingPathComponent("Extras/Untouched.mov")

    static func main() async {
        do {
            guard CommandLine.arguments.count == 2,
                  ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil,
                  ReviewStore.storageDirectory.resolvingSymlinksInPath().path ==
                    root.appendingPathComponent("session", isDirectory: true).resolvingSymlinksInPath().path,
                  root.lastPathComponent.hasPrefix("vn-edit-workflow.") else { throw Failure("Use EditWorkflow.sh") }
            NSApplication.shared.setActivationPolicy(.prohibited)
            PlayerPreferences.registerDefaults()
            UserDefaults.standard.setVolatileDomain([
                PlayerPreferences.startPaused: true, "resumeFolder": false, "sidebarRecursive": true,
                "sidebarShowArchive": false, "sidebarAutoplay": false, "reviewAdvance": false,
                PlayerPreferences.archiveFolder: "Reviewed"
            ], forName: UserDefaults.argumentDomain)
            switch CommandLine.arguments[1] {
            case "edit": try await edit()
            case "restore": try restore()
            default: throw Failure("Unknown phase")
            }
        } catch {
            print("FAIL", error, (error as NSError).userInfo)
            exit(1)
        }
    }

    static func wait(_ label: String, seconds: Double = 10, for ready: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !ready() {
            if ContinuousClock.now > end { throw Failure("Timeout waiting for " + label) }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    @discardableResult
    static func settle(_ editor: ClipEditor, _ label: String) async throws -> EditTimeline {
        try await wait(label, seconds: 90) { editor.busy == nil }
        if let message = editor.error { throw Failure(label + " · " + message) }
        guard let t = editor.timeline else { throw Failure(label + " · timeline missing") }
        return t
    }

    static func preview(_ editor: ClipEditor, from: Double, through: Double, selection: Bool = false) async throws {
        try await wait("AVPlayer ready") { editor.player.currentItem?.status == .readyToPlay }
        editor.seek(from)
        try await wait("preview seek") { abs(editor.player.currentTime().seconds - from) < 0.02 }
        editor.play(selection: selection)
        try await wait("preview playback past \(through)") {
            editor.tick()
            return editor.error != nil || (editor.timeline?.time ?? 0) >= through
        }
        guard editor.error == nil, editor.player.currentTime().seconds >= through,
              !selection || editor.previewRange else { throw Failure("Preview did not play the expected interval") }
        editor.stop()
    }

    static func save(_ editor: ClipEditor, to target: URL, duration: Double, audio: Bool = true,
                     video: Bool = true) async throws {
        editor.confirmSave()
        try await settle(editor, "prepare " + target.lastPathComponent)
        guard editor.confirming, editor.saveDetails.contains(editTime(duration)),
              editor.saveDetails.contains(target.pathExtension.uppercased()) else {
            throw Failure("Incorrect save confirmation: " + editor.saveDetails)
        }
        print("Saving", target.lastPathComponent, editor.saveTitle)
        editor.confirming = false
        editor.save(to: target)
        try await settle(editor, "save " + target.lastPathComponent)
        let asset = AVURLAsset(url: target)
        let (playable, length, tracks) = try await asset.load(.isPlayable, .duration, .tracks)
        guard editor.saved == target, playable, abs(length.seconds - duration) < 0.05,
              tracks.count(where: { $0.mediaType == .video }) == (video ? 1 : 0),
              tracks.count(where: { $0.mediaType == .audio }) == (audio ? 1 : 0) else {
            throw Failure("Unexpected output tracks, duration or URL for " + target.lastPathComponent)
        }
    }

    static func edit() async throws {
        let playback = Playback()
        playback.player.isMuted = true
        playback.open([archive])
        try await wait("recursive folder") { playback.visibleVideoCount == 4 && playback.phase == .ready }
        playback.enterWorkspace(.visual)
        try await wait("Visual Review") { playback.reviewing && !playback.preparingReviews }
        let state = playback.visualState
        state.restore(playback.visibleFiles, session: playback.queueID, active: playback.activeFile)
        state.choose(original, in: playback.visibleFiles)
        state.offset = 52
        guard state.selected == original else { throw Failure("Original absent from grid") }
        guard let identity = playback.reviews.cachedID(for: original),
              let source = VisualSource(original, identity: identity),
              let reader = await VisualReader.open(source) else { throw Failure("Visual reader") }
        guard abs(reader.duration - 2700) < 0.01 else { throw Failure("Duration: \(reader.duration)") }
        guard let sample = VisualTimeline.samples(in: 0...reader.duration, count: 48).last(where: { $0 < 204 }),
              await reader.frame(at: sample) != nil else { throw Failure("45-minute sampling") }
        playback.inspectVisual(original, seconds: sample)
        try await wait("storyboard jump") {
            playback.activeFile == original && playback.phase == .ready &&
                abs(PlayerTransport(playback: playback).currentTime - sample) < 0.12
        }
        playback.beginEditing()
        guard playback.workspace == .editor, playback.isPaused, let editor = playback.clipEditor else {
            throw Failure("Edit did not pause playback")
        }
        try await longEdit(editor, at: sample)
        try await wait("saved copy in watched directory") { playback.visibleFiles.contains(excerpt) }
        guard playback.activeFile == original else { throw Failure("Watcher switched the active file") }
        playback.endEditing(nil)
        playback.enterWorkspace(.visual)
        state.restore(playback.visibleFiles, session: playback.queueID, active: playback.activeFile)
        guard state.selected == original, state.offset == 52 else { throw Failure("Visual selection was lost") }
        print("PASS 45-minute storyboard, watched copy, original still active and retained grid position")

        try await advanced()
        for file in [first, second] {
            guard let id = playback.reviews.cachedID(for: file),
                  playback.visualRate(.removeLater, file: file, expectedID: id) else {
                throw Failure("Could not rate " + file.lastPathComponent)
            }
        }
        playback.enterWorkspace(.cleanup)
        let plan = try await ReviewCleanup.preview(playback)
        let frozen = try plan.selection([first])
        guard plan.totals[.removeLater]?.count == 2, frozen.count == 1, playback.beginReviewCleanup() else {
            throw Failure("Cleanup preview")
        }
        let result = await ReviewCleanup.perform(frozen, trash: false, directory: ReviewStore.storageDirectory,
            approved: { playback.reviews.duplicateRating($0.identity) == .removeLater }, progress: { _ in })
        playback.finishReviewCleanup(removing: result.removed)
        guard result.error == nil, result.removed == [first], !exists(first),
              [original, excerpt, second, untouched].allSatisfy(exists) else {
            throw Failure(result.error ?? "Cleanup moved the wrong files")
        }
        await playback.shutdown()
        print("PASS two ratings and one explicit move. Exiting before restore.")
    }

    static func longEdit(_ editor: ClipEditor, at sample: Double) async throws {
        editor.player.isMuted = true
        let opened = try await settle(editor, "load 45 minutes")
        guard opened.clips.first?.url == original, abs(opened.time - sample) < 0.12, !editor.dirty
        else { throw Failure("Initial source or playhead") }
        editor.expanded = true
        for position in [200, 202, 203.9] { editor.boundary(true, position, dragging: true) }
        editor.finishDrag()
        guard editor.history.back.count == 1 else { throw Failure("One drag created multiple undo steps") }
        editor.boundary(false, 384)
        editor.focus = true
        editor.nudge(true, by: 1)
        editor.focus = false
        editor.expanded = false
        editor.undo()
        let previous = try await settle(editor, "undo focus")
        guard previous.start == 203.9, previous.end == 384 else { throw Failure("Focus undo") }
        editor.expanded = true
        editor.undo(redo: true)
        let range = try await settle(editor, "redo focus")
        guard abs(range.start - 204) < 1e-8, range.end == 384, range.selected,
              editor.dirty, editor.history.forward.isEmpty else { throw Failure("Focus redo") }
        try await preview(editor, from: 204, through: 204.2, selection: true)
        print("PASS boundary drag, Focus Trim, cross-view undo/redo and muted selection preview")
        try await save(editor, to: excerpt, duration: 180)
    }

    static func advanced() async throws {
        let editor = ClipEditor()
        editor.player.isMuted = true
        defer { editor.shutdown() }
        editor.load(first, at: 0)
        try await settle(editor, "MOV with two audio tracks")
        guard editor.audioTracks == 2, let plan = editor.prepared else { throw Failure("Audio track count") }
        editor.expanded = true
        let peaks = try await plan.peaks(bins: 1800)
        let active = peaks.count(where: { $0 > 0.01 })
        guard peaks.count == 1800, active > 1700, peaks.allSatisfy({ (0...1).contains($0) }) else {
            throw Failure("Precision waveform: \(active) active bins of \(peaks.count)")
        }
        print("PASS Precision waveform", active, "active bins of", peaks.count)
        editor.boundary(true, 0.5)
        editor.boundary(false, 3.5)
        editor.apply { $0.trim() }
        let trimmed = try await settle(editor, "Trim")
        guard trimmed.duration == 3, !trimmed.selected, trimmed.clips[0].startSeconds == 0.5 else {
            throw Failure("Trim interval")
        }
        editor.boundary(true, 1)
        editor.boundary(false, 2)
        editor.apply { $0.cut() }
        let cut = try await settle(editor, "Cut")
        guard cut.duration == 2, cut.clips.map(\.startSeconds) == [0.5, 2.5],
              cut.clips.map(\.endSeconds) == [1.5, 3.5] else { throw Failure("Cut intervals") }
        try await preview(editor, from: 0.8, through: 1.15)
        editor.seek(0.5)
        editor.apply { $0.split() }
        let split = try await settle(editor, "Split")
        guard split.duration == 2, split.clips.count == 3, split.time == 0.5 else { throw Failure("Split") }
        editor.undo()
        let undone = try await settle(editor, "Undo Split")
        guard undone.clips == cut.clips else { throw Failure("Split undo") }
        editor.undo(redo: true)
        let redone = try await settle(editor, "Redo Split")
        guard redone.clips == split.clips else { throw Failure("Split redo") }
        print("PASS MOV Trim, Cut, preview across cut, Split and undo/redo")

        editor.apply { $0.settings.audioIndex = 1; $0.settings.audioOnly = true }
        try await settle(editor, "select second track")
        try await save(editor, to: root.appendingPathComponent("Alternate.m4a"), duration: 2, video: false)
        editor.addClips([second])
        try await wait("incompatible track rejection") { editor.busy == nil }
        guard editor.error != nil, editor.timeline?.clips == split.clips else {
            throw Failure("Silent second clip unexpectedly accepted with track 2")
        }
        editor.apply { $0.settings.audioOnly = false; $0.settings.audioIndex = nil }
        try await settle(editor, "mute")
        editor.addClips([second])
        let combined = try await settle(editor, "merge")
        guard combined.duration == 4, combined.clips.last?.url == second else { throw Failure("Merge") }
        editor.apply {
            $0.settings.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
            $0.settings.flipHorizontal = true
            $0.settings.quarterTurns = 1
        }
        try await settle(editor, "crop, flip and rotate")
        guard editor.player.currentItem?.videoComposition?.renderSize == CGSize(width: 128, height: 96)
        else { throw Failure("Preview frame size") }
        try await preview(editor, from: 1.8, through: 2.12)
        try await save(editor, to: root.appendingPathComponent("Joined.mov"), duration: 4, audio: false)
        print("PASS audio extraction, failed merge keeps edit, mute, merge, transform and live preview across join")
    }

    static func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    static func restore() throws {
        let journal = try CleanupJournal(directory: ReviewStore.storageDirectory)
        let history = try journal.history()
        guard history.count == 1, let row = history.first, row.source == first, row.canRestore,
              !exists(first), [original, excerpt, second, untouched].allSatisfy(exists) else {
            throw Failure("Post-restart history or unexpected automatic restore")
        }
        var removed = Set<URL>()
        try journal.restore([row.id], removing: &removed)
        guard removed.count == 1, exists(first), try journal.history().first?.state == .restored else {
            throw Failure("File was not restored")
        }
        print("PASS separate process, manual restore from journal")
    }
}
