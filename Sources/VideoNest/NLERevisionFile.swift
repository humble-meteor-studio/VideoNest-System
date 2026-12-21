// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Darwin
import Foundation

/// Pin the destination directory. Writers cooperate through the directory
/// lock. Also compare the old inode and contents after an atomic exchange
/// so an uncoordinated replacement cannot be silently discarded.
final class NLERevisionFile {
    typealias Failure = NLEDocument.Failure
    struct Stamp: Equatable, Sendable, Codable {
        let device: dev_t
        let inode: ino_t
        let size, seconds, nanoseconds: Int64

        init(_ file: stat) throws {
            guard file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1 else { throw Failure.conflict }
            device = file.st_dev
            inode = file.st_ino
            size = file.st_size
            seconds = Int64(file.st_mtimespec.tv_sec)
            nanoseconds = Int64(file.st_mtimespec.tv_nsec)
        }
    }

    private let directory: Int32
    private let name: String
    private let writing: Bool

    init(_ url: URL, writing: Bool = false, index: Bool = false) throws {
        let leaf = url.lastPathComponent
        guard url.isFileURL, !url.hasDirectoryPath, !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              url.query == nil, url.fragment == nil, !leaf.contains("/"),
              index ? ["Recent.json", "Scenes.vnscenes", "Library.vnindex", "SourceSearch.vnindex", "Feedback.vnindex", "ExportQueue.vnqueue"].contains(leaf) : url.pathExtension.lowercased() == NLEDocument.ext
        else { throw Failure.invalid }
        let parent = url.deletingLastPathComponent()
        let fd = Darwin.open(parent.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.write }
        if writing && flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            throw Failure.conflict
        }
        self.writing = writing
        directory = fd
        name = leaf
    }

    deinit { close(directory) }

    private func inspect(_ leaf: String) throws -> Stamp {
        var info = stat()
        guard fstatat(directory, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.conflict }
        return try Stamp(info)
    }

    func read(limit: Int = NLEDocument.maxBytes, leaf: String? = nil) throws -> (Data, Stamp) {
        let leaf = leaf ?? name
        let fd = openat(directory, leaf, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.conflict }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Failure.conflict }
        let stamp = try Stamp(info)
        guard stamp.size <= limit else { throw Failure.capacity }
        guard stamp.size > 0, let data = try handle.read(upToCount: Int(stamp.size) + 1),
              data.count == stamp.size, try inspect(leaf) == stamp else { throw Failure.invalid }
        return (data, stamp)
    }

    func verified(_ prior: NLERevision, leaf: String? = nil) throws -> Data {
        guard try inspect(leaf ?? name) == prior.stamp else { throw Failure.conflict }
        let (data, stamp) = try read(leaf: leaf)
        guard prior.stamp == stamp, prior.checksum.elementsEqual(SHA256.hash(data: data)) else {
            throw Failure.conflict
        }
        return data
    }

    private func stage(_ data: Data, at leaf: String) throws -> Stamp {
        let fd = openat(directory, leaf, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.write }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_size == data.count else { throw Failure.write }
            let stamp = try Stamp(info)
            guard try inspect(leaf) == stamp else { throw Failure.conflict }
            return stamp
        } catch {
            unlinkat(directory, leaf, 0)
            throw error
        }
    }

    func publish(_ bytes: Data, replacing prior: NLERevision?) throws -> Stamp {
        guard writing else { throw Failure.write }
        let temporary = ".vn-recovery-\(UUID()).\(NLEDocument.ext)"
        let stamp = try stage(bytes, at: temporary)
        var disposable: Stamp? = stamp
        defer {
            if let disposable, (try? inspect(temporary)) == disposable { unlinkat(directory, temporary, 0) }
        }
        try Task.checkCancellation()
        if let prior {
            guard try inspect(name) == prior.stamp else { throw Failure.conflict }
        }
        #if NLE_REVISION_TEST
        if ProcessInfo.processInfo.environment["VN_ABORT_BEFORE_PUBLICATION"] == "1" { _exit(73) }
        #endif
        guard renameatx_np(directory, temporary, directory, name,
                           UInt32(prior == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
            throw errno == EEXIST || errno == ENOENT ? Failure.conflict : Failure.write
        }
        disposable = nil
        if let prior {
            do {
                _ = try verified(prior, leaf: temporary)
                guard try inspect(name) == stamp else { throw Failure.interrupted }
                disposable = prior.stamp
            } catch {
                // Never delete a displaced foreign document. If the destination
                // changed a second time, leave the recovery file beside it.
                guard (try? inspect(name)) == stamp,
                      renameatx_np(directory, temporary, directory, name, UInt32(RENAME_SWAP)) == 0 else {
                    throw Failure.interrupted
                }
                disposable = stamp
                throw Failure.conflict
            }
        }
        guard fsync(directory) == 0, try inspect(name) == stamp else { throw Failure.interrupted }
        return stamp
    }

    func retire(_ revision: NLERevision) throws {
        guard writing, revision.isDraft else { throw Failure.conflict }
        _ = try verified(revision)
        let retired = ".vn-retired-\(UUID()).\(NLEDocument.ext)"
        guard renameatx_np(directory, name, directory, retired, UInt32(RENAME_EXCL)) == 0 else {
            throw Failure.conflict
        }
        do {
            _ = try verified(revision, leaf: retired)
            guard unlinkat(directory, retired, 0) == 0 else { throw Failure.write }
        } catch {
            guard renameatx_np(directory, retired, directory, name, UInt32(RENAME_EXCL)) == 0 else {
                throw Failure.interrupted
            }
            throw error
        }
    }
}
