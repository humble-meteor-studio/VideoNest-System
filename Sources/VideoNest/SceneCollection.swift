// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation

/// One local scene shelf. Adding a range reads only the selected file's
/// metadata. Opening it in Edit scans and fingerprints the selected sources.
struct SceneCollection: Sendable {
    struct Item: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let url: URL
        var name: String
        var start, end: Double
        fileprivate let stamp: CacheStamp
        fileprivate let identity: [Int64]
        var range: ReviewRange?
        var fingerprint: String?

        var duration: Double { end - start }
        var available: Bool { NLEImport.identity(url) == identity && CacheStamp(url) == stamp }

        // A representative frame belongs to this range, even when several
        // scenes come from the same file. Never fall back to a file poster.
        @concurrent func thumbnail() async -> CGImage? {
            guard !Task.isCancelled, available, let key = ReviewStore.identity(for: url),
                  let visual = VisualSource(url, identity: key), visual.stamp == stamp,
                  let reader = await VisualReader.open(visual), available else { return nil }
            let image = await reader.frame(at: start + duration / 2)
            guard !Task.isCancelled, available else { return nil }
            return image
        }

        fileprivate func validate() throws {
            guard SceneCollection.valid(url), stamp.size > 0, identity.count == 5,
                  identity[2] == stamp.size else { throw Failure.invalid }
            try SceneCollection.validate(name: name, start: start, end: end)
            if let range {
                guard range.valid, range.id == id, start == range.inTime.seconds,
                      end == range.outTime.seconds, fingerprint?.count == 64 else { throw Failure.invalid }
            }
        }
    }

    enum Failure: LocalizedError {
        case invalid, empty, range, name, changed(String)
        var errorDescription: String? {
            switch self {
            case .invalid: "The scene collection is damaged or uses an unsupported version."
            case .empty: "Add at least one scene before opening in Edit."
            case .range: "Choose an end time after the start within the original movie."
            case .name: "Enter a name for the scene or collection."
            case .changed(let name): "The original movie is missing or changed. Check “\(name)” before opening in Edit."
            }
        }
    }

    private struct Snapshot: Codable {
        let version: Int
        let id: UUID
        let name: String
        let scenes: [Item]
        let selected: UUID?
        let lastSource: URL?
        let lastSeconds: Double?
    }

    private var revision: NLERevision?
    private(set) var id = UUID()
    var name = "Scenes"
    private(set) var scenes: [Item] = []
    var selected: UUID?
    var lastSource: URL?
    var lastSeconds: Double?
    var duration: Double { scenes.reduce(0) { $0 + $1.duration } }

    var sourceURLs: [URL] {
        var seen = Set<URL>()
        return scenes.map(\.url).filter { seen.insert($0).inserted }
    }
    var summary: String {
        "\(sourceURLs.count) video\(sourceURLs.count == 1 ? "" : "s") · \(scenes.count) interval\(scenes.count == 1 ? "" : "s")"
    }

    init() {}

    /// Undo and redo retain the current on-disk revision token.
    mutating func restore(_ previous: SceneCollection) throws {
        guard previous.id == id else { throw Failure.invalid }
        let latest = revision
        self = previous
        revision = latest
    }

    func skipping(_ omitted: Set<UUID>) throws -> SceneCollection {
        var next = self
        next.scenes.removeAll { omitted.contains($0.id) }
        if let selected, omitted.contains(selected) { next.selected = next.scenes.first?.id }
        guard !next.scenes.isEmpty else { throw Failure.empty }
        return next
    }

    /// Relink only a user-picked identical movie. A matching name is insufficient.
    @concurrent func relink(_ id: UUID, to url: URL) async throws -> SceneCollection {
        let old = scenes[try index(id)]
        guard let hash = old.fingerprint, Self.valid(url), let identity = NLEImport.identity(url),
              let stamp = CacheStamp(url), try NLEMedia.fingerprint(url) == hash,
              NLEImport.identity(url) == identity else {
            throw SequenceImport.Issue("Choose an identical original. Name and duration alone cannot verify this source.")
        }
        var next = self
        for i in scenes.indices where scenes[i].url == old.url && scenes[i].fingerprint == hash {
            let scene = scenes[i]
            next.scenes[i] = Item(id: scene.id, url: url, name: scene.name, start: scene.start, end: scene.end,
                                  stamp: stamp, identity: identity, range: scene.range, fingerprint: hash)
        }
        if next.lastSource == old.url { next.lastSource = url }
        return next
    }

    mutating func setRange(_ range: ReviewRange, url: URL, name: String, fingerprint: String) throws {
        guard range.valid, fingerprint.count == 64 else { throw Failure.range }
        let start = range.inTime.seconds, end = range.outTime.seconds
        if let item = scenes.first(where: { $0.id == range.id }) {
            guard item.url == url, item.available else { throw Failure.changed(url.lastPathComponent) }
            try update(range.id, start: start, end: end, name: name)
        } else {
            _ = try add(url: url, start: start, end: end, name: name, id: range.id)
        }
        let i = try index(range.id)
        scenes[i].range = range
        scenes[i].fingerprint = fingerprint
        selected = range.id
    }

    private static func valid(_ url: URL) -> Bool {
        url.isFileURL && url.baseURL == nil && url.path.hasPrefix("/") && !url.hasDirectoryPath &&
        url.query == nil && url.fragment == nil && !url.path.utf8.contains(0) &&
        (url.host().map { $0.isEmpty || $0 == "localhost" } ?? true)
    }

    private static func validate(name: String, start: Double, end: Double) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.name }
        guard start >= 0, start < end, end < 100_000_000,
              SequenceImport.ticks(start) < SequenceImport.ticks(end) else { throw Failure.range }
    }

    private func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.name }
        let ids = Set(scenes.map(\.id))
        guard ids.count == scenes.count, selected.map(ids.contains) ?? true,
              lastSource.map(Self.valid) ?? true,
              lastSeconds.map({ $0 >= 0 && $0 < 100_000_000 }) ?? true else { throw Failure.invalid }
        guard scenes.count <= NLEDocument.clipLimit, duration <= 100_000_000 else { throw NLEDocument.Failure.capacity }
        for item in scenes { try item.validate() }
    }

    @discardableResult
    mutating func add(url: URL, start: Double, end: Double, name: String, id: UUID = UUID()) throws -> UUID {
        try Self.validate(name: name, start: start, end: end)
        guard scenes.count < NLEDocument.clipLimit, duration + (end - start) <= 100_000_000
        else { throw NLEDocument.Failure.capacity }
        guard Self.valid(url), let identity = NLEImport.identity(url), let stamp = CacheStamp(url),
              stamp.size > 0, NLEImport.identity(url) == identity else { throw Failure.changed(url.lastPathComponent) }
        let item = Item(id: id, url: url, name: name, start: start, end: end, stamp: stamp, identity: identity)
        scenes.append(item)
        selected = item.id
        return item.id
    }

    private func index(_ id: UUID) throws -> Int {
        guard let index = scenes.firstIndex(where: { $0.id == id }) else { throw Failure.invalid }
        return index
    }

    mutating func move(_ id: UUID, to index: Int) throws {
        let old = try self.index(id)
        guard scenes.indices.contains(index) else { throw Failure.invalid }
        let item = scenes.remove(at: old)
        scenes.insert(item, at: index)
    }

    mutating func update(_ id: UUID, start: Double, end: Double, name: String) throws {
        let i = try index(id)
        try Self.validate(name: name, start: start, end: end)
        guard duration - scenes[i].duration + (end - start) <= 100_000_000 else { throw NLEDocument.Failure.capacity }
        if scenes[i].start != start || scenes[i].end != end { scenes[i].range = nil }
        scenes[i].start = start
        scenes[i].end = end
        scenes[i].name = name
    }

    mutating func rename(_ id: UUID, to name: String) throws {
        let item = scenes[try index(id)]
        try update(id, start: item.start, end: item.end, name: name)
    }

    mutating func remove(_ id: UUID) throws {
        let i = try index(id)
        scenes.remove(at: i)
        if selected == id { selected = scenes.isEmpty ? nil : scenes[min(i, scenes.count - 1)].id }
    }

    @concurrent func makeProject() async throws -> NLEProject {
        try validate()
        guard !scenes.isEmpty else { throw Failure.empty }
        let segments = try scenes.enumerated().map { index, item -> EditTimeline.Clip in
            try Task.checkCancellation()
            guard item.available else { throw Failure.changed("\(index + 1) · \(item.name) · \(item.url.lastPathComponent)") }
            return .init(url: item.url, stamp: item.stamp, startSeconds: item.start, endSeconds: item.end)
        }
        var timeline = EditTimeline(segments[0], at: 0)
        timeline.replace(segments, at: 0)
        var project = try await SequenceImport.migrate(timeline)
        var sequence = project.sequences[0]
        sequence.name = name
        let pictures = sequence.tracks[0].clips
        guard pictures.count == scenes.count else { throw Failure.invalid }
        // Round each source boundary once. Only the accumulated exact duration
        // is rounded at each join, so fractional ticks cannot drift over edits.
        var cumulative = Decimal.zero
        var position: Int64 = 0
        let sources = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        var placements = [Int64: (Item, Int64, Int64)]()
        for (index, clip) in pictures.enumerated() {
            let item = scenes[index]
            try Task.checkCancellation()
            guard item.available else { throw Failure.changed("\(index + 1) · \(item.name) · \(item.url.lastPathComponent)") }
            guard clip.sourceOut == SequenceImport.ticks(item.end) else { throw Failure.range }
            guard let source = sources[clip.sourceID], source.url == item.url,
                  item.fingerprint == nil || item.fingerprint == source.fingerprint else {
                throw Failure.changed(item.url.lastPathComponent)
            }
            if let range = item.range {
                let pts = source.presentationTimes
                guard pts.indices.contains(range.last), pts[range.first] == clip.sourceIn,
                      (range.last + 1 < pts.count ? pts[range.last + 1] : source.duration) == clip.sourceOut
                else { throw Failure.range }
                cumulative += range.exactTicks
            } else {
                cumulative += Decimal(clip.duration)
            }
            var rounded = Decimal.zero
            NSDecimalRound(&rounded, &cumulative, 0, .plain)
            let end = NSDecimalNumber(decimal: rounded).int64Value
            guard end > position else { throw Failure.range }
            placements[clip.start] = (item, position, end - position)
            position = end
        }
        for track in sequence.tracks.indices {
            for i in sequence.tracks[track].clips.indices {
                let start = sequence.tracks[track].clips[i].start
                guard let (item, at, length) = placements[start] else { throw Failure.invalid }
                sequence.tracks[track].clips[i].name = item.name
                sequence.tracks[track].clips[i].start = at
                sequence.tracks[track].clips[i].duration = length
                sequence.tracks[track].clips[i].reviewRange = item.range
            }
        }
        project.sequences[0] = sequence
        try NLEDocument.validate(project)
        return project
    }

    static func location(in directory: URL) -> URL {
        directory.appendingPathComponent("NLE Projects/Scenes.vnscenes")
    }

    static func load(directory: URL) throws -> Self {
        let url = location(in: directory)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT else { throw NLEDocument.Failure.privateFolder }
            return Self()
        }
        let result = try read(url)
        result.register()
        return result
    }

    static func read(_ url: URL) throws -> Self {
        let file = try NLERevisionFile(url, index: true)
        let (bytes, stamp) = try file.read(limit: NLEDocument.payloadLimit)
        let data = bytes.dropLast(32)
        guard !data.isEmpty, bytes.suffix(32).elementsEqual(SHA256.hash(data: data)),
              let value = try? JSONDecoder().decode(Snapshot.self, from: data), (1...2).contains(value.version)
        else { throw Failure.invalid }
        var result = Self()
        result.id = value.id
        result.name = value.name
        result.scenes = value.scenes
        result.selected = value.selected
        result.lastSource = value.lastSource
        result.lastSeconds = value.lastSeconds
        try result.validate()
        result.revision = NLERevision(id: value.id, url: url, projectID: value.id, isDraft: false,
                                      previousID: nil, stamp: stamp, checksum: Data(SHA256.hash(data: bytes)))
        return result
    }

    mutating func save(directory: URL) throws {
        try validate()
        let url = Self.location(in: directory)
        guard revision.map({ $0.url == url }) ?? true else { throw NLEDocument.Failure.conflict }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw NLEDocument.Failure.privateFolder }
        let snapshot = Snapshot(version: 2, id: id, name: name, scenes: scenes, selected: selected,
                                lastSource: lastSource, lastSeconds: lastSeconds)
        var bytes = try JSONEncoder().encode(snapshot)
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        guard bytes.count <= NLEDocument.payloadLimit else { throw NLEDocument.Failure.capacity }
        let file = try NLERevisionFile(url, writing: true, index: true)
        if let revision { _ = try file.verified(revision) }
        let stamp = try file.publish(bytes, replacing: revision)
        revision = NLERevision(id: id, url: url, projectID: id, isDraft: false, previousID: nil,
                               stamp: stamp, checksum: Data(SHA256.hash(data: bytes)))
        register()
    }

    private func register() {
        SequenceDependencies.shared.setCollection(name: name, urls: scenes.map(\.url), owner: id)
    }
}
