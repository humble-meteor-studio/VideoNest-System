// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import SQLite3

/// One intent per physical file. A crash between rename and commit is resolved
/// from the original identities, never by assuming the destination name is ours.
struct CleanupReceipt: Codable, Identifiable, Sendable {
    enum State: String, Codable {
        case queued = "Remaining", pending = "Interrupted", moved = "Moved"
        case skipped = "Skipped", failed = "Failed", restoring = "Restoring", restored = "Restored"
    }

    let id: UUID
    let batch: UUID
    let date: Date
    let duplicate: Bool
    let source: URL
    let expected: MediaSelection
    let trash: Bool
    var destination: URL?
    var destinationFolder: MediaIdentity?
    var movedFile: DuplicateFile?
    var state = State.queued
    var message = ""

    init(batch: UUID, date: Date, source: URL, expected: MediaSelection,
         folder: URL?, duplicate: Bool = false) {
        id = UUID()
        self.batch = batch
        self.date = date
        self.duplicate = duplicate
        self.source = source
        self.expected = expected
        trash = folder == nil
        destination = folder?.appendingPathComponent(source.lastPathComponent)
    }

    mutating func recordMove(to url: URL) throws {
        destination = url
        let actual = try MediaSelection(url)
        guard actual.file == expected.file, destinationFolder == nil || destinationFolder == actual.folder,
              let file = DuplicateFile(url), !file.linked else { throw MediaMove.MoveError.changed }
        destinationFolder = actual.folder
        movedFile = file
        state = .moved
    }

    var restoreIssue: String? {
        guard let destination, let destinationFolder else {
            return "Trash location unknown. Use Finder to check both locations."
        }
        guard (try? MediaIdentity(source.deletingLastPathComponent(), directory: true)) == expected.folder else {
            return "Original folder unavailable or changed. Reconnect the original disk and check Finder."
        }
        var info = stat()
        guard lstat(source.path, &info) != 0, errno == ENOENT else {
            return "Original name occupied or inaccessible. Nothing will be overwritten."
        }
        guard (try? MediaIdentity(destination.deletingLastPathComponent(), directory: true)) == destinationFolder,
              (try? MediaIdentity(destination)) == expected.file, DuplicateFile(destination)?.linked == false,
              movedFile?.unchanged != false else {
            return trash ? "Trash item changed or missing. Check Finder. Emptied Trash cannot be restored."
                         : "Archive file or folder changed or unavailable. Check Finder."
        }
        return nil
    }

    // Derived only when reading history. Refresh checks unavailable rows again.
    private var blocked: Bool?
    var canRestore: Bool { blocked != true && (state == .moved || state == .pending || state == .restoring) }

    /// Read-only interpretation. A Finder or Duplicate Review undo can also
    /// return the same object. Never attempt a second move in that case.
    func inspected() -> Self {
        guard canRestore else { return self }
        var copy = self
        if (try? MediaSelection(source)) == expected {
            copy.state = state == .pending ? .queued : .restored
            copy.message = "At original location."
        } else if let issue = restoreIssue {
            copy.blocked = true
            copy.message = issue
        } else if state != .moved {
            copy.state = .moved
            copy.message = "Interrupted. Verified at destination."
        }
        return copy
    }
}

/// Separate from ratings and folder sessions. Every write is a complete,
/// synchronous SQLite transaction. One connection per operation, off the UI.
final class CleanupJournal {
    private let db: OpaquePointer
    private let table = "moves_v1"

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Foundation can shorten /private/var to /var. Resolve the parent
        // using libc before asking SQLite to reject symlinks in the path.
        guard let parent = realpath(directory.path, nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { free(parent) }
        let path = String(cString: parent) + "/Cleanup.sqlite"
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw CocoaError(.fileWriteUnknown)
        }
        db = handle
        sqlite3_busy_timeout(db, 1000)
        try execute("""
            PRAGMA synchronous=FULL;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS moves_v1 (id TEXT PRIMARY KEY, value BLOB NOT NULL);
            """)
    }

    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    func save(_ rows: [CleanupReceipt], new: Bool = false) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            for row in rows {
                try ReviewDatabase.write(JSONEncoder().encode(row), key: row.id.uuidString,
                                         table: table, in: db, replace: !new)
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func clear() throws { try ReviewDatabase.write(nil, key: nil, table: table, in: db) }

    func history() throws -> [CleanupReceipt] {
        try ReviewDatabase.read(CleanupReceipt.self, table: table, in: db).values
            .map { $0.inspected() }.sorted { $0.date == $1.date ? $0.source.path < $1.source.path : $0.date > $1.date }
    }

    func restore(_ ids: Set<UUID>, removing: inout Set<URL>) throws {
        for var row in try history() where ids.contains(row.id) && row.canRestore {
            try Task.checkCancellation()
            guard let from = row.destination, row.restoreIssue == nil else { continue }
            let previous = row.state
            row.state = .restoring
            try save([row])
            do {
                guard row.restoreIssue == nil, let target = row.destinationFolder else {
                    throw MediaMove.MoveError.changed
                }
                try MediaMove.restoreReceipt(from: from, to: row.source, expected: row.expected, folder: target)
                removing.insert(from)
                row.state = .restored
                row.message = ""
            } catch {
                row.state = previous
                row.message = error.localizedDescription
            }
            try save([row])
        }
    }
}
