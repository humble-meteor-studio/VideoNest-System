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
    // Absent for Trash, Duplicate Review and records written before build 70.
    var videoSource: URL?
    // Absent in older journals. Never infer ownership from a filename alone.
    var retainedSubtitles: [String: MediaIdentity]?
    let expected: MediaSelection
    let trash: Bool
    var destination: URL?
    var destinationFolder: MediaIdentity?
    var movedFile: DuplicateFile?
    var state = State.queued
    var message = ""

    init(batch: UUID, date: Date, source: URL, expected: MediaSelection,
         folder: URL?, duplicate: Bool = false, videoSource: URL? = nil) {
        id = UUID()
        self.batch = batch
        self.date = date
        self.duplicate = duplicate
        self.source = source
        self.videoSource = videoSource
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
    mutating func blockRestore(_ reason: String) {
        blocked = true
        message = reason
    }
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

    private struct Family: Hashable {
        let batch: UUID
        let video: URL
    }

    private struct OriginalDirectory: Hashable {
        let batch: UUID
        let folder: MediaIdentity
    }

    // History can share a directory listing. Each actual transfer rechecks the live folder.
    static func checkSubtitleOwners(_ family: [CleanupReceipt], cache: inout [MediaIdentity: ReviewCleanup.Destination]) throws {
        guard let movie = family.first(where: { !$0.duplicate && ($0.videoSource == $0.source || $0.trash) }),
              MediaQueue.videoExtensions.contains(movie.source.pathExtension.lowercased()) else { return }
        let folder = movie.source.deletingLastPathComponent()
        let key = movie.expected.folder
        let destination: ReviewCleanup.Destination
        if let existing = cache[key] { destination = existing }
        else {
            destination = try ReviewCleanup.Destination(folder)
            cache[key] = destination
        }
        for track in family where track.source != movie.source {
            if let other = destination.owners.otherOwner(of: track.source, besides: movie.source) {
                throw ReviewCleanup.Problem("\(track.source.lastPathComponent) matches both \(movie.source.path) and \(other.path). Resolve the conflict in Finder and refresh.")
            }
        }
        // A movie already restored on its own is not arriving again when
        // restoring its remaining linked subtitles.
        guard movie.canRestore else { return }
        for track in destination.tracks.tracks(movie.source) {
            let name = track.lastPathComponent
            let returned = family.first { $0.source != movie.source && $0.source.lastPathComponent == name && !$0.canRestore }
            guard let expected = movie.retainedSubtitles?[name] ?? returned?.expected.file,
                  (try? MediaIdentity(track)) == expected, DuplicateFile(track)?.linked == false else {
                throw ReviewCleanup.Problem("Restore paused. \(movie.source.lastPathComponent) matches an unverified subtitle at \(track.path). Check the file in Finder and refresh.")
            }
            if let other = destination.owners.otherOwner(of: track, besides: movie.source) {
                throw ReviewCleanup.Problem("\(track.path) matches both \(movie.source.lastPathComponent) and \(other.lastPathComponent). Resolve the conflict in Finder and refresh.")
            }
        }
    }

    private func families() throws -> [[CleanupReceipt]] {
        var rows = try ReviewDatabase.read(CleanupReceipt.self, table: table, in: db).values.map { $0.inspected() }
        // Legacy archives only moved unambiguous SRTs. Never guess across folders or batches.
        // An individual restore may already have upgraded the video's receipt.
        let videos = Dictionary(grouping: rows.filter {
            !$0.trash && !$0.duplicate && $0.source.pathExtension.lowercased() != "srt"
        }, by: { OriginalDirectory(batch: $0.batch, folder: $0.expected.folder) })
        for i in rows.indices where !rows[i].trash && !rows[i].duplicate && rows[i].videoSource == nil {
            let source = rows[i].source
            if source.pathExtension.lowercased() != "srt" {
                rows[i].videoSource = source
                continue
            }
            let key = OriginalDirectory(batch: rows[i].batch, folder: rows[i].expected.folder)
            let stems = SubtitleTrack.ownerStems(of: source).map { $0.lowercased() }
            let matches = videos[key, default: []].filter {
                stems.contains($0.source.deletingPathExtension().lastPathComponent.lowercased())
            }
            if matches.count == 1 { rows[i].videoSource = matches[0].source }
            else if rows[i].canRestore { rows[i].blockRestore("Cannot identify the matching video. Check Finder.") }
        }
        let groups = Dictionary(grouping: rows) { Family(batch: $0.batch, video: $0.videoSource ?? $0.source) }
        var owners: [MediaIdentity: ReviewCleanup.Destination] = [:]
        return groups.map { key, members in
            guard members.contains(where: \.canRestore) else { return members }
            // A file previously restored individually can have been replaced since then.
            let conflict = members.first { !$0.canRestore && (try? MediaSelection($0.source)) != $0.expected }
            let reason: String
            if conflict != nil || !members.contains(where: { $0.source == key.video }) {
                reason = "Check the linked file before restoring · " + (conflict?.source ?? key.video).path
            } else {
                do {
                    try Self.checkSubtitleOwners(members, cache: &owners)
                    return members
                } catch { reason = error.localizedDescription }
            }
            return members.map { row in
                var copy = row
                if copy.canRestore { copy.blockRestore(reason) }
                return copy
            }
        }
    }

    func history() throws -> [CleanupReceipt] {
        try families().flatMap { $0 }.sorted { $0.date == $1.date ? $0.source.path < $1.source.path : $0.date > $1.date }
    }

    func restore(_ ids: Set<UUID>, removing: inout Set<URL>) throws {
        for family in try families() {
            let selected = family.filter { ids.contains($0.id) && $0.canRestore }
            guard !selected.isEmpty else { continue }
            try Task.checkCancellation()
            // Never install a subtitle alone unless its actual video is already home.
            if let video = family.first(where: { $0.source == $0.videoSource }),
               video.canRestore && !ids.contains(video.id) { continue }
            var pending = selected
            for i in pending.indices { pending[i].state = .restoring }
            try save(pending)
            do {
                try MediaMove.restoreReceipts(selected, family: family)
                removing.formUnion(selected.compactMap(\.destination))
                for i in pending.indices { pending[i].state = .restored; pending[i].message = "" }
            } catch {
                pending = selected
                for i in pending.indices { pending[i].message = error.localizedDescription }
            }
            try save(pending)
        }
    }
}
