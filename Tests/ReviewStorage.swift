// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SQLite3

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
        try upgrade(root)
        if let source = ProcessInfo.processInfo.environment["VIDEONEST_CAMERA_FIXTURE"] {
            try await recordings(root, fixture: URL(fileURLWithPath: source))
        }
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

extension ReviewStorage {
    static func upgrade(_ root: URL) throws {
        let old = root.appending(path: "2.2")
        let current = root.appending(path: "3.0")
        let first = ReviewStore(directory: old)
        let file = root.appending(path: "a.mov")
        try Data([7]).write(to: file)
        precondition(first.setStatus(.again, for: file))
        first.save(ReviewSession(file: file, position: 9, sort: "Name", search: "", reviewFilter: nil,
                                 smartFilters: nil, sidebarVisible: true), for: root)
        first.flush()
        let previous = old.appending(path: "Review.sqlite")
        let snapshot = try Data(contentsOf: previous)
        let newer = ReviewStore(directory: current, upgradeFrom: previous)
        newer.updateIdentities(ReviewStore.scanIdentities([file]))
        precondition(newer.status(for: file) == .again && newer.session(for: root)?.position == 9)
        precondition(newer.setStatus(.keep, for: file))
        newer.flush()
        let reopened = ReviewStore(directory: current, upgradeFrom: previous)
        reopened.updateIdentities(ReviewStore.scanIdentities([file]))
        precondition(reopened.status(for: file) == .keep)
        let restored = ReviewStore(directory: old)
        restored.updateIdentities(ReviewStore.scanIdentities([file]))
        let now = try Data(contentsOf: previous)
        precondition(restored.status(for: file) == .again && now == snapshot)
        let damaged = root.appending(path: "damaged")
        try Data([3,5,7]).write(to: damaged)
        let partial = root.appending(path: "partial")
        precondition(ReviewStore(directory: partial, upgradeFrom: damaged).storageError != nil)
        precondition(!FileManager.default.fileExists(atPath: partial.appending(path: "Review.sqlite").path))
        let retry = ReviewStore(directory: partial, upgradeFrom: previous)
        precondition(retry.storageError == nil && retry.session(for: root)?.position == 9)
        print("PASS SQLite upgrade, legacy data remains byte-identical, failed upgrade and safe retry")
    }

    static func recordings(_ root: URL, fixture: URL) async throws {
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appending(path: "recording-" + UUID().uuidString, directoryHint: .isDirectory)
        let legacy = root.appending(path: "preview")
        let ordinary = root.appending(path: "preview-ordinary")
        let target = root.appending(path: "integrated")
        let store = ReviewStore(directory: target)
        let candidates = try await TakeScan.scan(fixture.deletingLastPathComponent())
        guard let chosen = candidates.first(where: { $0.members.contains(fixture) && $0.members.count == 3 }) else {
            preconditionFailure("Provide one member of a verified three-file recording")
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        for file in chosen.members { try fm.copyItem(at: file, to: folder.appending(path: file.lastPathComponent)) }
        let take = try await TakeScan.scan(folder).first!
        let master = take.master!
        precondition(take.reviewable && take.fingerprint != chosen.fingerprint)
        try checkLegacyKeys(in: root.appending(path: "rc1"), folder: folder, take: take)
        await store.prepare([master], takes: [master: take])
        let preview = ReviewStore(directory: ordinary)
        let clip = root.appending(path: "a.mov")
        precondition(preview.setStatus(.again, for: clip))
        preview.flush()
        try ResumeStore(directory: legacy).save(folder: folder, take: take, frame: 2)
        let legacyID = take.legacyFingerprint!
        try JSONEncoder().encode([legacyID: "later"]).write(to: legacy.appending(path: "ratings-v1.json"))
        let oldResume = legacy.appending(path: "resume-v1.json")
        let updatedResume = try String(contentsOf: oldResume, encoding: .utf8)
            .replacingOccurrences(of: take.fingerprint, with: legacyID)
        let foreign = String(repeating: "a", count: 64)
        let sameRecording = updatedResume.replacingOccurrences(of: PreviewPositions.key(folder)!, with: foreign)
        try Data(sameRecording.utf8).write(to: oldResume)
        let wrongFolder = try store.previewImport(takes: [master: take], preview: legacy, ordinary: ordinary)
        precondition(wrongFolder.sessions.isEmpty)
        try Data(updatedResume.utf8).write(to: oldResume)
        let pose = ViewPose(Direction(), mode: .single)
        let mark = ViewBookmark(id: UUID(), frame: 1, view: pose)
        try ViewStore(directory: legacy).update(take) { $0.bookmarks = [mark] }
        let futurePath = legacy.appending(path: "views-v1/" + take.fingerprint + ".json")
        try fm.moveItem(at: futurePath, to: legacy.appending(path: "views-v1/" + legacyID + ".json"))
        try Data([1]).write(to: legacy.appending(path: "pending-move.txt"))
        let plan = try store.previewImport(takes: [master: take], preview: legacy, ordinary: ordinary)
        precondition(plan.hasChanges && plan.message.contains("even from other folders"))
        // Simulate a failed write after inserting ratings. The new decisions,
        // positions and views must commit atomically or be absent together.
        let database = target.appending(path: "Review.sqlite")
        precondition(store.clearHistory())
        store.flush()
        try ReviewDatabase.open(database, writable: true) { db in
            let sql = "CREATE TRIGGER interrupt BEFORE INSERT ON sessions BEGIN SELECT RAISE(ABORT,'interrupted'); END"
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        do {
            try store.applyImport(plan)
            preconditionFailure("An interrupted import committed changes")
        } catch { }
        let unchanged = ReviewStore(directory: target)
        unchanged.bind([master: take])
        let bookmark = try ReviewStore.importedView(for: take, directory: target)
        precondition(unchanged.status(for: master) == .unreviewed && unchanged.session(for: folder) == nil && bookmark == nil)
        try ReviewDatabase.open(database, writable: true) { db in
            precondition(sqlite3_exec(db, "DROP TRIGGER interrupt", nil, nil, nil) == SQLITE_OK)
        }
        try store.applyImport(plan)
        let next = ReviewStore(directory: target)
        await next.prepare([master, clip], takes: [master: take])
        precondition(next.status(for: master) == .removeLater && next.status(for: clip) == .again)
        precondition(next.session(for: folder)?.cameraFrame == 2)
        let imported = try ReviewStore.importedView(for: take, directory: target)
        precondition(imported?.bookmarks == [mark])
        let again = try next.previewImport(takes: [master: take], preview: legacy, ordinary: ordinary)
        precondition(!again.hasChanges && !fm.fileExists(atPath: futurePath.path))
        precondition(next.setStatus(.keep, for: clip))
        let conflict = try next.previewImport(takes: [master: take], preview: legacy, ordinary: ordinary)
        precondition(!conflict.hasChanges && next.status(for: clip) == .keep)
        precondition((try? Data(contentsOf: oldResume)) == Data(updatedResume.utf8))
        print("PASS Preview positions stay read-only and reject wrong folders")
        print("PASS failed import rolled back all tables, existing rating conflict preserved")
        let blocked = RecordingMoves(directory: target, legacy: legacy)
        precondition(blocked.pending == nil)
        precondition((try? blocked.prepare(take, trash: false, archiveName: "archive")) == nil)
        print("PASS combined import, bookmark + position + rating, repeat import, unresolved preview move blocked")
        let moves = RecordingMoves(directory: target, legacy: nil)
        let request = try moves.prepare(take, trash: false, archiveName: "archive")
        let receipt = try await moves.perform(request)
        let back = try await moves.undo(receipt)
        precondition(back.fingerprint == take.fingerprint && TakeScan.stillCurrent(back))
        next.bind([:])
        precondition(next.cachedID(for: master) == nil)
        next.bind([master: back])
        precondition(next.status(for: master) == .removeLater && moves.pending == nil)
        let proxy = take.members.last!
        try fm.moveItem(at: proxy, to: root.appending(path: "held"))
        let pair = try await TakeScan.scan(folder).first!
        precondition(pair.members.count == 2 && pair.fingerprint == take.fingerprint)
        let stale = try moves.prepare(pair, trash: false, archiveName: "archive")
        try fm.moveItem(at: root.appending(path: "held"), to: proxy)
        do {
            _ = try await moves.perform(stale)
            preconditionFailure("Moved after a new LRV arrived")
        } catch { }
        try fm.removeItem(at: proxy)
        let pair2 = try await TakeScan.scan(folder).first!
        let archived = try await moves.perform(moves.prepare(pair2, trash: false, archiveName: "archive"))
        let restored = try await moves.undo(archived)
        next.bind([master: restored])
        precondition(next.setStatus(.keep, for: master))
        let views = ViewStore(directory: target)
        let before = try views.update(restored) {
            $0.bookmarks = [ViewBookmark(id: UUID(), frame: 3, view: pose, motionEnabled: true)]
        }
        let reloaded = try views.load(restored)
        precondition(reloaded == before && reloaded.bookmarks.first?.motionEnabled == true)
        let savedFile = target.appending(path: "views-v1/" + restored.fingerprint + ".json")
        let bytes = try Data(contentsOf: savedFile)
        let swap = restored.members[1]
        let away = folder.appending(path: "old-lens")
        try fm.moveItem(at: swap, to: away)
        try fm.copyItem(at: away, to: swap)
        precondition((try? views.update(restored) { $0.bookmarks.removeAll() }) == nil)
        let preserved = try Data(contentsOf: savedFile)
        precondition(bytes == preserved)
        print("PASS motion-enabled bookmark round trip and replaced lens refuses edits")
        try fm.removeItem(at: restored.members[1])
        precondition(!next.setStatus(.removeLater, for: master))
        next.flush()
        print("PASS two and three member archive + undo, late LRV, missing lens refuses rating")
    }
}

extension ReviewStorage {
    static func checkLegacyKeys(in base: URL, folder: URL, take: Take) throws {
        guard let old = take.legacyFingerprint, let master = take.master,
              let folderID = ReviewStore.identity(for: folder) else {
            preconditionFailure("Use the local APFS test directory")
        }
        let oldKey = "pair:" + old, id = "pair:" + take.fingerprint
        let session = ReviewSession(file: master, position: 0.1, sort: "Name", search: "", reviewFilter: nil,
                                    smartFilters: nil, sidebarVisible: true, fileIdentity: oldKey,
                                    skippedIDs: [oldKey], lastRatedID: oldKey, knownIDs: [oldKey],
                                    passIDs: [oldKey], cameraFrame: 3)
        let data = ViewStore.Entry(bookmarks: [ViewBookmark(id: UUID(), frame: 3,
                                                      view: ViewPose(Direction(), mode: .single))])
        let views = base.appending(path: "views-v1")
        let fm = FileManager.default
        try fm.createDirectory(at: views, withIntermediateDirectories: true)
        let viewFile = views.appending(path: old + ".json")
        let encoder = JSONEncoder()
        try encoder.encode(data).write(to: viewFile)
        let dbFile = base.appending(path: "Review.sqlite")
        try ReviewDatabase.open(dbFile, writable: true, create: true) { db in
            try ReviewDatabase.write(encoder.encode(ReviewStatus.keep), key: oldKey, table: "ratings", in: db)
            try ReviewDatabase.write(encoder.encode(session), key: folderID, table: "sessions", in: db)
            precondition(sqlite3_exec(db, "CREATE TABLE camera_views (id TEXT PRIMARY KEY, value BLOB NOT NULL)", nil, nil, nil) == SQLITE_OK)
            try ReviewDatabase.write(encoder.encode(data), key: old, table: "camera_views", in: db)
        }
        try ReviewDatabase.open(dbFile, writable: true) { db in
            let sql = "CREATE TRIGGER stop_keys BEFORE INSERT ON sessions BEGIN SELECT RAISE(ABORT,'interrupted'); END"
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let aborted = ReviewStore(directory: base)
        aborted.bind([master: take])
        precondition(aborted.storageError != nil)
        try ReviewDatabase.open(dbFile, writable: true) { db in
            let ratings = try ReviewDatabase.read(ReviewStatus.self, table: "ratings", in: db)
            let keys = try ReviewDatabase.importedViewIDs(in: db)
            precondition(ratings == [oldKey: .keep] && keys == [oldKey])
            precondition(sqlite3_exec(db, "DROP TRIGGER stop_keys", nil, nil, nil) == SQLITE_OK)
        }
        print("PASS interrupted key migration preserves previous ratings and imported views")
        let store = ReviewStore(directory: base)
        store.bind([master: take])
        precondition(store.storageError == nil && oldKey != id)
        try fm.removeItem(at: viewFile)
        var remounted = take
        remounted.legacyFingerprint = String(repeating: "f", count: 64)
        let reopened = ReviewStore(directory: base)
        reopened.bind([master: remounted])
        let session2 = reopened.session(for: folder)!
        precondition(session2.skippedIDs == [id] && session2.knownIDs == [id] && session2.passIDs == [id])
        precondition(session2.lastRatedID == id && session2.fileIdentity == id && session2.cameraFrame == 3)
        precondition(reopened.status(for: master) == .keep && reopened.restoredFile(session2, in: [master]) == master)
        let view = try ViewStore(directory: base).load(remounted)
        let imported = try ReviewStore.importedView(for: remounted, directory: base)
        precondition(view == data && imported == data)
        precondition(reopened.setStatus(.unreviewed, for: master))
        reopened.flush()
        let final = ReviewStore(directory: base)
        final.bind([master: take])
        precondition(final.status(for: master) == .unreviewed)
        print("PASS old keys migrate once, ratings, positions, review sets and views survive a changed legacy key")
    }
}
