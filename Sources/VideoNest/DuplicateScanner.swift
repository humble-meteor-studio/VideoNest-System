// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Darwin
import Foundation

/// A rename or replacement of the containing directory must invalidate a
/// saved selection. Adding or removing another file in it must not.
struct DuplicateParent: Equatable, Codable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let birth: Int
    private let nanos: Int

    init?(_ directory: URL) {
        var info = stat()
        guard directory.isFileURL, lstat(directory.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR else { return nil }
        device = info.st_dev
        inode = info.st_ino
        birth = info.st_birthtimespec.tv_sec
        nanos = info.st_birthtimespec.tv_nsec
    }
}

struct DuplicateFile: Identifiable, Codable, Sendable {
    let url: URL
    let size: Int64
    let allocated: Int64
    let modified: Date
    let linked: Bool
    private let stamp: CacheStamp
    let parent: DuplicateParent?
    var expectsNoSubtitles: Bool?
    private let changed: Int
    private let changedNanos: Int
    var id: URL { url }

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0 else { return nil }
        self.url = url
        self.stamp = CacheStamp(info)
        size = info.st_size
        allocated = min(size, info.st_blocks * 512)
        linked = info.st_nlink > 1
        modified = stamp.modified
        parent = DuplicateParent(url.deletingLastPathComponent())
        changed = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
    }

    var unchanged: Bool {
        guard let fresh = DuplicateFile(url) else { return false }
        return stamp == fresh.stamp && changed == fresh.changed && changedNanos == fresh.changedNanos
            && size == fresh.size && linked == fresh.linked && parent == fresh.parent
    }

    // Restoring from Trash changes ctime. Reject a replacement at this path
    // instead of accepting it as a new candidate for immediate removal.
    func afterRestore() -> Self? {
        guard let fresh = Self(url), stamp == fresh.stamp, parent == fresh.parent,
              !fresh.linked else { return nil }
        return fresh
    }

    private func reader() throws -> FileHandle {
        guard unchanged else { throw CocoaError(.fileReadUnknown) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              CacheStamp(opened) == stamp else {
            close(fd)
            throw CocoaError(.fileReadUnknown)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func digest(sampleOnly: Bool) throws -> Data {
        let handle = try reader()
        defer { try? handle.close() }
        var hash = SHA256()
        if sampleOnly {
            let count = min(Int(size), 16384)
            hash.update(data: try handle.read(upToCount: count) ?? Data())
            if size > count {
                try handle.seek(toOffset: UInt64(size) - UInt64(count))
                hash.update(data: try handle.read(upToCount: count) ?? Data())
            }
        } else {
            var bytes = 0
            while let chunk = try handle.read(upToCount: 524288), !chunk.isEmpty {
                try Task.checkCancellation()
                bytes += chunk.count
                hash.update(data: chunk)
            }
            guard bytes == size else { throw CocoaError(.fileReadUnknown) }
        }
        guard unchanged else { throw CocoaError(.fileReadUnknown) }
        return Data(hash.finalize())
    }

    func matches(_ other: DuplicateFile) throws -> Bool {
        guard size == other.size else { return false }
        let a = try reader()
        defer { try? a.close() }
        let b = try other.reader()
        defer { try? b.close() }
        var remaining = Int(size)
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try a.read(upToCount: min(remaining, 524288)), !chunk.isEmpty,
                  chunk == (try b.read(upToCount: chunk.count)) else { return false }
            remaining -= chunk.count
        }
        return unchanged && other.unchanged
    }
}

struct DuplicateGroup: Identifiable, Codable, Sendable {
    let files: [DuplicateFile]
    var evidence: [URL: DuplicateEvidence] = [:]
    // Without the original reference we can still align the remaining clocks,
    // but their similarity scores were not measured against the new reference.
    var relativeOffsets: [URL: Double]?
    var offsets: [URL: Double] { relativeOffsets ?? evidence.mapValues(\.offset) }
    var id: URL { files[0].url }

    // Hard links may survive outside the scanned list. APFS clones and snapshots
    // can share allocation, so even this estimate isn't guaranteed free space.
    var possibleSavings: Int64 {
        let candidates = files.filter { !$0.linked }.map(\.allocated)
        return candidates.reduce(0, +) - (candidates.max() ?? 0)
    }
}

/// A folder comes only from the browser. Explicit selections and library
/// results never acquire a scope by inferring a parent from the first file.
struct DuplicateScope: Sendable {
    let root: URL?
    let visible: [URL]
    let options: FolderOptions

    var recursiveList: Bool { root != nil && options.recursive }

    @concurrent func scan(includeSubfolders: Bool, visual: Bool = false, deep: Bool = false,
                          progress: @Sendable (String) async -> Void = { _ in }) async throws -> DuplicateScan {
        try Task.checkCancellation()
        var files = visible
        var skippedFolders = 0
        if let root {
            if includeSubfolders && !recursiveList {
                await progress("Looking for videos in subfolders…")
                var info = stat()
                guard root.isFileURL, lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                var recursive = options
                recursive.recursive = true
                // Reuse the sidebar rules for packages, links, hidden folders
                // and the user’s configured archive. No camera probing here.
                let listing = try FolderListing.read(root, options: recursive, order: .name, audioOnly: false)
                files = listing.media?.files ?? []
                skippedFolders = listing.skipped
            } else if !includeSubfolders {
                let folder = root.standardizedFileURL
                files = try files.filter {
                    try Task.checkCancellation()
                    return $0.deletingLastPathComponent().standardizedFileURL == folder
                }
            }
        }
        try Task.checkCancellation()
        await progress("Checking file sizes…")
        var result = try await DuplicateScan.scan(files, visual: visual, deep: deep, progress: progress)
        try Task.checkCancellation()
        result.skippedFolders = skippedFolders
        return result
    }
}

struct DuplicateScan: Codable, Sendable {
    var verified: [DuplicateGroup] = []
    var suggestions: [DuplicateGroup] = []
    var videoCount = 0
    var skippedFolders = 0
    var skipped = 0
    var unavailableSamples = 0
    var visualCandidates: Int?
    var deepVisual: Bool?

    static func scan(_ urls: [URL], visual: Bool = false, deep: Bool = false,
                     progress: @Sendable (String) async -> Void = { _ in }) async throws -> Self {
        var result = Self()
        var files: [DuplicateFile] = []
        var seen = Set<URL>()
        for url in urls where !MediaQueue.isCamera(url) && !MediaQueue.isAudio(url) && seen.insert(url.standardizedFileURL).inserted {
            try Task.checkCancellation()
            if let file = DuplicateFile(url) { files.append(file) } else { result.skipped += 1 }
        }
        result.videoCount = files.count
        var buckets = Dictionary(grouping: files, by: \.size).values.filter { $0.count > 1 }
        for sample in [true, false] {
            var next: [[DuplicateFile]] = []
            let total = buckets.reduce(0) { $0 + $1.count }
            var completed = 0
            for bucket in buckets {
                var byHash: [Data: [DuplicateFile]] = [:]
                for file in bucket {
                    try Task.checkCancellation()
                    completed += 1
                    if completed == 1 || completed % (sample ? 100 : 10) == 0 {
                        await progress("\(sample ? "Sampling" : "Hashing") \(completed) of \(total)…")
                    }
                    do { byHash[try file.digest(sampleOnly: sample), default: []].append(file) }
                    catch { try Task.checkCancellation(); result.skipped += 1 }
                }
                next.append(contentsOf: byHash.values.filter { $0.count > 1 })
            }
            buckets = next
        }
        await progress("Comparing files byte by byte…")
        for bucket in buckets {
            try Task.checkCancellation()
            let reference = bucket[0]
            var matches = [reference]
            for file in bucket.dropFirst() {
                do {
                    if try reference.matches(file) { matches.append(file) }
                    else { result.skipped += 1 }
                } catch { try Task.checkCancellation(); result.skipped += 1 }
            }
            guard matches.count > 1, matches.allSatisfy(\.unchanged) else { continue }
            result.verified.append(DuplicateGroup(files: matches))
        }
        result.verified.sort { $0.possibleSavings > $1.possibleSavings }
        guard visual else { return result }
        // Each exact set contributes only one candidate to the visual pass.
        let redundant = Set(result.verified.flatMap { $0.files.dropFirst().map(\.url) })
        let candidates = files.filter { !redundant.contains($0.url) }
        result.deepVisual = deep
        result.visualCandidates = candidates.count
        var index = DuplicateFingerprintIndex()
        if deep { try index.enableDeepScan() }
        for (i, file) in candidates.enumerated() {
            try Task.checkCancellation()
            await progress("Checking visual similarity · \(i + 1) of \(candidates.count)…")
            let sample: DuplicateFingerprint
            do { sample = try await DuplicateFingerprintCache.shared.read(file) }
            catch {
                try Task.checkCancellation()
                result.unavailableSamples += 1
                continue
            }
            // A disk error must not masquerade as an inconclusive video sample.
            try index.insert(file, sample: sample)
        }
        try Task.checkCancellation()
        result.suggestions = try index.groups()
        return result
    }
}
