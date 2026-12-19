// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Synchronization

/// One cache per Edit profile. No media or project directories are enumerated.
/// Cleanup requires an intact, single-link file with our private provenance
/// attached to the same inode. A name, path or extension is never sufficient.
actor NLEProxyCache {
    enum Failure: LocalizedError {
        case busy, directory, space, quota, unsupported
        var errorDescription: String? {
            switch self {
            case .busy: "Wait for the current cache operation."
            case .directory: "Check access to the private proxy cache."
            case .space: "Free more disk space. VideoNest keeps 1 GiB in reserve."
            case .quota: "Clear unused proxies or raise the proxy cache limit."
            case .unsupported: "Use a video without transparency. Preview will keep using the original."
            }
        }
    }

    static let reserve: Int64 = 1 << 30
    static let defaultLimit = 10
    private static let attribute = "app.humblemeteor.videonest.proxy.v1"
    private static let pins = Mutex<[UUID: Set<String>]>([:])
    static func protect(_ urls: [URL], owner: UUID) {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        pins.withLock { $0[owner] = paths.isEmpty ? nil : paths }
    }

    struct Stats: Sendable {
        let bytes, free: Int64
        let count: Int
    }
    private struct Receipt: Codable {
        let name: String
        let inode: UInt64
        let bytes: Int64
        let fingerprint: String
        let source: URL
        let original: String
    }
    private let directory: URL
    private let capacity: @Sendable (URL) throws -> Int64
    private var working = false

    init(directory: URL, capacity: @escaping @Sendable (URL) throws -> Int64 = NLEProxyCache.freeSpace) {
        self.directory = directory
        self.capacity = capacity
    }

    private static func freeSpace(_ url: URL) throws -> Int64 {
        guard let free = try url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        else { throw Failure.directory }
        return Int64(free)
    }

    private func contents() throws -> [URL] {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard directory.isFileURL, lstat(directory.path, &st) == 0,
              st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid(), st.st_mode & 0o022 == 0
        else { throw Failure.directory }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "mov" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
        }
    }

    func stats() throws -> Stats {
        var bytes: Int128 = 0, count = 0
        for url in try contents() {
            if let identity = NLEImport.identity(url) {
                bytes += Int128(identity[2])
                count += 1
            }
        }
        return Stats(bytes: Int64(clamping: bytes), free: try capacity(directory), count: count)
    }

    static func estimate(_ source: NLESource) -> Int64 {
        // Target 1.6 Mbit/s plus a 25% margin, sample table and mux overhead.
        let seconds = Int128(max(0, source.duration)) / Int128(NLETime.scale) + 1
        return Int64(clamping: seconds * 250_000 + Int128(source.presentationTimes.count) * 32 + 1_048_576)
    }

    private func tag(_ url: URL, destination: URL, source: NLESource, hash: String) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.directory }
        defer { close(fd) }
        var st = stat()
        guard let original = source.fingerprint, fstat(fd, &st) == 0,
              st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else { throw Failure.directory }
        let receipt = Receipt(name: destination.lastPathComponent, inode: st.st_ino, bytes: st.st_size,
                              fingerprint: hash, source: source.url, original: original)
        let data = try JSONEncoder().encode(receipt)
        guard data.count <= 8192, data.withUnsafeBytes({
            fsetxattr(fd, Self.attribute, $0.baseAddress, $0.count, 0, XATTR_CREATE)
        }) == 0 else { throw Failure.directory }
    }

    /// Keep a detached proxy if its original can no longer be reconstructed.
    /// Pin checks and unlink share a lock with Edit's preview reservations.
    func clear(active: @Sendable () -> [URL]) throws -> Int {
        guard !working else { throw Failure.busy }
        working = true
        defer { working = false }
        var removed = 0
        for url in try contents() {
            try Task.checkCancellation()
            guard let before = NLEImport.identity(url) else { continue }
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var st = stat(), bytes = [UInt8](repeating: 0, count: 8192)
            let n = fgetxattr(fd, Self.attribute, &bytes, bytes.count, 0, 0)
            guard n > 0, fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  let tag = try? JSONDecoder().decode(Receipt.self, from: Data(bytes.prefix(n))),
                  tag.name == url.lastPathComponent, tag.inode == st.st_ino, tag.bytes == st.st_size,
                  tag.source.isFileURL, tag.source.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
                  tag.fingerprint == (try? NLEMedia.fingerprint(url)),
                  tag.original == (try? NLEMedia.fingerprint(tag.source)) else { continue }
            try Task.checkCancellation()
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            if Self.pins.withLock({ users in
                guard !users.values.contains(where: { $0.contains(path) || $0.contains(url.standardizedFileURL.path) }),
                      !active().contains(where: { $0.standardizedFileURL.resolvingSymlinksInPath().path == path }),
                      before == NLEImport.identity(url) else { return false }
                return unlink(url.path) == 0
            }) { removed += 1 }
        }
        return removed
    }

    func generate(_ source: NLESource, limit: Int64,
                  progress: @escaping @Sendable (Double) async -> Void = { _ in }) async throws -> NLEVariant {
        guard !working else { throw Failure.busy }
        working = true
        defer { working = false }
        try Task.checkCancellation()
        guard source.isStill != true, source.audioOnly != true, !source.presentationTimes.isEmpty,
              let original = source.fingerprint else { throw Failure.unsupported }
        let initial = try stats(), estimate = Self.estimate(source)
        guard limit >= initial.bytes, estimate <= limit - initial.bytes else { throw Failure.quota }
        guard initial.free >= Self.reserve, estimate <= initial.free - Self.reserve else { throw Failure.space }
        try await NLEMedia.verify(source)
        let destination = directory.appendingPathComponent(UUID().uuidString + ".mov")
        let output = try MovieDestination(destination, extension: "mov")
        let staged = output.temporary
        let space = capacity, root = directory
        let check: @Sendable () throws -> Void = {
            guard try space(root) >= Self.reserve else { throw Failure.space }
            if let size = NLEImport.identity(staged)?[2], size > limit - initial.bytes { throw Failure.quota }
        }
        try await NLEProxyWriter.write(source, to: staged, check: check, progress: progress)
        try output.seal()
        let preview = try await NLEImport.scan(staged)
        guard let hash = preview.fingerprint, preview.duration == source.duration,
              preview.presentationTimes == source.presentationTimes else { throw NLEImport.Failure.proxy }
        try await NLEProxyWriter.checkLayout(source, preview)
        try await NLEMedia.verify(source)
        try Task.checkCancellation()
        try check()
        let variant = NLEVariant(kind: .proxy, url: destination, originalFingerprint: original,
            fingerprint: hash, duration: source.duration, segments: [
                .init(originalStart: 0, originalEnd: source.duration, copyStart: 0)
            ])
        guard variant.valid(for: source) else { throw NLEImport.Failure.proxy }
        try tag(staged, destination: destination, source: source, hash: hash)
        try output.publish()
        return variant
    }
}
