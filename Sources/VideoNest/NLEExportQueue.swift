// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Darwin
import Foundation

/// One serial worker independent of the window and editor. Merely launching
/// Player neither opens the journal nor restarts a previously interrupted job.
actor NLEExportQueue {
    @MainActor static let shared = NLEExportQueue(directory: ReviewStore.storageDirectory)
    nonisolated static func activeSources() -> [NLESource] {
        NLEExportJob.reservedSources()
    }

    enum Failure: LocalizedError {
        case journal, capacity, conflict(String), folder, uncertain(String), space, busy
        var errorDescription: String? {
            switch self {
            case .journal: "The export queue journal could not be verified. No jobs were started."
            case .capacity: "Clear finished exports or use a smaller batch. The queue holds 10,000 files and 64 MiB of plans."
            case .conflict(let name): "The name “\(name)” is already reserved. Choose another filename."
            case .folder: "The export folder is unavailable or has been replaced. Choose a new destination."
            case .uncertain(let name): "Review “\(name)”. This file does not match the verified copy. No files were replaced."
            case .space: "Insufficient free space at the destination. Free space or change the destination, then resume."
            case .busy: "Stop the current export or pause between files before changing the queue."
            }
        }
    }

    private struct Receipt: Codable, Equatable, Sendable {
        let stamp: NLERevisionFile.Stamp
        let sha256: String
        static func stamp(_ url: URL) throws -> NLERevisionFile.Stamp {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw Failure.uncertain(url.lastPathComponent) }
            return try .init(info)
        }
        @concurrent static func read(_ url: URL) async throws -> Self {
            let before = try stamp(url)
            let hash = try NLEMedia.fingerprint(url)
            guard try stamp(url) == before else { throw Failure.uncertain(url.lastPathComponent) }
            return .init(stamp: before, sha256: hash)
        }
    }

    private struct Item: Codable, Sendable {
        let id: UUID
        var destination: URL
        var folder: [Int64]
        let range: Range<Int64>
        let estimate: Int64
        var fileBytes: Int64?
        var receipt: Receipt?
        var done = false
        var error: String?
        var interrupted: Bool?
    }
    private struct Batch: Codable, Sendable {
        let id: UUID
        let sequence: UUID
        let name: String
        let options: NLEExportOptions
        let inputs: Set<UUID>
        var frozen: NLEProject?
        var items: [Item]
    }
    private struct Journal: Codable {
        // Frozen projects can contain 8.0 effects and source intervals.
        var version = 2
        var batches: [Batch] = []
    }

    struct Row: Identifiable, Sendable {
        let id: UUID
        let batch: UUID
        let name: String
        let destination: URL
        let mode: String
        let done: Bool
        let error: String?
        let interrupted: Bool
        let prepared: Bool
        let estimate: Int64
        let bytes: Int64?
    }
    struct Snapshot: Sendable {
        var rows: [Row] = []
        var paused = false
        var current: UUID?
        var fraction: Double = 0
        var secondsLeft: Double?
        var freeBytes: Int64?
        var error: String?
    }

    private let owner = UUID()
    private let file: URL
    private let free: @Sendable (URL) -> Int64?
    private var revision: NLERevision?
    private var batches: [Batch] = []
    private var loaded = false
    private var paused = false
    private var problem: String?
    private var worker: Task<Void, Never>?
    private var running: NLEExportJob?
    private var current: UUID?
    private var started = 0.0

    init(directory: URL, freeBytes: @escaping @Sendable (URL) -> Int64? = { url in
        let values = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }) {
        file = Self.journalURL(directory)
        free = freeBytes
    }

    nonisolated static func journalURL(_ directory: URL) -> URL {
        directory.appendingPathComponent("Export Queue", isDirectory: true)
            .appendingPathComponent("ExportQueue.vnqueue")
    }

    /// Does not instantiate the worker, create a directory, or resume a job.
    nonisolated static func protectedSources(_ url: URL) throws -> (NLERevisionFile.Stamp, Set<URL>) {
        let (bytes, stamp) = try NLERevisionFile(url, index: true).read(limit: NLEDocument.payloadLimit)
        var urls = Set<URL>()
        for batch in try decoded(bytes).batches where batch.items.contains(where: { !$0.done }) {
            try Task.checkCancellation()
            guard let frozen = batch.frozen else { throw Failure.journal }
            let inputs = frozen.sources.filter { batch.inputs.contains($0.id) }
            guard Set(inputs.map(\.id)) == batch.inputs else { throw Failure.journal }
            urls.formUnion(inputs.map(\.url))
        }
        return (stamp, urls)
    }

    deinit {
        NLEExportJob.reserve([], owner: owner)
    }

    private static func folder(_ url: URL) throws -> [Int64] {
        var info = stat()
        guard stat(url.deletingLastPathComponent().path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR
        else { throw Failure.folder }
        return [Int64(info.st_dev), Int64(bitPattern: info.st_ino)]
    }

    private func reserve() {
        let inputs = batches.flatMap { batch in
            batch.frozen?.sources.filter { batch.inputs.contains($0.id) } ?? []
        }
        NLEExportJob.reserve(inputs, owner: owner)
    }

    private func prepare() throws {
        let dir = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw Failure.journal }
    }

    private func remember(_ data: Data, _ stamp: NLERevisionFile.Stamp) {
        revision = NLERevision(id: UUID(), url: file, projectID: owner, isDraft: false, previousID: nil,
                               stamp: stamp, checksum: Data(SHA256.hash(data: data)))
    }

    private nonisolated static func decoded(_ data: Data) throws -> Journal {
        guard data.count > 32, data.suffix(32).elementsEqual(SHA256.hash(data: data.dropLast(32))),
              let journal = try? JSONDecoder().decode(Journal.self, from: data.dropLast(32)),
              [1, 2, 3].contains(journal.version) else { throw Failure.journal }
        var ids = Set<UUID>()
        for batch in journal.batches {
            if let project = batch.frozen { try NLEDocument.validate(project) }
            for item in batch.items {
                guard ids.insert(item.id).inserted, ids.count <= 10_000, item.destination.isFileURL,
                      item.done ? item.receipt != nil : batch.frozen != nil,
                      !item.range.isEmpty else { throw Failure.journal }
            }
        }
        return journal
    }

    private func load() throws {
        guard !loaded else { return }
        try prepare()
        var info = stat()
        if lstat(file.path, &info) != 0 {
            guard errno == ENOENT else { throw Failure.journal }
            loaded = true
            return
        }
        let (data, stamp) = try NLERevisionFile(file, index: true).read(limit: NLEDocument.payloadLimit)
        let journal = try Self.decoded(data)
        remember(data, stamp)
        batches = journal.batches
        paused = next() != nil
        loaded = true
        reserve()
    }

    /// Keep the live queue unchanged if the journal cannot be committed.
    private func save(_ updated: [Batch]) throws {
        try prepare()
        // Do not let an older writer silently omit a mask in a queued job.
        let version = updated.contains { $0.frozen?.needsCreativeFormat == true } ? 3 : 2
        var data = try JSONEncoder().encode(Journal(version: version, batches: updated))
        guard data.count + 32 <= NLEDocument.payloadLimit,
              updated.reduce(0, { $0 + $1.items.count }) <= 10_000 else { throw Failure.capacity }
        data.append(contentsOf: SHA256.hash(data: data))
        let writer = try NLERevisionFile(file, writing: true, index: true)
        let stamp = try writer.publish(data, replacing: revision)
        remember(data, stamp)
        batches = updated
        reserve()
    }

    private func next() -> (Batch, Item)? {
        for batch in batches {
            if let item = batch.items.first(where: { !$0.done }) { return (batch, item) }
        }
        return nil
    }

    private func update(_ id: UUID, _ mutate: (inout Item) throws -> Void) throws {
        var copy = batches
        guard let b = copy.firstIndex(where: { $0.items.contains { $0.id == id } }),
              let i = copy[b].items.firstIndex(where: { $0.id == id }) else { throw Failure.journal }
        try mutate(&copy[b].items[i])
        if copy[b].items.allSatisfy(\.done) { copy[b].frozen = nil }
        try save(copy)
    }

    private static func key(_ url: URL) -> String {
        NLEReference.key(url).decomposedStringWithCanonicalMapping.lowercased()
    }

    @discardableResult
    func enqueue(_ job: NLEExportJob) throws -> UUID {
        try load()
        let plan = job.parts
        var options = job.options
        if plan.count > 1 { options.ranges = [] }
        guard !plan.isEmpty, let sequence = job.project.sequences.first(where: { $0.id == job.sequenceID })
        else { throw Failure.journal }
        try NLEDocument.validate(job.project)
        var targets = Set(batches.flatMap { $0.items.filter { !$0.done }.map { Self.key($0.destination) } })
        let items: [Item] = try plan.map { part in
            guard targets.insert(Self.key(part.destination)).inserted else {
                throw Failure.conflict(part.destination.lastPathComponent)
            }
            let spans = options.ranges.isEmpty ? [part.range] : options.ranges
            let seconds = spans.reduce(0.0) { $0 + Double($1.upperBound - $1.lowerBound) / Double(NLETime.scale) }
            let sound = sequence.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
            let bytes = options.estimatedBytes(seconds: seconds, format: sequence.settings, hasAudio: sound)
            let reserved = bytes + bytes / 20
            return Item(id: UUID(), destination: part.destination, folder: try Self.folder(part.destination),
                        range: part.range, estimate: reserved, fileBytes: bytes)
        }
        let batch = Batch(id: UUID(), sequence: job.sequenceID, name: sequence.name, options: options,
                          inputs: Set(job.sources.map(\.id)), frozen: job.project, items: items)
        try save(batches + [batch])
        startWorker()
        return batch.id
    }

    func pause() throws { try load(); paused = true }

    func stop() async throws {
        try pause()
        await running?.cancel()
    }

    func resume() throws {
        try load()
        guard worker == nil else { throw Failure.busy }
        problem = nil
        paused = false
        startWorker()
    }

    func redirect(_ id: UUID, to url: URL) throws {
        try load()
        guard worker == nil else { throw Failure.busy }
        let target = url.standardizedFileURL
        var info = stat()
        guard target.isFileURL, batches.contains(where: { batch in
                  batch.options.mode.fileExtension == target.pathExtension.lowercased() &&
                  batch.items.contains { $0.id == id }
              }),
              lstat(target.path, &info) != 0, errno == ENOENT,
              !batches.contains(where: { $0.items.contains { !$0.done && Self.key($0.destination) == Self.key(target) } })
        else { throw Failure.conflict(url.lastPathComponent) }
        try update(id) { item in
            guard !item.done else { throw Failure.busy }
            item.destination = target
            item.folder = try Self.folder(target)
            item.receipt = nil
            item.error = nil
            item.interrupted = nil
        }
        problem = nil
    }

    func remove(_ batchID: UUID? = nil) throws {
        try load()
        guard worker == nil else { throw Failure.busy }
        let kept = batches.filter { batch in
            if let batchID { return batch.id != batchID }
            return batch.frozen != nil
        }
        try save(kept)
        if next() == nil { paused = false }
        problem = nil
    }

    private func startWorker() {
        guard !paused, worker == nil, next() != nil else { return }
        worker = Task(priority: .utility) { await self.process() }
    }

    private func process() async {
        defer {
            worker = nil
            running = nil
            current = nil
            if next() == nil { paused = false }
        }
        while !paused, let (batch, item) = next() {
            started = ProcessInfo.processInfo.systemUptime
            current = item.id
            do {
                try await export(batch, item)
                running = nil
            } catch {
                paused = true
                let message = error is CancellationError ? "Stopped. Resume to restart this file." : error.localizedDescription
                problem = message
                do {
                    try update(item.id) {
                        $0.error = message
                        $0.interrupted = error is CancellationError
                    }
                }
                catch { problem = message + " " + error.localizedDescription }
            }
        }
    }

    private func export(_ batch: Batch, _ item: Item) async throws {
        let url = item.destination
        guard try Self.folder(url) == item.folder, let project = batch.frozen else { throw Failure.folder }
        var info = stat()
        if lstat(url.path, &info) == 0 {
            // A crash between exclusive rename and journal completion is
            // recoverable only with the verified inode AND full content hash.
            guard let receipt = item.receipt, let actual = try? await Receipt.read(url), actual == receipt
            else { throw Failure.uncertain(url.lastPathComponent) }
            try confirm(item.id, url)
            return
        }
        guard errno == ENOENT else { throw Failure.folder }
        if let available = free(url), available < item.estimate + 1_048_576 { throw Failure.space }
        if item.receipt != nil || item.error != nil {
            try update(item.id) { $0.receipt = nil; $0.error = nil; $0.interrupted = nil }
        }
        let job = try NLEExportJob(project: project, sequenceID: batch.sequence, to: url, range: item.range,
                                   separate: false, options: batch.options)
        running = job
        try await job.setBeforePublish { [weak self] temporary in
            guard let self else { throw Failure.journal }
            let verified = try await Receipt.read(temporary)
            try await self.stage(item.id, verified)
        }
        try await job.start()
        _ = try await job.wait()
        #if NLE_QUEUE_TEST
        if ProcessInfo.processInfo.environment["VN_QUEUE_CRASH_AT"] == url.lastPathComponent { _exit(91) }
        #endif
        try confirm(item.id, url)
    }

    private func stage(_ id: UUID, _ receipt: Receipt) throws {
        try update(id) { item in
            guard try Self.folder(item.destination) == item.folder else { throw Failure.folder }
            item.receipt = receipt
        }
    }

    private func confirm(_ id: UUID, _ url: URL) throws {
        try update(id) { item in
            guard try Self.folder(url) == item.folder, try Receipt.stamp(url) == item.receipt?.stamp
            else { throw Failure.uncertain(url.lastPathComponent) }
            item.done = true
            item.error = nil
            item.interrupted = nil
        }
    }

    func snapshot() async throws -> Snapshot {
        try load()
        let observed = running
        let status = await observed?.status
        var result = Snapshot()
        result.rows = batches.flatMap { batch in
            batch.items.map { item in
                Row(id: item.id, batch: batch.id, name: batch.name, destination: item.destination,
                    mode: batch.options.mode.rawValue, done: item.done, error: item.error,
                    interrupted: item.interrupted == true, prepared: item.receipt != nil, estimate: item.fileBytes ?? Int64(Double(item.estimate) / 1.05), bytes: item.receipt?.stamp.size)
            }
        }
        result.paused = paused
        result.current = current
        result.error = problem
        if let item = next()?.1 { result.freeBytes = free(item.destination) }
        if observed === running, case .running(let fraction) = status {
            result.fraction = fraction
            if fraction > 0.001 {
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                result.secondsLeft = elapsed * (1 - fraction) / fraction
            }
        }
        return result
    }
}
