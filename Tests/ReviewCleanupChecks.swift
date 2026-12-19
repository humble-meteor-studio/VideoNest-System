// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CryptoKit

@main @MainActor enum ReviewCleanupChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(["archiveSubtitles": true, "resumeFolder": false,
            PlayerPreferences.archiveFolder: "Done"], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!,
                       isDirectory: true).resolvingSymlinksInPath()
        func file(_ path: String, _ bytes: String = "fixture") throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes.utf8).write(to: url, options: .withoutOverwriting)
            return url
        }
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func hash(_ url: URL) -> SHA256.Digest { SHA256.hash(data: try! Data(contentsOf: url)) }
        func plan(_ url: URL) throws -> ReviewCleanup.Candidate {
            try .init(url, identity: ReviewStore.identity(for: url)!, archiveName: "Done",
                      includeSRT: true, protection: .init())
        }
        func journal() throws -> CleanupJournal { try CleanupJournal(directory: root) }
        func latest(_ source: URL) -> CleanupReceipt {
            try! journal().history().first { $0.source == source }!
        }
        var removed = Set<URL>()
        func restore(_ rows: [CleanupReceipt]) throws {
            try journal().restore(Set(rows.map(\.id)), removing: &removed)
        }
        func run(_ items: [ReviewCleanup.Candidate], exclude: URL? = nil) async -> Set<URL> {
            let result = await ReviewCleanup.perform(items, trash: false, directory: root,
                                                    approved: { $0.id != exclude }, progress: { _ in })
            precondition(result.error == nil, result.error ?? "")
            return result.removed
        }
        let a = try file("Clips/A.mp4"), b = try file("Clips/B.mp4"), c = try file("Clips/C.mp4")
        let s = try file("Clips/A.en.srt", "subtitle")
        let selected = try [plan(a), plan(b)]
        let before = [a,b,c,s].map(hash)
        let extra = try file("Clips/Incoming.mov")
        let moved = await run(selected)
        precondition(moved == [a,b] && exists(c) && exists(extra) && !exists(s))
        let rows = try journal().history()
        precondition(rows.count == 3 && rows.allSatisfy { $0.state == .moved })
        try restore([latest(a)])
        precondition(exists(a) && !exists(b) && !exists(s))
        try restore(rows)
        precondition(before == [a,b,c,s].map(hash))
        print("PASS subset, new and unselected files untouched, subtitle, reopen, individual + batch restore, SHA-256")

        let item = try plan(a)
        var row = CleanupReceipt(batch: UUID(), date: Date(), source: a, expected: item.video.selection, folder: item.folder)
        row.state = .pending
        row.destinationFolder = item.existing
        try journal().save([row], new: true)
        precondition(latest(a).state == .queued && exists(a))
        let move = try MediaMove.archive(a, subtitles: [], into: item.folder)
        precondition(latest(a).state == .moved && !exists(a))
        let conflict = try file("Clips/A.mp4", "different")
        let different = hash(conflict)
        try restore([row])
        precondition(hash(a) == different && exists(move.destination))
        try fm.moveItem(at: conflict, to: root.appendingPathComponent("Conflict.mp4"))
        let old = root.appendingPathComponent("Offline")
        try fm.moveItem(at: item.folder, to: old)
        precondition(latest(a).restoreIssue != nil && !exists(a))
        try fm.moveItem(at: old, to: item.folder)
        try restore([row])
        precondition(hash(a) == before[0])
        print("PASS pre/post rename interruptions, no auto-restore, collision and unavailable directory")

        let changed = try plan(a), subtitleChanged = try plan(b)
        try Data("changed".utf8).write(to: a)
        _ = try file("Clips/B.srt")
        let skipped = await run([changed, subtitleChanged, try plan(c)], exclude: c)
        precondition(skipped.isEmpty && [a,b,c].allSatisfy { latest($0).state == .skipped })
        let d = try file("Clips/D.mov")
        let linked = try plan(d)
        try fm.linkItem(at: d, to: root.appendingPathComponent("Hard.mov"))
        let e = try file("Clips/E.mov")
        let name = try file("Clips/Done/E.mov", "conflict")
        let untouched = hash(name)
        let blocked = await run([linked, try plan(e)])
        precondition(blocked.isEmpty && exists(d) && exists(e) && untouched == hash(name))
        let group = try file("Clips/G.insv")
        precondition((try? plan(group)) == nil)
        print("PASS changed source, new subtitle, changed rating, hard link, occupied destination and grouped camera")

        let f = try file("Clips/F.mp4")
        _ = await run([try plan(f)])
        let changedArchive = latest(f)
        try Data("replacement".utf8).write(to: changedArchive.destination!)
        try restore([changedArchive])
        precondition(!exists(f) && latest(f).restoreIssue != nil)
        // No real Trash access. Model a successful receipt whose destination disappeared.
        let g = try file("Clips/G.mp4")
        var gone = CleanupReceipt(batch: UUID(), date: Date(), source: g, expected: try MediaSelection(g), folder: nil)
        let mock = try MediaMove.archive(g, subtitles: [], into: item.folder)
        try gone.recordMove(to: mock.destination)
        try journal().save([gone], new: true)
        try fm.moveItem(at: mock.destination, to: root.appendingPathComponent("Elsewhere"))
        try restore([gone])
        precondition(!exists(g) && latest(g).restoreIssue?.contains("Emptied Trash") == true)
        try journal().clear()
        let empty = try journal().history()
        precondition(empty.isEmpty && exists(c))
        print("PASS changed destination, simulated missing Trash item and clearing history only")

        let first = try file("Review/First.mov"), second = try file("Review/Second.mov")
        let kept = try file("Review/Kept.mov")
        let playback = Playback()
        playback.player.isMuted = true
        playback.open([first,second,kept], expandSingle: false)
        for _ in 0..<300 where playback.visibleFiles.count != 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(playback.visibleVideoCount == 3)
        precondition(playback.reviews.setStatus(.removeLater, for: first))
        precondition(playback.reviews.setStatus(.removeLater, for: second))
        precondition(playback.reviews.setStatus(.keep, for: kept))
        var preview = try await ReviewCleanup.preview(playback)
        precondition(preview.totals[.removeLater]?.count == 2 && preview.totals[.keep]?.bytes == 7)
        precondition((try? preview.selection([first,kept])) == nil)
        let frozen = try preview.selection([first,second])
        preview.totals[.removeLater]?.count += 1
        precondition((try? preview.selection([first])) == nil)
        print("PASS visible list, totals by rating and rejection of mismatched counts or unexpected selections")

        let work = Task {
            await ReviewCleanup.perform(frozen, trash: false, directory: root, approved: {
                playback.reviews.duplicateRating($0.identity) == .removeLater
            }, progress: { message in
                if message.contains("Checking 2") { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let stopped = await work.value
        let one = frozen[0].id, two = frozen[1].id
        precondition(stopped.removed == [one] && exists(kept) && exists(two))
        precondition(latest(one).state == .moved && latest(two).state == .queued)
        try restore([latest(one),latest(two)])
        precondition(exists(one) && exists(two))
        playback.close()
        print("PASS cancellation between videos, remaining and moved counts after reopening")

        let duplicate = (DuplicateFile(first)!, DuplicateFile(kept)!, true)
        let report = await DuplicateCleanup.perform([duplicate], archiveFolder: "Done",
                                                     isKept: { _ in false }, progress: { _ in })
        precondition(report.moves.count == 1 && exists(kept) && latest(first).duplicate)
        try restore([latest(first)])
        precondition(exists(first) && hash(first) == hash(kept))
        print("PASS Duplicate Review history and restore with a verified keeper")
    }
}
