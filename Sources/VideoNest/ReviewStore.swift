// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import SQLite3
import os

enum ReviewStatus: String, Codable, CaseIterable, Sendable {
    case unreviewed = "Unreviewed"
    case keep = "Keep"
    case again = "Review Again"
    case removeLater = "Remove Later"
}

struct ReviewSession: Codable, Sendable {
    let file: URL
    let position: Double
    let sort: String
    let search: String
    let reviewFilter: ReviewStatus?
    let smartFilters: Data?
    let sidebarVisible: Bool
    var reviewEnabled: Bool? = nil
    var fileIdentity: String? = nil
    // Additive fields let existing folder history open without migrating ratings.
    var scope: String? = nil
    var recursive: Bool? = nil
    var finished: Bool? = nil
    var samples: Bool? = nil
    var skippedIDs: Set<String>? = nil
    var lastRatedID: String? = nil
    var knownIDs: Set<String>? = nil
    var includeArchive: Bool? = nil
    var passIDs: Set<String>? = nil
    var remaining: Int? = nil
}

@MainActor
final class ReviewStore {
    private let database: URL
    private let writer = DispatchQueue(label: "VideoNest.review.writer", qos: .utility)
    private var ratings: [String: ReviewStatus] = [:]
    private var sessions: [String: ReviewSession] = [:]
    private var identities: [URL: String] = [:]
    var cachedIdentities: [URL: String] { identities }
    private var videoReferences: [String: Int] = [:]
    private(set) var currentIDs: Set<String> = []
    private var preparationID = UUID()
    private(set) var storageError: String?
    private struct PendingWrite {
        let rollback: (ReviewStore) -> Void
        let didCommit: (() -> Void)?
    }
    private var pending: [PendingWrite] = []
    private var clearingHistory = false
    // The writer never holds this lock across file I/O. Only the main actor
    // touches the optimistic edits and the callbacks associated with them.
    private let progress = OSAllocatedUnfairLock(initialState: (committed: 0, failed: false, databaseID: String?.none))
    var onRollback: (() -> Void)?
    var onError: ((String) -> Void)? {
        didSet { if let storageError { onError?(storageError) } }
    }

    init(directory: URL? = nil) {
        let regression = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]
        let base = directory ?? regression.map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appendingPathComponent(SystemStorage.folder, isDirectory: true)
        database = base.appendingPathComponent("Review.sqlite")
        guard FileManager.default.fileExists(atPath: database.path) else { return }
        do {
            guard let id = Self.identity(for: database) else { throw ReviewDatabase.Failure.invalidStore }
            progress.withLock { $0.databaseID = id }
            try ReviewDatabase.open(database, writable: false) { db in
                ratings = try ReviewDatabase.read(ReviewStatus.self, table: "ratings", in: db)
                sessions = try ReviewDatabase.read(ReviewSession.self, table: "sessions", in: db)
            }
        } catch {
            // Never replace an unsupported or damaged database with an empty snapshot.
            storageError = "Saved reviews could not be opened. Review data is read-only for this session. Existing data was left untouched."
        }
    }

    // One volume lookup per device. The birth time distinguishes reused inodes.
    nonisolated private static func identity(for url: URL, volumes: inout [dev_t: String]) -> String? {
        var info = stat()
        guard url.isFileURL, url.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0 else { return nil }
        if volumes[info.st_dev] == nil {
            let uuid = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            volumes[info.st_dev] = uuid ?? "device-\(info.st_dev)"
        }
        let birth = info.st_birthtimespec
        return "\(volumes[info.st_dev]!)|\(info.st_ino)|\(birth.tv_sec)|\(birth.tv_nsec)"
    }

    nonisolated static func identity(for url: URL) -> String? {
        var volumes: [dev_t: String] = [:]
        return identity(for: url, volumes: &volumes)
    }

    // A name alone cannot identify a file. Unless the caller knows which
    // paths changed, inspect every path, including those still in the listing.
    nonisolated static func scanIdentities(_ files: [URL]) -> [URL: String] {
        scanIdentities(files, reusing: [:], refreshing: [])
    }

    nonisolated static func scanIdentities(_ files: [URL], reusing known: [URL: String],
                                           refreshing changed: Set<URL>) -> [URL: String] {
        var volumes: [dev_t: String] = [:]
        var result = [URL: String](minimumCapacity: files.count)
        for file in files {
            if Task.isCancelled { break }
            if !changed.contains(file), let id = known[file] {
                result[file] = id
            } else {
                result[file] = identity(for: file, volumes: &volumes)
            }
        }
        return result
    }

    func prepare(_ files: [URL]) async {
        let id = UUID()
        preparationID = id
        let job = Task.detached(priority: .utility) { Self.scanIdentities(files) }
        let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if preparationID == id, !Task.isCancelled { updateIdentities(result) }
    }

    private func trackVideo(_ file: URL, from old: String?, to new: String?) {
        guard old != new, !MediaQueue.isAudio(file) else { return }
        // Hard links share a rating. Keep an ID until its last path leaves.
        if let old, let count = videoReferences[old] {
            if count > 1 { videoReferences[old] = count - 1 }
            else {
                videoReferences[old] = nil
                currentIDs.remove(old)
            }
        }
        if let new {
            videoReferences[new, default: 0] += 1
            currentIDs.insert(new)
        }
    }

    @discardableResult
    func updateIdentities(_ fresh: [URL: String]) -> Set<URL> {
        preparationID = UUID()
        var changed = Set<URL>()
        var additions = 0
        for (file, id) in fresh {
            let old = identities[file]
            guard old != id else { continue }
            if old == nil { additions += 1 }
            trackVideo(file, from: old, to: id)
            changed.insert(file)
        }
        // Unchanged folders, replacements and imports need only one pass.
        if identities.count + additions > fresh.count {
            for (file, old) in identities where fresh[file] == nil {
                trackVideo(file, from: old, to: nil)
                changed.insert(file)
            }
        }
        if !changed.isEmpty { identities = fresh }
        return changed
    }

    func cachedID(for file: URL) -> String? { identities[file] }

    // Undo must not change a replacement file. If the original name has gone,
    // follow only an unambiguous link to the same identity in the active queue.
    func resolve(_ id: String, preferred: URL, in files: [URL]) -> URL? {
        if Self.identity(for: preferred) == id { return preferred }
        var match: URL?
        for file in files where identities[file] == id && file != preferred {
            guard Self.identity(for: file) == id else { continue }
            guard match == nil else { return nil }
            match = file
        }
        return match
    }

    func status(for url: URL) -> ReviewStatus {
        identities[url].flatMap { ratings[$0] } ?? .unreviewed
    }

    @discardableResult
    func setStatus(_ status: ReviewStatus, for url: URL, expectedID: String? = nil) -> Bool {
        if let storageError { onError?(storageError); return false }
        guard let id = Self.identity(for: url) else {
            onError?("The file is unavailable. Its review was not changed.")
            return false
        }
        if let expected = expectedID ?? identities[url], id != expected {
            onError?("The file changed. Its review was not changed.")
            return false
        }
        // An undo from an earlier folder must not add files to this session.
        let cached = identities[url]
        if cached != id && (expectedID == nil || cached != nil) {
            trackVideo(url, from: cached, to: id)
            identities[url] = id
        }
        let previous = ratings[id]
        ratings[id] = status == .unreviewed ? nil : status
        write("ratings", key: id, value: ratings[id]) { $0.ratings[id] = previous }
        return true
    }

    func save(_ session: ReviewSession, for folder: URL) {
        guard storageError == nil, !clearingHistory, let key = Self.identity(for: folder),
              session.position.isFinite, session.position >= 0 else { return }
        var copy = session
        copy.fileIdentity = session.fileIdentity ?? identities[session.file] ?? Self.identity(for: session.file)
        guard copy.fileIdentity != nil || session.finished == true else { return }
        let previous = sessions[key]
        sessions[key] = copy
        write("sessions", key: key, value: copy) { $0.sessions[key] = previous }
    }

    func session(for folder: URL) -> ReviewSession? {
        Self.identity(for: folder).flatMap { sessions[$0] }
    }

    func restoredFile(_ session: ReviewSession, in files: [URL]) -> URL? {
        guard let id = session.fileIdentity else { return nil }
        if identities[session.file] == id, files.contains(session.file) { return session.file }
        return files.first { identities[$0] == id }
    }

    @discardableResult
    func clearHistory(didCommit: (() -> Void)? = nil) -> Bool {
        if let storageError { onError?(storageError); return false }
        guard !clearingHistory else { return false }
        clearingHistory = true
        let previous = sessions
        sessions.removeAll()
        write("sessions", key: nil, value: Optional<ReviewSession>.none, didCommit: { [weak self] in
            self?.clearingHistory = false
            didCommit?()
        }) { $0.sessions = previous }
        return true
    }

    @discardableResult
    func clearRatings() -> Bool {
        if let storageError { onError?(storageError); return false }
        let previous = ratings
        ratings.removeAll()
        write("ratings", key: nil, value: Optional<ReviewStatus>.none) { $0.ratings = previous }
        return true
    }

    func flush() {
        writer.sync {}
        finishWrites()
    }

    private func finishWrites() {
        let (committed, failed) = progress.withLock { state in
            defer { state.committed = 0 }
            return (state.committed, state.failed)
        }
        let callbacks = pending.prefix(committed).compactMap(\.didCommit)
        pending.removeFirst(committed)
        // The queue stops at the first failure. Reversing the entire unsaved
        // suffix also handles repeated edits to a single key and bulk clears.
        if failed, storageError == nil {
            for change in pending.reversed() { change.rollback(self) }
            pending.removeAll()
            clearingHistory = false
            storageError = "Review data could not be saved. Unsaved changes were reverted. Reviews are read-only until you reopen VideoNest. Check free space and folder permissions."
            onRollback?()
            if let storageError { onError?(storageError) }
        }
        for callback in callbacks { callback() }
    }

    private func write<T: Encodable & Sendable>(_ table: String, key: String?, value: T?,
                                                didCommit: (() -> Void)? = nil,
                                                rollback: @escaping (ReviewStore) -> Void) {
        pending.append(PendingWrite(rollback: rollback, didCommit: didCommit))
        writer.async { [database, progress, weak self] in
            let state = progress.withLock { $0 }
            guard !state.failed else { return }
            do {
                // A disconnected or replaced store must not become a fresh,
                // empty database at the old path.
                if let id = state.databaseID, Self.identity(for: database) != id {
                    throw ReviewDatabase.Failure.invalidStore
                }
                try ReviewDatabase.open(database, writable: true, create: state.databaseID == nil) { db in
                    guard let id = Self.identity(for: database) else { throw ReviewDatabase.Failure.invalidStore }
                    guard state.databaseID == nil || state.databaseID == id else { throw ReviewDatabase.Failure.invalidStore }
                    let encoded = try value.map { try JSONEncoder().encode($0) }
                    try ReviewDatabase.write(encoded, key: key, table: table, in: db)
                    progress.withLock { $0.databaseID = id; $0.committed += 1 }
                }
            } catch {
                progress.withLock { $0.failed = true }
            }
            Task { @MainActor [weak self] in self?.finishWrites() }
        }
    }
}

private enum ReviewDatabase {
    enum Failure: Error { case invalidStore }

    static func open(_ url: URL, writable: Bool, create: Bool = false, operation: (OpaquePointer) throws -> Void) throws {
        var reservation: Int32 = -1
        defer { if reservation >= 0 { Darwin.close(reservation) } }
        if create {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // SQLite's CREATE also opens existing databases. Never apply a
            // first edit or clear to a store restored since the initial read.
            reservation = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard reservation >= 0 else { throw Failure.invalidStore }
        }
        var handle: OpaquePointer?
        let flags = writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        defer { sqlite3_close(handle) }
        guard code == SQLITE_OK, let db = handle else { throw Failure.invalidStore }
        if create {
            var reserved = stat(), current = stat()
            guard fstat(reservation, &reserved) == 0, lstat(url.path, &current) == 0,
                  reserved.st_dev == current.st_dev, reserved.st_ino == current.st_ino else {
                throw Failure.invalidStore
            }
        }
        sqlite3_busy_timeout(db, 1000)
        var version: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &version, nil) == SQLITE_OK else { throw Failure.invalidStore }
        let schema = sqlite3_step(version) == SQLITE_ROW ? sqlite3_column_int(version, 0) : -1
        sqlite3_finalize(version)
        switch schema {
        case 0 where create:
            let migration = """
            BEGIN IMMEDIATE;
            CREATE TABLE ratings (id TEXT PRIMARY KEY, value BLOB NOT NULL);
            CREATE TABLE sessions (id TEXT PRIMARY KEY, value BLOB NOT NULL);
            PRAGMA user_version=1;
            COMMIT;
            """
            guard sqlite3_exec(db, migration, nil, nil, nil) == SQLITE_OK else { throw Failure.invalidStore }
        case 1 where !create: break
        default: throw Failure.invalidStore
        }
        try operation(db)
    }

    static func read<T: Decodable>(_ type: T.Type, table: String, in db: OpaquePointer) throws -> [String: T] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT id, value FROM \(table)", -1, &statement, nil) == SQLITE_OK else {
            throw Failure.invalidStore
        }
        let decoder = JSONDecoder()
        var result: [String: T] = [:]
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW, let id = sqlite3_column_text(statement, 0),
                  let bytes = sqlite3_column_blob(statement, 1) else { throw Failure.invalidStore }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
            result[String(cString: id)] = try decoder.decode(type, from: data)
        }
    }

    static func write(_ value: Data?, key: String?, table: String, in db: OpaquePointer) throws {
        let sql: String
        if value != nil { sql = "INSERT OR REPLACE INTO \(table) VALUES (?, ?)" }
        else { sql = "DELETE FROM \(table)" + (key == nil ? "" : " WHERE id = ?") }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw Failure.invalidStore }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let key, sqlite3_bind_text(statement, 1, key, -1, transient) != SQLITE_OK { throw Failure.invalidStore }
        if let value {
            let code = value.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
            guard code == SQLITE_OK else { throw Failure.invalidStore }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.invalidStore }
    }
}
