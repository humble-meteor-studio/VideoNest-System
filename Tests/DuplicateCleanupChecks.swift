// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

// Disposable byte fixtures only. No test needs the user's Trash.
@main @MainActor enum DuplicateCleanupChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([
            "sidebarRecursive": false, "sidebarShowArchive": false, "sidebarAutoplay": false,
            "resumeFolder": false, "archiveSubtitles": true, PlayerPreferences.archiveFolder: "Done"
        ], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!,
                          isDirectory: true).standardizedFileURL
        func file(_ path: String, _ bytes: [UInt8] = [1, 2, 3]) throws -> URL {
            let url = scratch.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: url, options: .withoutOverwriting)
            return url
        }
        let keeper = try file("Clips/Original.mp4")
        let a = try file("Clips/A.mp4"), b = try file("Clips/B.mp4")
        let subtitle = try file("Clips/A.srt")
        let other = try file("Clips/C.mp4", [1, 2, 4])
        func item(_ source: URL, keep: URL = keeper, exact: Bool = true) -> DuplicateCleanup.Item {
            (DuplicateFile(source)!, DuplicateFile(keep)!, exact)
        }
        func run(_ items: [DuplicateCleanup.Item]) async -> DuplicateCleanup.Report {
            await DuplicateCleanup.perform(items, archiveFolder: "Done", isKept: { _ in false }, progress: { _ in })
        }
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        let late = try file("Late/Copy.mp4")
        var pick = item(late)
        pick.file.expectsNoSubtitles = true
        let track = try file("Late/Copy.sv.srt")
        let stopped = await run([pick])
        precondition(stopped.moves.isEmpty && stopped.results.first?.skipped == true && exists(late) && exists(track))
        print("PASS new language-tagged subtitle blocks staged removal")
        let conflict = await run([item(a, keep: b), item(b, keep: a), item(keeper), item(other), item(subtitle)])
        precondition(conflict.results.count == 5 && conflict.results.allSatisfy(\.skipped))
        precondition(exists(a) && exists(b) && exists(keeper) && exists(other) && exists(subtitle))
        let suggestion = await run([item(other, exact: false)])
        precondition(suggestion.moves.count == 1 && exists(keeper) && !exists(other))
        let back = await DuplicateCleanup.restore(suggestion.moves)
        precondition(back.remaining.isEmpty && exists(other))
        print("PASS cross-group keepers, byte mismatch, non-media exclusion, manual suggestion and restore")

        let stale = try file("Stale/A.mp4")
        let old = item(stale)
        try fm.moveItem(at: stale, to: scratch.appendingPathComponent("old.mp4"))
        _ = try file("Stale/A.mp4")
        let linked = try file("Stale/B.mp4")
        let oldLink = item(linked)
        try fm.linkItem(at: linked, to: scratch.appendingPathComponent("link.mp4"))
        let staleKeeper = try file("Stale/K.mp4")
        let invalid = item(a, keep: staleKeeper)
        try Data([2, 1, 3]).write(to: staleKeeper)
        let nested = try file("Nested/X.mp4")
        let staleFolder = item(nested)
        let folder = nested.deletingLastPathComponent()
        let movedFolder = scratch.appendingPathComponent("OldNested", isDirectory: true)
        try fm.moveItem(at: folder, to: movedFolder)
        try fm.createSymbolicLink(at: folder, withDestinationURL: movedFolder)
        let rejected = await run([old, oldLink, item(linked), invalid, staleFolder, item(b, keep: linked)])
        precondition(rejected.results.count == 6 && rejected.results.allSatisfy(\.skipped))
        precondition([a, b, nested, stale, linked].allSatisfy(exists))
        print("PASS replaced source, changed keeper, replaced folder and existing or newly added hard links")

        let unsafe = try file("Unsafe/Movie.mp4")
        let alias = unsafe.deletingLastPathComponent().appendingPathComponent("Done")
        try fm.createSymbolicLink(at: alias, withDestinationURL: scratch)
        let symlink = await run([item(unsafe)])
        precondition(symlink.moves.isEmpty && exists(unsafe) && !exists(scratch.appendingPathComponent("Movie.mp4")))
        let blocker = try file("Clips/Done/B.mp4", [9])
        let partial = await run([item(b), item(a)])
        precondition(partial.results.count == 2 && !partial.results[0].moved && partial.results[1].canUndo)
        let bytes = try Data(contentsOf: blocker)
        precondition(bytes == Data([9]) && exists(b) && !exists(a) && exists(subtitle))
        try fm.moveItem(at: blocker, to: scratch.appendingPathComponent("blocker.mp4"))
        let archived = partial.moves[0].destination
        let original = scratch.appendingPathComponent("original.mp4")
        try fm.moveItem(at: archived, to: original)
        _ = try file("Clips/Done/A.mp4")
        let blocked = await DuplicateCleanup.restore(partial.moves)
        precondition(blocked.remaining.count == 1 && !exists(a) && exists(archived))
        try fm.moveItem(at: archived, to: scratch.appendingPathComponent("replacement.mp4"))
        try fm.moveItem(at: original, to: archived)
        let retry = await DuplicateCleanup.restore(blocked.remaining)
        precondition(retry.remaining.isEmpty && exists(a))
        print("PASS archive collision, sidecar preservation, changed archive entry and retry")

        let playback = Playback()
        playback.player.isMuted = true
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<300 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CocoaError(.fileReadUnknown)
        }
        func clean(_ plan: [DuplicateCleanup.Item], cancelAt: Int? = nil) async -> [DuplicateCleanup.Result] {
            await withCheckedContinuation { continuation in
                var count = 0
                playback.cleanDuplicates(plan, archiveFolder: "Done", progress: { _ in
                    count += 1
                    if count == cancelAt { playback.cancelDuplicateCleanup() }
                }, completion: { continuation.resume(returning: $0) })
            }
        }
        playback.open([a, b, keeper], expandSingle: false)
        try await wait { playback.activeFile == a }
        let plan = [item(a), item(b)]
        precondition(playback.reviews.setStatus(.keep, for: b))
        let kept = await clean([plan[1]])
        precondition(kept[0].skipped && exists(b) && !playback.canUndoTrash)
        precondition(playback.reviews.setStatus(.unreviewed, for: b))
        let cancelled = await clean(plan, cancelAt: 2)
        precondition(cancelled.count == 2 && cancelled[0].canUndo && cancelled[1].notProcessed)
        precondition(!exists(a) && exists(b) && playback.visibleFiles == [b, keeper] && playback.activeFile == b)
        playback.undoTrash()
        try await wait { !playback.fileOperation }
        precondition(!playback.canUndoTrash && playback.visibleFiles == [a, b, keeper] && exists(a))
        print("PASS Keep recheck, cancellation with receipts, explicit queue and single undo")

        let complete = await clean([item(a), item(b)])
        precondition(complete.count == 2 && complete.allSatisfy(\.canUndo) && exists(subtitle))
        precondition(playback.visibleFiles == [keeper] && playback.activeFile == keeper && playback.canUndoTrash)
        _ = try file("Clips/A.mp4", [7])
        playback.undoTrash()
        try await wait { !playback.fileOperation }
        let originalBytes = try Data(contentsOf: a)
        precondition(originalBytes == Data([7]) && exists(b) && playback.canUndoTrash && playback.undoFailed)
        precondition(playback.visibleFiles == [b, keeper] && playback.undoTitle.hasSuffix("· 1"))
        playback.openError = nil
        try fm.moveItem(at: a, to: scratch.appendingPathComponent("block.mp4"))
        playback.undoTrash()
        try await wait { !playback.fileOperation }
        precondition(playback.visibleFiles == [a, b, keeper] && !playback.canUndoTrash && exists(b))
        print("PASS partial group undo with a collision, safe retry and original queue order")

        playback.open([a, b], expandSingle: false)
        try await wait { playback.visibleFiles == [a, b] }
        let empty = await clean([item(a), item(b)])
        precondition(empty.allSatisfy(\.canUndo) && playback.queue == nil)
        playback.undoTrash()
        try await wait { !playback.fileOperation && playback.visibleFiles == [a, b] }
        precondition(playback.activeFile == a)
        let selection = await clean([item(b)])
        precondition(selection[0].canUndo && playback.visibleFiles == [a])
        playback.open([other, keeper], expandSingle: false)
        try await wait { playback.visibleFiles == [other, keeper] }
        playback.undoTrash()
        try await wait { !playback.fileOperation }
        precondition(playback.visibleFiles == [other, keeper] && exists(b))
        print("PASS empty queue, undo into the same session and undo after switching selections")

        playback.open([keeper])
        try await wait { playback.browser.root == keeper.deletingLastPathComponent() && playback.activeFile == keeper }
        let group = await clean([item(a), item(b)])
        precondition(group.allSatisfy(\.moved) && playback.activeFile == keeper)
        let incoming = try file("Clips/New.mp4")
        try await wait { playback.visibleFiles.contains(incoming) && !playback.visibleFiles.contains(a) }
        playback.undoTrash()
        try await wait { !playback.fileOperation && playback.visibleFiles.contains(a) && playback.visibleFiles.contains(b) }
        let next = try file("Clips/Next.mp4")
        try await wait { playback.visibleFiles.contains(next) }
        playback.close()
        print("PASS folder watcher resumes after cleanup and undo")
    }
}
