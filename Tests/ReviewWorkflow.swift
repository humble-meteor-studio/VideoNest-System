// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

// The wrapper creates disposable copies, defaults and a separate review database.
@main @MainActor
enum ReviewWorkflow {
    static func wait(_ title: String, _ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw NSError(domain: title, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults.standard
        var settings: [String: Any] = [
            PlayerPreferences.startPaused: true, "reviewAdvance": true, "resumeFolder": false,
            "sidebarRecursive": false, "sidebarShowArchive": false, "sidebarAutoplay": false,
            "quickAdvance": true, "quickCount": 1, "quickSeconds": 1, "quickMinimum": 0, "quickSound": false
        ]
        func configure() {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        }
        configure()
        precondition(ReviewKey.remove.key == "x" && ReviewKey.reset.key == "u")
        settings[ReviewKey.keep.setting] = "x"
        configure()
        precondition(ReviewKey.keep.key == "x" && ReviewKey.remove.key.isEmpty)
        settings[ReviewKey.keep.setting] = nil
        configure()
        let fm = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let sub = root.appendingPathComponent("Sub", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        func movie(_ name: String, in folder: URL) throws -> URL {
            let url = folder.appendingPathComponent(name + ".mp4")
            try fm.copyItem(at: input, to: url)
            return url
        }
        let a = try movie("A", in: root)
        let b = try movie("B", in: root)
        let c = try movie("C", in: root)
        let d = try movie("D", in: sub)
        try Data().write(to: root.appendingPathComponent("Audio.m4a"))
        let p = Playback()
        p.player.isMuted = true
        func ready(_ file: URL) async throws {
            try await wait("ready " + file.lastPathComponent) { p.activeFile == file && p.canRate }
        }
        p.open([root])
        try await wait("initial playback") { p.phase == .ready }
        p.startReview(.unreviewed)
        try await ready(a)
        precondition(p.visibleFiles == [a,b,c] && p.reviewCount(.unreviewed) == 3)
        p.displayReady = false
        ReviewKey.keep.run(p)
        precondition(p.reviewed == 0 && p.reviewHint != nil)
        p.displayReady = true
        ReviewKey.keep.run(p)
        ReviewKey.keep.run(p)
        precondition(p.activeFile == b && p.reviewed == 1 && p.reviewCount(.keep) == 1)
        try await ready(b)
        precondition(p.progressTarget == a)
        p.previousRatedVideo()
        try await ready(a)
        precondition(p.reviewFilter == .unreviewed && p.visibleFiles == [b,c])
        p.fileQuery = "B.mp4"
        precondition(p.visibleFiles == [b] && !p.canRate && !p.canSkipReview)
        for action: ReviewKey in [.again, .remove, .reset, .skip] { action.run(p) }
        precondition(p.activeFile == a && p.skippedCount == 0 && p.reviews.status(for: a) == .keep)
        p.fileQuery = ""
        precondition(p.canRate && p.canSkipReview)
        print("PASS search blocks decisions on a hidden correction until scope is restored")
        p.rate(.again)
        try await ready(b)
        precondition(p.reviews.status(for: a) == .again && p.reviews.status(for: b) == .unreviewed)
        p.previousRatedVideo()
        try await ready(a)
        p.rate(.keep)
        try await ready(b)
        print("PASS Previous Rated Video corrects only A, preserves Unreviewed and continues with B")
        p.saveSession()
        precondition(p.reviews.session(for: root) == nil)
        settings["resumeFolder"] = true
        configure()
        p.skipReview()
        try await ready(c)
        p.previousRatedVideo()
        try await ready(a)
        p.endReview()
        p.resumeReview()
        try await ready(c)
        precondition(p.skippedCount == 1 && p.reviewFilter == .unreviewed)
        p.rate(.again)
        precondition(p.reviewPassEnded && p.skippedCount == 1 && p.reviewed == 2 && p.reviewCount(.again) == 1)
        precondition(p.reviewEndTitle != "First pass complete")
        p.previousRatedVideo()
        try await ready(c)
        p.endReview()
        p.resumeReview()
        try await wait("summary instead of skipped B") { p.reviewPassEnded && p.skippedCount == 1 }
        let lastCheckpoint = p.reviews.session(for: root)?.reviewDate
        precondition(lastCheckpoint != nil)
        settings["resumeFolder"] = false
        configure()
        print("PASS resume after a filtered correction continues at C or shows summary when done")
        p.showSkipped()
        try await ready(b)
        p.rate(.removeLater)
        precondition(p.skippedCount == 0 && p.reviewPassEnded && p.reviewed == 3)
        precondition(fm.fileExists(atPath: b.path))
        p.undoTrash()
        try await ready(b)
        precondition(p.skippedCount == 1 && p.reviews.status(for: b) == .unreviewed)
        p.rate(.keep)
        p.setReviewFilter(.again)
        try await ready(c)
        p.rate(.keep)
        precondition(p.reviewPassEnded && p.reviewCount(.keep) == 3)
        p.saveSession()
        precondition(p.reviews.session(for: root)?.reviewDate == lastCheckpoint)
        print("PASS first-frame gate, rapid keys, video-only pass, skip, revisit, non-destructive decisions, undo")
        p.setReviewFilter(nil)
        try await ready(a)
        // An explicit All Videos pass includes items that already have a rating.
        for next in [b, c] {
            p.rate(.keep)
            try await ready(next)
        }
        p.rate(.keep)
        precondition(p.reviewPassEnded && p.reviewed == 3)
        p.setReviewFilter(nil)
        try await ready(a)
        settings["reviewAdvance"] = false
        configure()
        p.setReviewSamples(true)
        try await wait("sample underway") { p.quickReview.isRunning && p.player.rate > 0 }
        p.rate(.unreviewed)
        precondition(!p.quickReview.isRunning && p.player.rate == 0 && p.activeFile == a)
        p.setReviewSamples(false)
        p.setReviewFilter(.unreviewed)
        try await ready(a)
        p.rate(.again)
        precondition(p.activeFile == a && p.canRate && !p.reviewPassEnded)
        p.rate(.keep)
        precondition(p.reviewCount(.keep) == 3 && p.activeFile == a)
        p.undoTrash()
        p.setReviewFilter(nil)
        try await ready(a)
        p.rate(.removeLater)
        let renamed = root.appendingPathComponent("Z.mp4")
        try fm.moveItem(at: a, to: renamed)
        try await ready(renamed)
        p.undoTrash()
        try await ready(renamed)
        precondition(!p.undoFailed && p.reviews.status(for: renamed) == .again)
        let replacement = try movie("replacement", in: sub)
        let oldItem = p.player.currentItem
        _ = try fm.replaceItemAt(renamed, withItemAt: replacement)
        try await wait("same-name replacement") {
            p.reviews.status(for: renamed) == .unreviewed && p.canRate && p.player.currentItem !== oldItem
        }
        precondition(p.player.rate == 0 && p.reviewed == 2)
        p.browse(sub)
        try await wait("preview") { p.browser.preview?.root == sub }
        p.rate(.keep)
        precondition(p.reviews.status(for: renamed) == .unreviewed && p.reviewHint != nil)
        p.showPlayingFolder()
        try await wait("return") { p.browser.preview == nil && p.canRate }
        print("PASS disabled advance, rename undo, replacement isolation and folder focus")
        p.endReview()
        settings["reviewAdvance"] = true
        settings["resumeFolder"] = true
        configure()
        p.startReview(.unreviewed, recursive: true)
        try await ready(d)
        precondition(p.reviewRecursive && p.totalVideoCount == 4)
        p.skipReview()
        try await ready(renamed)
        p.setReviewSamples(true)
        try await wait("samples finished") { !p.quickReview.isRunning && p.player.rate == 0 }
        precondition(p.activeFile == renamed && p.reviewSamples && p.skippedCount == 1)
        let position = p.player.currentTime().seconds
        await p.shutdown()
        let e = try movie("E", in: sub)
        let q = Playback()
        q.player.isMuted = true
        q.open([root])
        try await wait("session restored") { q.canRate && q.activeFile == renamed }
        precondition(q.reviewFilter == .unreviewed && q.skippedCount == 1 && q.reviewRecursive && q.reviewSamples)
        precondition(q.player.rate == 0 && abs(q.player.currentTime().seconds - position) < 0.3)
        precondition(q.newVideoCount == 1 && q.totalVideoCount == 5)
        q.rate(.keep)
        try await wait("samples follow rating") { q.activeFile == e && q.canRate && q.quickReview.isRunning }
        try await wait("wait for a decision") { !q.quickReview.isRunning && q.player.rate == 0 }
        precondition(q.activeFile == e)
        q.setReviewSamples(false)
        q.rate(.again)
        precondition(q.reviewPassEnded && q.skippedCount == 1)
        await q.shutdown()
        let r = Playback()
        r.player.isMuted = true
        r.open([root])
        try await wait("finished summary") { r.reviewPassEnded && r.totalVideoCount == 5 }
        precondition(r.reviewCount(.again) == 1 && r.reviewCount(.unreviewed) == 1)
        r.showSkipped()
        try await wait("continue skipped") { r.activeFile == d && r.canRate }
        r.rate(.keep)
        precondition(r.reviewPassEnded && r.reviewed == 5)
        r.endReview()
        precondition(!r.reviewing && r.canResumeReview)
        r.resumeReview()
        try await wait("explicit summary") { r.reviewPassEnded && r.totalVideoCount == 5 }
        r.setReviewFilter(.again)
        try await wait("group after resume") { r.canRate && r.activeFile == e }
        r.endReview()
        r.open([b])
        try await wait("explicit file retains priority") { !r.reviewing && r.activeFile == b && r.phase == .ready }
        precondition(r.canResumeReview)
        r.resumeReview()
        try await wait("explicit review") { r.canRate && r.activeFile == e && r.reviewFilter == .again }
        precondition(r.player.rate == 0)
        r.applyFilter(SmartFilter(modifiedFrom: Date(timeIntervalSince1970: 946684800)))
        try await wait("filtered review") { r.filterProgress == nil && r.visibleFiles.contains(e) && r.canRate }
        let older = try movie("older", in: root.deletingLastPathComponent())
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 915148800)], ofItemAtPath: older.path)
        _ = try fm.replaceItemAt(e, withItemAt: older, options: [.usingNewMetadataOnly])
        try await wait("replacement no longer matches") {
            !r.visibleFiles.contains(e) && r.activeFile != e && r.reviewCount(.again) == 0
        }
        precondition(r.player.rate == 0)
        print("PASS same-name replacement rechecked against the active metadata filter")
        await r.shutdown()
        print("PASS recursive session, new files, sample playback, paused resume and saved summary")
    }
}
