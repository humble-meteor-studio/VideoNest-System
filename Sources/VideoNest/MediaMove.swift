// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

// Preserve the identity of both the file and its containing directory across
// moves. A new file at the same path must not be used to satisfy Undo.
struct MediaIdentity: Hashable, Codable {
    let device: dev_t
    let inode: ino_t
    let birth: Int
    let nanos: Int
    private let size: off_t
    private let modified: Int
    private let modifiedNanos: Int

    init(_ url: URL, directory: Bool = false) throws {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Self.error() }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        device = info.st_dev
        inode = info.st_ino
        birth = info.st_birthtimespec.tv_sec
        nanos = info.st_birthtimespec.tv_nsec
        // Detect edits through the original path or another hard link. Moving a
        // file changes the parent directories' metadata, so ignore it for them.
        size = directory ? 0 : info.st_size
        modified = directory ? 0 : info.st_mtimespec.tv_sec
        modifiedNanos = directory ? 0 : info.st_mtimespec.tv_nsec
    }

    fileprivate static func error() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

struct MediaSelection: Equatable, Codable {
    let file: MediaIdentity
    let folder: MediaIdentity

    init(_ url: URL) throws {
        folder = try MediaIdentity(url.deletingLastPathComponent(), directory: true)
        file = try MediaIdentity(url)
    }
}

struct MediaMove {
    private struct Entry {
        let source: URL
        let destination: URL
        let identity: MediaIdentity

        func transfer(reverse: Bool) throws {
            let from = reverse ? destination : source
            let to = reverse ? source : destination
            guard try MediaIdentity(from) == identity else { throw MoveError.changed }
            // Never replace a file, even if it appeared after preflight.
            guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw MediaIdentity.error() }
        }
    }

    enum MoveError: LocalizedError {
        case changed, partial, missingTrashURL
        var errorDescription: String? {
            switch self {
            case .changed: "The file or folder has changed. Check its location in Finder."
            case .partial: "Some files could not be moved back. Check the original and archive folders in Finder."
            case .missingTrashURL: "The file was moved to the Trash. Use Finder to restore it."
            }
        }
    }

    private let entries: [Entry]
    private let originalFolder: MediaIdentity
    private let destinationFolder: MediaIdentity
    let isTrash: Bool

    var source: URL { entries[0].source }
    var destination: URL { entries[0].destination }
    var folder: URL { destination.deletingLastPathComponent() }

    static func trash(_ url: URL, expected: MediaSelection? = nil, validate: () throws -> Void = {}) throws -> Self {
        let selection = try MediaSelection(url)
        if let expected, selection != expected { throw MoveError.changed }
        var location: NSURL?
        try SequenceDependencies.shared.check(url)
        try validate()
        guard try MediaSelection(url) == selection else { throw MoveError.changed }
        try SequenceDependencies.shared.check(url)
        try FileManager.default.trashItem(at: url, resultingItemURL: &location)
        guard let destination = location as URL?,
              let folder = try? MediaIdentity(destination.deletingLastPathComponent(), directory: true) else {
            throw MoveError.missingTrashURL
        }
        let entry = Entry(source: url, destination: destination, identity: selection.file)
        return Self(entries: [entry], originalFolder: selection.folder, destinationFolder: folder, isTrash: true)
    }

    static func relocate(_ target: VideoFileTarget, to destination: URL, renaming: Bool) throws -> Self {
        let selection = target.selection
        let folder = try MediaIdentity(destination.deletingLastPathComponent(), directory: true)
        guard folder.device == selection.file.device else { throw VideoFileAction.Failure.differentVolume }
        if renaming {
            guard folder == selection.folder else { throw MoveError.changed }
        } else if folder == selection.folder {
            throw VideoFileAction.Failure.sameFolder
        }
        let entry = Entry(source: target.url, destination: destination, identity: selection.file)
        let move = Self(entries: [entry], originalFolder: selection.folder, destinationFolder: folder, isTrash: false)
        do {
            try move.transfer(reverse: false)
        } catch POSIXError.EXDEV {
            throw VideoFileAction.Failure.differentVolume
        } catch POSIXError.EEXIST, CocoaError.fileWriteFileExists {
            throw VideoFileAction.Failure.busyName
        }
        return move
    }

    static func archive(_ source: URL, subtitles: [URL], into folder: URL, expected: MediaSelection? = nil,
                        validate: () throws -> Void = {}) throws -> Self {
        let selection = try expected ?? MediaSelection(source)
        var entries = [Entry(source: source, destination: folder.appendingPathComponent(source.lastPathComponent),
                             identity: selection.file)]
        for file in subtitles {
            guard try MediaIdentity(file.deletingLastPathComponent(), directory: true) == selection.folder else {
                throw MoveError.changed
            }
            entries.append(Entry(source: file, destination: folder.appendingPathComponent(file.lastPathComponent),
                                 identity: try MediaIdentity(file)))
        }
        let move = Self(entries: entries,
                        originalFolder: selection.folder,
                        destinationFolder: try MediaIdentity(folder, directory: true), isTrash: false)
        try move.transfer(reverse: false) {
            try validate()
            guard !subtitles.isEmpty || MediaQueue.videoExtensions.contains(source.pathExtension.lowercased()) else { return }
            guard try MediaIdentity(folder, directory: true) == move.destinationFolder else { throw MoveError.changed }
            if let reason = try ReviewCleanup.Destination(folder).archiveConflict(video: source, subtitles: subtitles) {
                throw ReviewCleanup.Problem(reason)
            }
        }
        return move
    }

    func restore() throws { try transfer(reverse: true) }

    private func transfer(reverse: Bool, validate: () throws -> Void = {}) throws {
        for entry in entries { try SequenceDependencies.shared.check(reverse ? entry.destination : entry.source) }
        try validate()
        guard try MediaIdentity(source.deletingLastPathComponent(), directory: true) == originalFolder,
              try MediaIdentity(folder, directory: true) == destinationFolder else { throw MoveError.changed }
        for entry in entries {
            guard try MediaIdentity(reverse ? entry.destination : entry.source) == entry.identity else {
                throw MoveError.changed
            }
            // A dangling symlink occupies the name even when fileExists returns false.
            var info = stat()
            if lstat((reverse ? entry.source : entry.destination).path, &info) == 0 {
                throw CocoaError(.fileWriteFileExists)
            }
            guard errno == ENOENT else { throw MediaIdentity.error() }
        }
        var completed: [Entry] = []
        do {
            for entry in entries {
                try SequenceDependencies.shared.check(reverse ? entry.destination : entry.source)
                try entry.transfer(reverse: reverse)
                completed.append(entry)
            }
        } catch {
            var partial = false
            for entry in completed.reversed() {
                do { try entry.transfer(reverse: !reverse) } catch { partial = true }
            }
            if partial { throw MoveError.partial }
            throw error
        }
    }
}

extension MediaMove {
    static func restoreReceipts(_ rows: [CleanupReceipt], family: [CleanupReceipt]) throws {
        guard let first = rows.first, let folder = first.destinationFolder else { throw MoveError.changed }
        let entries = try rows.map { row in
            guard let destination = row.destination, row.destinationFolder == folder,
                  row.expected.folder == first.expected.folder else { throw MoveError.changed }
            return Entry(source: row.source, destination: destination, identity: row.expected.file)
        }.sorted { $0.source == first.videoSource && $1.source != first.videoSource }
        try Self(entries: entries, originalFolder: first.expected.folder, destinationFolder: folder,
                 isTrash: false).transfer(reverse: true) {
            for row in family {
                if row.canRestore {
                    guard row.restoreIssue == nil else { throw MoveError.changed }
                } else if try MediaSelection(row.source) != row.expected { throw MoveError.changed }
            }
            var live: [MediaIdentity: ReviewCleanup.Destination] = [:]
            try CleanupJournal.checkSubtitleOwners(family, cache: &live)
        }
    }
}
