// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Keep the isolated storage test independent of the playback engine and GUI.
enum SystemStorage { static let folder = "VideoNest Review Test" }
enum PlaybackError: Error { case noMedia }

@main @MainActor enum ReviewStorage {
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("media", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let a = folder.appendingPathComponent("a.mov")
        let b = folder.appendingPathComponent("b.mov")
        let c = folder.appendingPathComponent("c.mov")
        let audio = folder.appendingPathComponent("sound.mp3")
        try Data([1]).write(to: a)
        try Data([2]).write(to: audio)
        let original = ReviewStore(directory: root)
        await original.prepare([a, audio])
        let id = original.cachedID(for: a)!
        precondition(original.currentIDs == [id] && original.setStatus(.keep, for: a))
        let session = ReviewSession(file: a, position: 23, sort: "Name", search: "a", reviewFilter: .again,
                                    smartFilters: nil, sidebarVisible: true, reviewEnabled: true,
                                    scope: "again", recursive: true, finished: false, samples: true,
                                    skippedIDs: [id], lastRatedID: id, knownIDs: original.currentIDs,
                                    includeArchive: true, passIDs: [id])
        original.save(session, for: folder)
        original.flush()
        precondition(original.storageError == nil)
        let json = #"{"file":"file:///tmp/old.mp4","position":42,"sort":"Name","search":"","sidebarVisible":true}"#
        let legacy = try JSONDecoder().decode(ReviewSession.self, from: Data(json.utf8))
        precondition(legacy.scope == nil && legacy.position == 42 && legacy.reviewEnabled == nil)

        try fm.moveItem(at: a, to: b)
        try Data([1]).write(to: a)
        let store = ReviewStore(directory: root)
        let saved = store.session(for: folder)!
        precondition(saved.position == 23 && saved.scope == "again" && saved.samples == true && saved.finished == false)
        precondition(saved.fileIdentity == id && saved.knownIDs == [id] && saved.lastRatedID == id)
        precondition(saved.skippedIDs == [id] && saved.passIDs == [id])
        precondition(saved.recursive == true && saved.includeArchive == true)
        await store.prepare([audio, a, b])
        precondition(store.restoredFile(saved, in: [a, b]) == b)
        precondition(store.status(for: b) == .keep && store.status(for: a) == .unreviewed)
        precondition(store.resolve(id, preferred: a, in: [a, b]) == b)
        precondition(!store.setStatus(.again, for: a, expectedID: id))
        precondition(store.setStatus(.again, for: b, expectedID: id))
        print("PASS legacy history, session round trip, ratings follow renames and reject stale edits")

        try fm.linkItem(at: b, to: c)
        let fresh = ReviewStore.scanIdentities([a, b, c, audio], reusing: store.cachedIdentities, refreshing: [c])
        precondition(store.updateIdentities(fresh) == [c] && store.currentIDs.count == 2)
        precondition(store.resolve(id, preferred: a, in: [a, b, c]) == nil)
        try fm.removeItem(at: b)
        precondition(store.updateIdentities(ReviewStore.scanIdentities([a, c, audio])) == [b])
        precondition(store.currentIDs.contains(id) && store.status(for: c) == .again)
        try Data([3]).write(to: c, options: .atomic)
        precondition(store.updateIdentities(ReviewStore.scanIdentities([a, c, audio])) == [c])
        precondition(!store.currentIDs.contains(id) && store.status(for: c) == .unreviewed)
        print("PASS ambiguous undo refused, hard links and same-path replacement")

        precondition(store.setStatus(.keep, for: a) && store.clearHistory())
        store.flush()
        let reopened = ReviewStore(directory: root)
        await reopened.prepare([a])
        precondition(reopened.session(for: folder) == nil && reopened.status(for: a) == .keep)
        let database = root.appendingPathComponent("Review.sqlite")
        try fm.removeItem(at: database)
        precondition(reopened.setStatus(.again, for: a))
        reopened.flush()
        precondition(reopened.storageError != nil && reopened.status(for: a) == .keep)
        precondition(!fm.fileExists(atPath: database.path))
        print("PASS clearing history preserves ratings, lost database rolls back without recreation")
        if CommandLine.arguments.contains("--benchmark") { try benchmark(folder) }
    }

    // Metadata only. File creation and cleanup are outside the measured sections.
    private static func benchmark(_ folder: URL) throws {
        let paths = (1...10_000).map { folder.appendingPathComponent("clip_\($0).mp4") }
        for file in paths { try Data().write(to: file) }
        let store = ReviewStore(directory: folder)
        var snapshot: [URL: String] = [:]
        let clock = ContinuousClock()
        let initial = clock.measure { snapshot = ReviewStore.scanIdentities(paths) }
        let indexing = clock.measure { precondition(store.updateIdentities(snapshot).count == paths.count) }
        var progress = ReviewProgress()
        let rebuild = clock.measure { progress.rebuild(paths, store: store) }
        var visible = VisibleMedia(files: paths, query: "", includes: { _ in true })
        let decisions = clock.measure {
            for i in 0..<1_000 {
                precondition(progress.record(snapshot[paths[i]]!, from: .unreviewed, to: .keep) == 1)
                visible.updateVideo(paths[i], index: i, included: false)
                precondition(visible.neighbor(of: i, direction: 1) == paths[i+1])
            }
        }
        precondition(progress.totals[.keep] == 1_000 && progress.totals[.unreviewed] == 9_000)
        precondition(visible.videoCount == 9_000 && visible.position(of: 1000) == 1)
        print("PASS 10,000 rows. Rebuild \(rebuild), 1,000 in-memory ratings and filtered removals \(decisions)")
        let replaced = paths[5055]
        try Data([1]).write(to: replaced, options: .atomic)
        let refreshed = clock.measure {
            snapshot = ReviewStore.scanIdentities(paths, reusing: store.cachedIdentities, refreshing: [replaced])
        }
        let apply = clock.measure { precondition(store.updateIdentities(snapshot) == [replaced]) }
        precondition(store.currentIDs.count == paths.count)
        print("PASS 10,000 empty files. Scan \(initial), apply \(indexing), one replacement scan \(refreshed), apply \(apply)")
    }
}
