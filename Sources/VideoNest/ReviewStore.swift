// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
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
    var cameraFrame: Int? = nil
    // Part of the optional session record, cleared together with folder history.
    // Older sessions are still resumable from the folder that owns them.
    var reviewFolder: URL? = nil
    var reviewDate: Date? = nil
    var ratedVideos: Int? = nil
    var totalVideos: Int? = nil
    fileprivate var cameraKeys: Set<String> {
        var ids = Set([fileIdentity, lastRatedID].compactMap { $0 })
        for values in [knownIDs, skippedIDs, passIDs] { if let values { ids.formUnion(values) } }
        return ids.filter { $0.hasPrefix("pair:") }
    }

    // An opening session can already have been read when its queue becomes available.
    func updatingCameraIDs(using takes: [URL: Take]) -> Self {
        guard !takes.isEmpty else { return self }
        return replacing(Self.aliases(takes, matching: cameraKeys))
    }

    fileprivate static func aliases(_ takes: [URL: Take], matching wanted: Set<String>) -> [String: String] {
        guard !wanted.isEmpty else { return [:] }
        var result = [String: String]()
        for (file, take) in takes {
            guard let old = take.legacyFingerprint, wanted.contains("pair:" + old),
                  let id = ReviewStore.recordingID(take, for: file) else { continue }
            result["pair:" + old] = id
        }
        return result
    }

    fileprivate func replacing(_ aliases: [String: String]) -> Self {
        guard !aliases.isEmpty else { return self }
        func map(_ key: String) -> String { aliases[key] ?? key }
        var copy = self
        copy.fileIdentity = fileIdentity.map(map)
        copy.lastRatedID = lastRatedID.map(map)
        copy.knownIDs = knownIDs.map { Set($0.map(map)) }
        copy.skippedIDs = skippedIDs.map { Set($0.map(map)) }
        copy.passIDs = passIDs.map { Set($0.map(map)) }
        return copy
    }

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

    static var storageDirectory: URL {
        if let root = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] {
            return URL(fileURLWithPath: root, isDirectory: true)
        }
        // Never allow an older bundle or a shared profile to overwrite the 2.2 store.
        let name = SystemStorage.folder == "VideoNest System" ? "VideoNest System 3" : SystemStorage.folder
        return URL.applicationSupportDirectory.appendingPathComponent(name, isDirectory: true)
    }

    init(directory: URL? = nil, upgradeFrom source: URL? = nil) {
        let base = directory ?? Self.storageDirectory
        database = base.appendingPathComponent("Review.sqlite")
        do {
            if let source {
                try ReviewDatabase.upgrade(from: source, to: database)
            } else if directory == nil && ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == nil
                        && base.lastPathComponent == "VideoNest System 3" {
                try ReviewDatabase.upgrade(from: URL.applicationSupportDirectory
                    .appending(path: "VideoNest System/Review.sqlite"), to: database)
            }
            let views = base.appending(path: "views-v1")
            if FileManager.default.fileExists(atPath: views.path) {
                let files = try FileManager.default.contentsOfDirectory(at: views, includingPropertiesForKeys: nil)
                pendingViewKeys = Set(files.filter { $0.pathExtension == "json" }
                    .map { $0.deletingPathExtension().lastPathComponent }.filter { $0.count == 64 })
            }
            guard FileManager.default.fileExists(atPath: database.path) else { return }
            guard let id = Self.identity(for: database) else { throw ReviewDatabase.Failure.invalidStore }
            progress.withLock { $0.databaseID = id }
            try ReviewDatabase.open(database, writable: false) { db in
                ratings = try ReviewDatabase.read(ReviewStatus.self, table: "ratings", in: db)
                sessions = try ReviewDatabase.read(ReviewSession.self, table: "sessions", in: db)
                legacyCandidates = Set(ratings.keys.filter { $0.hasPrefix("pair:") })
                for session in sessions.values { legacyCandidates.formUnion(session.cameraKeys) }
                legacyCandidates.formUnion(try ReviewDatabase.importedViewIDs(in: db))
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

    private var pendingViewKeys = Set<String>()
    private var legacyCandidates = Set<String>()
    private var recordings: [URL: Take] = [:]
    // Migrate only IDs reproduced from verified original pairs. Unmatched old
    // hashes are never inferred from filenames, timestamps or a partial group.
    private func migrate(_ takes: [URL: Take]) {
        guard storageError == nil, !takes.isEmpty else { return }
        // An external disk can be renumbered next time it mounts. Promote any
        // matching old view file while its original identity is still available.
        if !pendingViewKeys.isEmpty {
            let views = ViewStore(directory: database.deletingLastPathComponent())
            for take in takes.values {
                guard let old = take.legacyFingerprint, pendingViewKeys.contains(old),
                      !pendingViewKeys.contains(take.fingerprint), TakeScan.stillCurrent(take) else { continue }
                if (try? views.load(take)) != nil { pendingViewKeys.remove(old) }
            }
        }
        guard !legacyCandidates.isEmpty else { return }
        let aliases = ReviewSession.aliases(takes, matching: legacyCandidates)
        guard !aliases.isEmpty else { return }
        flush()
        guard storageError == nil, let id = progress.withLock({ $0.databaseID }),
              Self.identity(for: database) == id else { return }
        let updates = sessions.filter { !$0.value.cameraKeys.isDisjoint(with: aliases.keys) }
            .mapValues { $0.replacing(aliases) }
        var migrated = ratings
        do {
            try ReviewDatabase.open(database, writable: true) { db in
                guard Self.identity(for: database) == id,
                      sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
                    throw ReviewDatabase.Failure.invalidStore
                }
                do {
                    for (old, key) in aliases {
                        if let value = migrated.removeValue(forKey: old) {
                            if migrated[key] == nil {
                                try ReviewDatabase.write(JSONEncoder().encode(value), key: key,
                                                         table: "ratings", in: db, replace: false)
                                migrated[key] = value
                            }
                            try ReviewDatabase.write(nil, key: old, table: "ratings", in: db)
                        }
                        let oldView = String(old.dropFirst(5)), newView = String(key.dropFirst(5))
                        if let entry = try ReviewDatabase.importedView(oldView, in: db),
                           try ReviewDatabase.importedView(newView, in: db) == nil {
                            try ReviewDatabase.write(JSONEncoder().encode(entry), key: newView,
                                                     table: "camera_views", in: db, replace: false)
                            try ReviewDatabase.write(nil, key: oldView, table: "camera_views", in: db)
                        }
                    }
                    for (key, session) in updates {
                        try ReviewDatabase.write(JSONEncoder().encode(session), key: key, table: "sessions", in: db)
                    }
                    guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                        throw ReviewDatabase.Failure.invalidStore
                    }
                } catch {
                    sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                    throw error
                }
            }
            legacyCandidates.subtract(aliases.keys)
            ratings = migrated
            sessions.merge(updates) { _, updated in updated }
        } catch {
            storageError = "Camera review data could not be upgraded. Existing data was preserved. Reopen VideoNest to retry."
            if let storageError { onError?(storageError) }
        }
    }

    func bind(_ takes: [URL: Take]) {
        migrate(takes)
        // Queue mutations (including Undo after the last row disappeared)
        // need the cached rating before the next asynchronous directory scan.
        for url in recordings.keys where takes[url] == nil {
            trackVideo(url, from: identities.removeValue(forKey: url), to: nil)
        }
        for (url, take) in takes {
            let key = take.reviewable && take.master == url ? "pair:" + take.fingerprint : nil
            trackVideo(url, from: identities[url], to: key)
            identities[url] = key
        }
        recordings = takes
    }

    nonisolated static func recordingID(_ take: Take, for file: URL) -> String? {
        guard take.master == file, take.issue == nil, take.playable,
              take.fingerprint.utf8.count == 64, take.fingerprint.allSatisfy(\.isHexDigit),
              TakeScan.stillCurrent(take) else { return nil }
        return "pair:" + take.fingerprint
    }

    func liveID(for file: URL) -> String? {
        if let take = recordings[file] { return Self.recordingID(take, for: file) }
        return MediaQueue.isCamera(file) ? nil : Self.identity(for: file)
    }

    // A name alone cannot identify a file. Unless the caller knows which
    // paths changed, inspect every path, including those still in the listing.
    nonisolated static func scanIdentities(_ files: [URL], takes: [URL: Take] = [:]) -> [URL: String] {
        scanIdentities(files, reusing: [:], refreshing: [], takes: takes)
    }

    nonisolated static func scanIdentities(_ files: [URL], reusing known: [URL: String],
                                           refreshing changed: Set<URL>, takes: [URL: Take] = [:]) -> [URL: String] {
        var volumes: [dev_t: String] = [:]
        var result = [URL: String](minimumCapacity: files.count)
        for file in files {
            if Task.isCancelled { break }
            if let take = takes[file] {
                result[file] = recordingID(take, for: file)
            } else if MediaQueue.isCamera(file) {
                continue
            } else if !changed.contains(file), let id = known[file] {
                result[file] = id
            } else {
                result[file] = identity(for: file, volumes: &volumes)
            }
        }
        return result
    }

    func prepare(_ files: [URL], takes supplied: [URL: Take]? = nil) async {
        if let supplied { bind(supplied) }
        let takes = recordings
        let id = UUID()
        preparationID = id
        let job = Task.detached(priority: .utility) { Self.scanIdentities(files, takes: takes) }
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
        if liveID(for: preferred) == id { return preferred }
        var match: URL?
        for file in files where identities[file] == id && file != preferred {
            guard liveID(for: file) == id else { continue }
            guard match == nil else { return nil }
            match = file
        }
        return match
    }

    // Duplicate scans can reach subfolders outside the active review queue.
    func isKept(_ url: URL) -> Bool {
        guard storageError == nil, let id = liveID(for: url) else { return true }
        return ratings[id] == .keep
    }

    func duplicateRating(_ identity: String) -> ReviewStatus? {
        storageError == nil ? ratings[identity] ?? .unreviewed : nil
    }

    func status(for url: URL) -> ReviewStatus {
        identities[url].flatMap { ratings[$0] } ?? .unreviewed
    }

    @discardableResult
    func setStatus(_ status: ReviewStatus, for url: URL, expectedID: String? = nil) -> Bool {
        if let storageError { onError?(storageError); return false }
        guard let id = liveID(for: url) else {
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
        copy.fileIdentity = session.fileIdentity ?? identities[session.file] ?? liveID(for: session.file)
        guard copy.fileIdentity != nil || session.finished == true else { return }
        let previous = sessions[key]
        sessions[key] = copy
        write("sessions", key: key, value: copy) { $0.sessions[key] = previous }
    }

    func session(for folder: URL) -> ReviewSession? {
        Self.identity(for: folder).flatMap { sessions[$0] }
    }

    var lastHomeReview: ReviewSession? {
        guard UserDefaults.standard.bool(forKey: "resumeFolder"), !clearingHistory else { return nil }
        return sessions.values.lazy.filter {
            $0.reviewFolder?.isFileURL == true && $0.file.isFileURL && $0.reviewDate != nil && $0.scope != nil
        }.max { ($0.reviewDate ?? .distantPast) < ($1.reviewDate ?? .distantPast) }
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

enum ReviewDatabase {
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

    static func write(_ value: Data?, key: String?, table: String, in db: OpaquePointer, replace: Bool = true) throws {
        let sql: String
        if value != nil { sql = (replace ? "INSERT OR REPLACE" : "INSERT") + " INTO \(table) VALUES (?, ?)" }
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

extension ReviewStore {
    static var previewDirectory: URL {
        storageDirectory.deletingLastPathComponent().appending(path: "app.humblemeteor.videonest.preview360")
    }

    static func importedView(for take: Take, directory: URL = storageDirectory) throws -> ViewStore.Entry? {
        let file = directory.appending(path: "Review.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var result: ViewStore.Entry?
        try ReviewDatabase.open(file, writable: false) { db in
            result = try ReviewDatabase.importedView(take.fingerprint, in: db)
        }
        return result
    }

    func previewImport(takes: [URL: Take], preview: URL? = nil, ordinary: URL? = nil) throws -> ReviewImport {
        flush()
        guard storageError == nil else { throw ReviewDatabase.Failure.invalidStore }
        return try ReviewImport(takes: takes, ratings: ratings, sessions: sessions,
            destination: database.deletingLastPathComponent(), preview: preview ?? Self.previewDirectory,
            ordinary: ordinary ?? Self.storageDirectory.deletingLastPathComponent().appending(path: "VideoNest System 3 Preview"))
    }

    func applyImport(_ plan: ReviewImport) throws {
        guard plan.hasChanges else { return }
        flush()
        let id = progress.withLock { $0.databaseID }
        guard storageError == nil, id == Self.identity(for: database),
              plan.ratings.keys.allSatisfy({ ratings[$0] == nil }),
              plan.sessions.keys.allSatisfy({ sessions[$0] == nil }),
              plan.matched.allSatisfy({ recordings[$0.key] == $0.value && TakeScan.stillCurrent($0.value) })
        else { throw ReviewDatabase.Failure.invalidStore }
        let directory = database.deletingLastPathComponent()
        for key in plan.views.keys where FileManager.default.fileExists(atPath: directory.appending(path: "views-v1/\(key).json").path) {
            throw ReviewDatabase.Failure.invalidStore
        }
        try ReviewDatabase.open(database, writable: true, create: id == nil) { db in
            guard let storeID = Self.identity(for: database), id == nil || id == storeID else {
                throw ReviewDatabase.Failure.invalidStore
            }
            progress.withLock { $0.databaseID = storeID }
            func execute(_ sql: String) throws {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ReviewDatabase.Failure.invalidStore }
            }
            try execute("BEGIN IMMEDIATE")
            do {
                try execute("CREATE TABLE IF NOT EXISTS camera_views (id TEXT PRIMARY KEY, value BLOB NOT NULL)")
                func insert<T: Encodable>(_ additions: [String: T], table: String) throws {
                    for (key, value) in additions {
                        try ReviewDatabase.write(JSONEncoder().encode(value), key: key, table: table, in: db, replace: false)
                    }
                }
                try insert(plan.ratings, table: "ratings")
                try insert(plan.sessions, table: "sessions")
                try insert(plan.views, table: "camera_views")
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
        ratings.merge(plan.ratings) { existing, _ in existing }
        sessions.merge(plan.sessions) { existing, _ in existing }
    }
}
