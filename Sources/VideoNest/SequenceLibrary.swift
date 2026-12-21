// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// The saved record is authoritative. Thumbnail data, search text, availability
/// and project usage are disposable. No directory is scanned during playback.
struct SequenceLibrary: Sendable {
    struct Group: Codable, Equatable, Identifiable, Sendable {
        enum Kind: String, Codable { case folder, collection }
        var id = UUID()
        let kind: Kind
        var name: String
    }

    struct Item: Identifiable, Codable, Equatable, Sendable {
        var id = UUID()
        var url: URL
        var identity: MediaIdentity?
        var fingerprint: String?
        var folder: UUID?
        var collections = Set<UUID>()
        var favorite = false
        var rating = 0

        var name: String { url.lastPathComponent }
        var movie: Bool { EditMedia.supportsReference(url) }
        var image: Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
        var available: Bool {
            guard let identity else { return false }
            return (try? MediaIdentity(url)) == identity
        }
    }

    struct Record: Codable, Equatable, Sendable {
        var version = 1
        var id = UUID()
        var roots = Set<URL>()
        var items = [Item]()
        var groups = [Group]()

        func validate() throws {
            let folders = Set(groups.filter { $0.kind == .folder }.map(\.id))
            let collections = Set(groups.filter { $0.kind == .collection }.map(\.id))
            guard version == 1, folders.union(collections).count == groups.count,
                  groups.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  Set(items.map(\.id)).count == items.count,
                  Set(items.map { NLEReference.key($0.url) }).count == items.count,
                  roots.allSatisfy(SequenceLibrary.local),
                  items.allSatisfy({ SequenceLibrary.local($0.url) && (0...5).contains($0.rating) &&
                      $0.collections.isSubset(of: collections) && ($0.folder.map(folders.contains) ?? true) })
            else { throw Issue("The library is damaged or uses an unknown version. No changes were saved.") }
        }
    }

    typealias Issue = SequenceImport.Issue

    struct Row: Identifiable, Sendable {
        var id: UUID { item.id }
        let item: Item
        let available: Bool
        let uses: [String]
        let search: String
    }

    enum Filter: String, CaseIterable {
        case all = "All Media", unrated = "Unrated", favorites = "Favorites", used = "Used in Project", unused = "Unused", missing = "Missing or Changed"
    }

    var record = Record()
    private(set) var rows = [Row]()
    private(set) var skipped = 0
    private var revision: NLERevision?

    init() {}

    private static func local(_ url: URL) -> Bool {
        url.isFileURL && url.baseURL == nil && url.path.hasPrefix("/") && !url.path.utf8.contains(0) &&
            url.query == nil && url.fragment == nil && (url.host().map { $0.isEmpty || $0 == "localhost" } ?? true)
    }

    private static func supported(_ url: URL) -> Bool {
        EditMedia.supportsReference(url) || MediaQueue.isAudio(url) ||
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    @concurrent static func thumbnail(_ url: URL) async -> CGImage? {
        guard !Task.isCancelled, let source = NLEImport.imageSource(url) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0,
            [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480,
             kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    private static func location(_ directory: URL) -> URL {
        directory.appendingPathComponent("NLE Projects/Library.vnindex")
    }

    static func load(directory: URL) throws -> Self {
        let url = location(directory)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT else { throw NLEDocument.Failure.privateFolder }
            return Self()
        }
        let (bytes, stamp) = try NLERevisionFile(url, index: true).read(limit: NLEDocument.payloadLimit)
        let data = bytes.dropLast(32)
        guard !data.isEmpty, bytes.suffix(32).elementsEqual(SHA256.hash(data: data)) else {
            throw Issue("The library checksum failed. No changes were saved.")
        }
        var result = Self()
        result.record = try JSONDecoder().decode(Record.self, from: data)
        try result.record.validate()
        result.revision = NLERevision(id: result.record.id, url: url, projectID: result.record.id, isDraft: false,
                                      previousID: nil, stamp: stamp, checksum: Data(SHA256.hash(data: bytes)))
        return result
    }

    mutating func save(directory: URL) throws {
        try record.validate()
        let url = Self.location(directory)
        guard revision.map({ $0.url == url }) ?? true else { throw NLEDocument.Failure.conflict }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw NLEDocument.Failure.privateFolder }
        var bytes = try JSONEncoder().encode(record)
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        guard bytes.count <= NLEDocument.payloadLimit else { throw Issue("The library record exceeds 64 MiB.") }
        let file = try NLERevisionFile(url, writing: true, index: true)
        if let revision { _ = try file.verified(revision) }
        let stamp = try file.publish(bytes, replacing: revision)
        revision = NLERevision(id: record.id, url: url, projectID: record.id, isDraft: false, previousID: nil,
                               stamp: stamp, checksum: Data(SHA256.hash(data: bytes)))
    }

    /// The caller opts in to each recursive root. Never follow a symlink.
    mutating func include(_ urls: [URL], hash: Bool = false) throws {
        skipped = 0
        var known = Set(record.items.map { NLEReference.key($0.url) })
        for url in urls {
            try Task.checkCancellation()
            var info = stat()
            guard Self.local(url), lstat(url.path, &info) == 0 else { skipped += 1; continue }
            var candidates = [URL]()
            if info.st_mode & S_IFMT == S_IFDIR {
                record.roots.insert(url)
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey]
                var pending = [url]
                while let folder = pending.popLast() {
                    try Task.checkCancellation()
                    guard let children = try? FileManager.default.contentsOfDirectory(at: folder,
                        includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) else { skipped += 1; continue }
                    for child in children {
                        try Task.checkCancellation()
                        guard let attrs = try? child.resourceValues(forKeys: keys), attrs.isSymbolicLink != true else { continue }
                        if attrs.isDirectory == true && attrs.isPackage != true { pending.append(child) }
                        else if attrs.isRegularFile == true && Self.supported(child) { candidates.append(child) }
                    }
                }
            } else { candidates = [url] }
            for file in candidates {
                try Task.checkCancellation()
                guard Self.supported(file), let stamp = try? MediaIdentity(file)
                else { skipped += 1; continue }
                guard known.insert(NLEReference.key(file)).inserted else { continue }
                let digest = hash ? try NLEMedia.fingerprint(file) : nil
                guard try MediaIdentity(file) == stamp else { throw NLEImport.Failure.changed }
                record.items.append(Item(url: file, identity: stamp, fingerprint: digest))
            }
        }
    }

    mutating func change(_ item: Item, _ edit: (inout Item) throws -> Void) throws {
        let index = record.items.firstIndex(where: { $0.id == item.id })
        var copy = index.map { record.items[$0] } ?? item
        guard copy.url == item.url else { throw NLEDocument.Failure.conflict }
        try edit(&copy)
        if let i = index { record.items[i] = copy }
        else { record.items.append(copy) }
    }

    mutating func rebuild(project: NLEProject, offline: Set<UUID>) throws {
        var items = record.items
        var ids = [String: Int]()
        var occupied = Set(items.map(\.id))
        for (i, item) in items.enumerated() { ids[NLEReference.key(item.url)] = i }
        var unavailable = Set<String>()
        var sourceKeys = [UUID: String]()
        for source in project.sources {
            let key = NLEReference.key(source.url)
            sourceKeys[source.id] = key
            if offline.contains(source.id) { unavailable.insert(key) }
            if let i = ids[key] {
                if items[i].fingerprint == nil { items[i].fingerprint = source.fingerprint }
            } else {
                ids[key] = items.count
                // A project may have been relinked, or its relink undone, in
                // another window. Keep earlier library decisions at their URL.
                var id = source.id
                if occupied.contains(id) {
                    id = rows.first(where: { NLEReference.key($0.item.url) == key })?.id ?? UUID()
                    if occupied.contains(id) { id = UUID() }
                }
                occupied.insert(id)
                items.append(Item(id: id, url: source.url, identity: try? MediaIdentity(source.url),
                                  fingerprint: source.fingerprint))
            }
        }
        var usage = [String: [String]]()
        for sequence in project.sequences {
            for track in sequence.tracks {
                for (i, clip) in track.clips.enumerated() {
                    guard let key = sourceKeys[clip.sourceID] else { continue }
                    let name = clip.name.isEmpty ? "Clip \(i+1)" : clip.name
                    let seconds = Double(clip.start) / Double(NLETime.scale)
                    let time = VisualTimeline.time(seconds, precise: true)
                    usage[key, default: []].append("\(sequence.name) · \(track.name) · \(name) · \(time)")
                }
            }
        }
        let labels = Dictionary(uniqueKeysWithValues: record.groups.map { ($0.id, $0.name) })
        rows = try items.map { item in
            try Task.checkCancellation()
            let key = NLEReference.key(item.url)
            let uses = usage[key] ?? []
            let groups = item.collections.compactMap { labels[$0] } + [item.folder.flatMap { labels[$0] } ?? ""]
            let text = ([item.url.path] + uses + groups).joined(separator: " ").lowercased()
            return Row(item: item, available: !unavailable.contains(key) && item.available, uses: uses, search: text)
        }.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
    }

    func results(query: String, filter: Filter, group: UUID?, stars: Int) -> [Row] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return rows.filter { row in
            guard row.item.rating >= stars, words.allSatisfy({ row.search.contains($0) }) else { return false }
            if let group, row.item.folder != group && !row.item.collections.contains(group) { return false }
            switch filter {
            case .all: return true
            case .favorites: return row.item.favorite
            case .unrated: return row.item.rating == 0 && !row.item.favorite
            case .used: return !row.uses.isEmpty
            case .unused: return row.uses.isEmpty
            case .missing: return !row.available
            }
        }
    }

    /// An imported file without a content digest may follow the same physical
    /// file on this volume. Cross-volume relinking always requires a known hash.
    mutating func relink(_ item: Item, to url: URL, project: NLEProject) throws -> NLEProject {
        let key = NLEReference.key(item.url)
        let target = NLEReference.key(url)
        guard Self.local(url), Self.supported(url) else { throw Issue("Choose a local media file.") }
        let existing = rows.first { $0.id != item.id && NLEReference.key($0.item.url) == target }
        if let existing {
            let other = existing.item
            guard existing.uses.isEmpty, !other.favorite, other.rating == 0, other.folder == nil,
                  other.collections.isEmpty, other.fingerprint == nil || item.fingerprint == other.fingerprint,
                  !project.sources.contains(where: { NLEReference.key($0.url) == target })
            else { throw Issue("The chosen file already has library decisions or project references.") }
        }
        let identity = try MediaIdentity(url)
        let digest = try NLEMedia.fingerprint(url)
        if let expected = item.fingerprint {
            guard digest == expected else { throw NLEImport.Failure.changed }
        } else if identity != item.identity {
            throw Issue("No saved hash for this copy. Locate the original on the same volume.")
        }
        var result = project
        for i in result.sources.indices where NLEReference.key(result.sources[i].url) == key {
            guard result.sources[i].fingerprint == digest else { throw NLEImport.Failure.changed }
            result.sources[i].url = url
            result.sources[i].portablePath = nil
        }
        guard try MediaIdentity(url) == identity else { throw NLEImport.Failure.changed }
        if let existing { record.items.removeAll { $0.id == existing.id } }
        try change(item) { $0.url = url; $0.identity = identity; $0.fingerprint = digest }
        return result
    }

    @concurrent static func append(_ item: Item, range: Range<Double>?, name: String,
                                   to project: NLEProject, sequence: Int, layer: Int, routing: NLETrackRouting? = nil) async throws -> NLEProject {
        guard item.available else { throw NLEImport.Failure.changed }
        var copy = project
        let source: NLESource
        if let known = project.sources.first(where: { NLEReference.key($0.url) == NLEReference.key(item.url) }) {
            try await NLEMedia.verify(known)
            source = known
        } else {
            source = try await NLEImport.scan(item.url)
            copy.sources.append(source)
        }
        guard item.fingerprint == nil || source.fingerprint == item.fingerprint else { throw NLEImport.Failure.changed }
        let sound = source.isStill == true ? false : try await !NLEImport.restrictedAsset(item.url)
            .loadTracks(withMediaType: .audio).isEmpty
        var current = copy.sequences[sequence]
        let v: Int?, a: Int?
        if let routing {
            (v, a) = try routing.resolve(in: current, video: source.audioOnly != true, audio: sound)
        } else {
            v = source.audioOnly == true ? nil : current.trackIndex(kind: .video, layer: layer)
            a = sound ? current.trackIndex(kind: .audio, layer: layer) : nil
            guard (v != nil || source.audioOnly == true), (!sound || a != nil), v != nil || a != nil
            else { throw Issue("Choose an unlocked target for each media type.") }
        }
        let start = [v, a].compactMap { $0 }.flatMap { current.tracks[$0].clips }.map(\.end).max() ?? 0
        let lo = range?.lowerBound ?? 0
        let hi = range?.upperBound ?? (source.isStill == true ? 5 : Double(source.duration) / Double(NLETime.scale))
        guard lo >= 0, lo < hi, hi <= Double(source.duration) / Double(NLETime.scale) + 0.000001,
              item.available else { throw Issue("The selected interval is outside the original.") }
        var part = NLEClip(sourceID: source.id, start: start, sourceIn: SequenceImport.ticks(lo),
                           sourceOut: min(SequenceImport.ticks(hi), source.duration), linkID: v != nil && a != nil ? UUID() : nil)
        part.name = name
        if let v { current.tracks[v].clips.append(part) }
        if let a { part.id = UUID(); current.tracks[a].clips.append(part) }
        copy.sequences[sequence] = current
        try Task.checkCancellation()
        try NLEDocument.validate(copy)
        return copy
    }
}

extension SequenceLibrary {
    enum Request: Sendable {
        case load, rebuild, refresh
        case include([URL], Bool), edit(Item), group(Group), verify(Item)
        case relink(Item, URL), append(Item, Range<Double>?, String)
    }

    /// Keep scans, source verification and atomic saves off the main actor.
    @concurrent func performing(_ request: Request, directory: URL, project: NLEProject,
                                offline: Set<UUID>, sequence: Int, layer: Int, routing: NLETrackRouting? = nil) async throws -> (Self, NLEProject?) {
        var next = self
        var edited: NLEProject?
        next.skipped = 0
        switch request {
        case .load:
            next = try Self.load(directory: directory)
        case .refresh: break
        case .rebuild: try next.include(Array(record.roots))
        case .include(let urls, let hash): try next.include(urls, hash: hash)
        case .edit(let item): try next.change(item) { $0 = item }
        case .group(let value): next.record.groups.append(value)
        case .verify(let item):
            guard item.available else { throw NLEImport.Failure.changed }
            let digest = try NLEMedia.fingerprint(item.url)
            guard item.available, item.fingerprint == nil || digest == item.fingerprint else { throw NLEImport.Failure.changed }
            try next.change(item) { $0.fingerprint = digest }
        case .relink(let item, let url):
            edited = try next.relink(item, to: url, project: project)
        case .append(let item, let range, let name):
            edited = try await Self.append(item, range: range, name: name, to: project, sequence: sequence, layer: layer, routing: routing)
        }
        try next.rebuild(project: edited ?? project, offline: offline)
        try Task.checkCancellation()
        if case .load = request { return (next, nil) }
        if next.record != record { try next.save(directory: directory) }
        return (next, edited)
    }
}
