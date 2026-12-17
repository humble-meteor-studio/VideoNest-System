// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// A snapshot for the confirmation dialog. Retain neither an open source nor
/// an entire movie index while the user is choosing a destination.
struct RepairSummary: Equatable, Sendable {
    let source: URL
    let stamp: CacheStamp
    let duration: Double
    let originalFrames: Int
    let recoveredFrames: Int
    let headerRepaired: Bool
    let resolutionChanges: Bool
    let hasAudio: Bool
    let audioTimingRepaired: Bool

    let audioPlans: [Int32: AVCAudioTiming.Plan]
    let videoGaps: [ClosedRange<Double>]
    let audioGaps: [ClosedRange<Double>]
    let damage: [ClosedRange<Double>]

    var skippedFrames: Int { originalFrames - recoveredFrames }
    var fileExtension: String { source.pathExtension.lowercased() == "mov" ? "mov" : "mp4" }
    var suggestedFilename: String {
        source.deletingPathExtension().lastPathComponent + " (Repaired)." + fileExtension
    }

    var description: String {
        var changes: [String] = []
        if headerRepaired { changes.append("Correct the H.264 header.") }
        if resolutionChanges { changes.append("Restore changes in resolution.") }
        if skippedFrames > 0 { changes.append("Skip damaged or dependent frames.") }
        if audioTimingRepaired { changes.append("Keep audio aligned across gaps.") }
        return changes.joined(separator: " ")
    }
}

enum RepairExport {
    enum Failure: LocalizedError {
        case unavailable, changed, destination, exists, cannotSave

        var errorDescription: String? {
            switch self {
            case .unavailable: "No supported H.264 repair was found for this file."
            case .changed: "The source or the temporary copy changed. Reopen the original and try again."
            case .destination: "Choose a new file with the suggested extension."
            case .exists: "A file already exists at that location. Choose another name."
            case .cannotSave: "Could not save the repaired copy. Check folder permissions and available space."
            }
        }
    }

    @concurrent static func analyze(_ source: URL) async throws -> RepairSummary {
        guard let stamp = CacheStamp(source) else { throw Failure.unavailable }
        return try await prepare(source, stamp: stamp).summary
    }

    private static func prepare(_ source: URL, stamp: CacheStamp) async throws -> AVCRecovery {
        try Task.checkCancellation()
        guard CacheStamp(source) == stamp else { throw Failure.changed }
        let asset = try SystemInspector.localAsset(source)
        guard let input = try await AVCRecovery.prepare(asset, stamp: stamp) else { throw Failure.unavailable }
        return input
    }

    /// The output path appears only after the completed file passes verification.
    /// Keep a directory descriptor across the await, including for cancellation
    /// cleanup. Never use a replace operation, even after a successful preflight.
    @concurrent static func save(_ summary: RepairSummary, to destination: URL,
                                 progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let name = destination.lastPathComponent
        guard destination.isFileURL, destination.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              !destination.hasDirectoryPath, !destination.path.utf8.contains(0), !name.contains("/"),
              destination.pathExtension.lowercased() == summary.fileExtension else { throw Failure.destination }

        let folder = destination.deletingLastPathComponent()
        let dir = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard dir >= 0 else { throw Failure.cannotSave }
        defer { close(dir) }
        var existing = stat()
        guard fstatat(dir, name, &existing, AT_SYMLINK_NOFOLLOW) != 0 else { throw Failure.exists }
        guard errno == ENOENT else { throw Failure.cannotSave }

        let input = try await prepare(summary.source, stamp: summary.stamp)
        guard input.summary == summary else { throw Failure.changed }
        let temporary = ".videonest-\(UUID().uuidString).\(summary.fileExtension)"
        let stage = folder.appendingPathComponent(temporary)
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.cannotSave }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var created = stat()
        guard fstat(fd, &created) == 0 else { throw Failure.cannotSave }
        var published = false
        defer {
            // A different file could occupy this name after a long verification.
            var current = stat()
            if !published, fstatat(dir, temporary, &current, AT_SYMLINK_NOFOLLOW) == 0,
               current.st_dev == created.st_dev, current.st_ino == created.st_ino,
               current.st_birthtimespec.tv_sec == created.st_birthtimespec.tv_sec,
               current.st_birthtimespec.tv_nsec == created.st_birthtimespec.tv_nsec {
                unlinkat(dir, temporary, 0)
            }
        }

        // Keep the original media payloads. The virtual reader masks the stale
        // index and appends the corrected one, preserving unrelated tracks.
        var offset: Int64 = 0
        while offset < input.length {
            try Task.checkCancellation()
            let count = Int(min(4 << 20, input.length - offset))
            let data = try input.read(offset: offset, count: count)
            guard data.count == count else { throw Failure.changed }
            try output.write(contentsOf: data)
            offset += Int64(count)
            progress(0.3 * Double(offset) / Double(input.length))
        }
        try Task.checkCancellation()
        try output.synchronize()
        var written = stat()
        guard fstat(fd, &written) == 0, written.st_size == input.length else { throw Failure.cannotSave }
        let stamp = CacheStamp(written)
        try output.close()
        guard CacheStamp(summary.source) == summary.stamp, CacheStamp(stage) == stamp else { throw Failure.changed }
        try await RepairVerification.verify(stage, summary: summary) { fraction in
            progress(0.3 + 0.69 * min(1, max(0, fraction)))
        }
        try Task.checkCancellation()
        guard CacheStamp(summary.source) == summary.stamp, CacheStamp(stage) == stamp,
              fstatat(dir, temporary, &written, AT_SYMLINK_NOFOLLOW) == 0,
              CacheStamp(written) == stamp else { throw Failure.changed }
        guard renameatx_np(dir, temporary, dir, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Failure.exists : Failure.cannotSave
        }
        published = true
        progress(1)
    }
}
