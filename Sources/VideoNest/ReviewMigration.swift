// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Foundation
import Darwin
import SQLite3

extension ReviewDatabase {
    /// Make a consistent snapshot, including committed WAL pages. Never touch the
    /// previous release's schema, copy sidecar files or publish a partial store.
    static func upgrade(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        var info = stat()
        guard lstat(destination.path, &info) != 0 else {
            guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.invalidStore }
            return
        }
        guard errno == ENOENT else { throw Failure.invalidStore }
        guard lstat(source.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw Failure.invalidStore
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.invalidStore }
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temp = parent.appending(path: ".review-" + UUID().uuidString + ".sqlite")
        defer { try? fm.removeItem(at: temp) }
        try open(source, writable: false) { src in
            try open(temp, writable: true, create: true) { target in
                guard let backup = sqlite3_backup_init(target, "main", src, "main") else { throw Failure.invalidStore }
                let done = sqlite3_backup_step(backup, -1)
                let closed = sqlite3_backup_finish(backup)
                guard done == SQLITE_DONE, closed == SQLITE_OK,
                      sqlite3_exec(target, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK
                else { throw Failure.invalidStore }
            }
        }
        try open(temp, writable: false) { db in
            var check: OpaquePointer?
            defer { sqlite3_finalize(check) }
            guard sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &check, nil) == SQLITE_OK,
                  sqlite3_step(check) == SQLITE_ROW, let result = sqlite3_column_text(check, 0),
                  String(cString: result) == "ok" else { throw Failure.invalidStore }
            _ = try read(ReviewStatus.self, table: "ratings", in: db)
            _ = try read(ReviewSession.self, table: "sessions", in: db)
        }
        guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw Failure.invalidStore
        }
    }

    static func importedViewIDs(in db: OpaquePointer) throws -> Set<String> {
        guard try hasImportedViews(in: db) else { return [] }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT id FROM camera_views", -1, &statement, nil) == SQLITE_OK
        else { throw Failure.invalidStore }
        var result = Set<String>()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                guard let id = sqlite3_column_text(statement, 0) else { throw Failure.invalidStore }
                result.insert("pair:" + String(cString: id))
            default: throw Failure.invalidStore
            }
        }
    }

    /// Imported bookmarks are a fallback until the first local edit. Storing
    /// them here makes the entire import a single crash-safe transaction.
    private static func hasImportedViews(in db: OpaquePointer) throws -> Bool {
        var test: OpaquePointer?
        defer { sqlite3_finalize(test) }
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='camera_views'",
                                 -1, &test, nil) == SQLITE_OK else { throw Failure.invalidStore }
        switch sqlite3_step(test) {
        case SQLITE_DONE: return false
        case SQLITE_ROW: return true
        default: throw Failure.invalidStore
        }
    }

    static func importedView(_ key: String, in db: OpaquePointer) throws -> ViewStore.Entry? {
        guard try hasImportedViews(in: db) else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT value FROM camera_views WHERE id=?", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
        else { throw Failure.invalidStore }
        let status = sqlite3_step(stmt)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw Failure.invalidStore }
        return try JSONDecoder().decode(ViewStore.Entry.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
    }
}

struct ReviewImport {
    fileprivate(set) var ratings = [String: ReviewStatus]()
    fileprivate(set) var sessions = [String: ReviewSession]()
    fileprivate(set) var views = [String: ViewStore.Entry]()
    fileprivate(set) var matched = [URL: Take]()
    private var existing = 0
    private var conflicts = 0
    private var missing = 0

    var hasChanges: Bool { !ratings.isEmpty || !sessions.isEmpty || !views.isEmpty }
    var message: String {
        """
        Import from VideoNest 3 Preview?

        New ratings: \(ratings.count)
        New folder positions: \(sessions.count)
        New sets of saved views: \(views.count) (\(views.values.reduce(0) { $0 + $1.bookmarks.count }) bookmarks)
        Already present: \(existing)
        Missing or ambiguous recordings: \(missing)
        Conflicts skipped: \(conflicts)

        For 360° recordings, only verified matches in the current selection are included. For ordinary videos, all Preview ratings and folder positions are included, even from other folders.

        Existing decisions and positions are kept. Preview data and video files remain untouched.
        """
    }

    @MainActor
    init(takes: [URL: Take], ratings current: [String: ReviewStatus], sessions history: [String: ReviewSession],
         destination: URL, preview: URL, ordinary: URL) throws {
        func equal(_ a: ReviewSession, _ b: ReviewSession) throws -> Bool {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(a) == encoder.encode(b)
        }
        func addRating(_ status: ReviewStatus, id: String) {
            if let old = current[id] ?? ratings[id] {
                if old == status { existing += 1 } else { conflicts += 1 }
            } else if status != .unreviewed { ratings[id] = status }
        }
        func addSession(_ session: ReviewSession, id: String) throws {
            if let old = history[id] ?? sessions[id] {
                if try equal(old, session) { existing += 1 } else { conflicts += 1 }
            } else { sessions[id] = session }
        }
        let previous = ordinary.appending(path: "Review.sqlite")
        let fm = FileManager.default
        if fm.fileExists(atPath: previous.path) {
            try ReviewDatabase.open(previous, writable: false) { db in
                for (id, value) in try ReviewDatabase.read(ReviewStatus.self, table: "ratings", in: db)
                    where !id.hasPrefix("pair:") { addRating(value, id: id) }
                for (id, value) in try ReviewDatabase.read(ReviewSession.self, table: "sessions", in: db)
                    where !MediaQueue.isCamera(value.file) { try addSession(value, id: id) }
            }
        }
        var grouped = [String: [Take]]()
        for take in takes.values {
            grouped[take.fingerprint, default: []].append(take)
            if let old = take.legacyFingerprint { grouped[old, default: []].append(take) }
        }
        func match(_ fingerprint: String) -> Take? {
            guard let candidates = grouped[fingerprint], candidates.count == 1, let take = candidates.first,
                  let master = take.master, takes[master] == take,
                  ReviewStore.recordingID(take, for: master) != nil else { missing += 1; return nil }
            matched[master] = take
            return take
        }
        let oldRatings = preview.appending(path: "ratings-v1.json")
        if fm.fileExists(atPath: oldRatings.path) {
            let decoded = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: oldRatings))
            let values: [String: ReviewStatus] = ["keep": .keep, "again": .again, "later": .removeLater]
            for (key, value) in decoded {
                guard let status = values[value] else { throw ReviewDatabase.Failure.invalidStore }
                if let take = match(key) { addRating(status, id: "pair:" + take.fingerprint) }
            }
        }
        let savedViews = preview.appending(path: "views-v1")
        if fm.fileExists(atPath: savedViews.path) {
            let old = ViewStore(directory: preview)
            let local = ViewStore(directory: destination, imported: {
                try ReviewStore.importedView(for: $0, directory: destination)
            })
            for file in try fm.contentsOfDirectory(at: savedViews, includingPropertiesForKeys: nil)
                where file.pathExtension == "json" && file.lastPathComponent != "remember.json" {
                let key = file.deletingPathExtension().lastPathComponent
                guard let take = match(key) else { continue }
                let value = try old.load(take, migrate: false)
                let present = try local.load(take, migrate: false)
                if value == present { existing += 1 }
                else if present != ViewStore.Entry() || views[take.fingerprint] != nil ||
                    fm.fileExists(atPath: destination.appending(path: "views-v1/\(take.fingerprint).json").path) {
                    conflicts += 1
                } else { views[take.fingerprint] = value }
            }
        }
        let resume = preview.appending(path: "resume-v1.json")
        if fm.fileExists(atPath: resume.path) {
            struct Entry: Decodable { let fingerprint: String; let frame: Int }
            let entries = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: resume))
            let store = ResumeStore(directory: preview)
            for entry in entries.values {
                guard let take = match(entry.fingerprint), let master = take.master else { continue }
                let folder = master.deletingLastPathComponent()
                guard let id = ReviewStore.identity(for: folder),
                      let info = store.match(folder: folder, takes: [take]),
                      info.frame == entry.frame else { missing += 1; continue }
                let value = ReviewSession(file: master, position: Double(entry.frame) / frameRate, sort: "Name",
                                          search: "", reviewFilter: nil, smartFilters: nil,
                                          sidebarVisible: true, reviewEnabled: true,
                                          fileIdentity: "pair:" + take.fingerprint, scope: "all", cameraFrame: entry.frame)
                try addSession(value, id: id)
            }
        }
    }
}
