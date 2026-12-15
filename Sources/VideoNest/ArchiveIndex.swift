// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AVFoundation
import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

struct ArchiveMetadata: Sendable, Codable {
    let duration: Double?
    let width: Int?
    let height: Int?
    let frameRate: Double?
    let size: Int64
    let modified: Date
    let videoCodecs: [String]
    let audioCodecs: [String]
    let hasAudio: Bool
    var hasSubtitles: Bool
}

struct LibrarySelection: Codable, Equatable, Sendable {
    var roots: [URL] = []
    var exclusions: [URL] = []
    var recursive = false
    var skipArchives = true
}

struct LibraryScan: Sendable {
    var files: [URL] = []
    var inaccessible = 0
    var unprobed = 0
}

/// Actor isolation keeps enumeration, metadata persistence and thumbnail IO off the UI thread.
/// Only explicitly indexed items persist. Ordinary playback never opts a folder in.
actor ArchiveIndex {
    static let shared = ArchiveIndex()
    private struct Entry: Codable {
        let stamp: CacheStamp
        let embedded: ArchiveMetadata
        var cameraVersion: String?
    }
    private struct Snapshot: Codable {
        var version = 1
        var entries: [String: Entry] = [:]
    }
    private let folder: URL
    private var database: URL { folder.appendingPathComponent("Library-v1.plist") }
    private var previews: URL { folder.appendingPathComponent("Previews-v1", isDirectory: true) }
    private var snapshot = Snapshot()
    private var loaded = false
    private var transient: [String: Entry] = [:]
    private var paused = false
    private var generation = UUID()

    init(directory: URL? = nil) {
        let testDirectory = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"].map { URL(fileURLWithPath: $0) }
        folder = directory ?? testDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(SystemStorage.folder + "/Library", isDirectory: true)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: database, options: .mappedIfSafe),
           let saved = try? PropertyListDecoder().decode(Snapshot.self, from: data), saved.version == 1 {
            snapshot = saved
        }
    }

    func clear() async throws {
        await ReviewThumbnails.clear()
        generation = UUID()
        paused = false
        snapshot = Snapshot()
        transient.removeAll()
        loaded = true
        for url in [database, previews] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func setPaused(_ value: Bool) { paused = value }

    private func checkpoint(_ id: UUID) async throws {
        while paused, id == generation { try await Task.sleep(for: .milliseconds(100)) }
        try Task.checkCancellation()
        guard id == generation else { throw CancellationError() }
    }

    func metadata(for url: URL, take: Take? = nil) async -> ArchiveMetadata? {
        if MediaQueue.isCamera(url) {
            guard let take else { return nil }
            return await cameraEntry(for: url, take: take, refresh: false)?.embedded
        }
        guard !Task.isCancelled, var result = await entry(for: url)?.embedded else { return nil }
        if !result.hasSubtitles, !MediaQueue.isAudio(url) {
            result.hasSubtitles = !(await SubtitleDirectory.shared.tracks(for: url)).isEmpty
        }
        return result
    }

    // A lens is square but a spherical recording has no fixed viewport aspect.
    // Avoid persisting the dimensions or duration of just one of the source files.
    private func cameraEntry(for url: URL, take: Take, refresh: Bool) async -> Entry? {
        guard take.playable, take.master == url, !Task.isCancelled,
              let stamp = CacheStamp(url), TakeScan.matchesVersion(take) else { return nil }
        load()
        let key = url.path
        if !refresh, let hit = transient[key] ?? snapshot.entries[key],
           hit.cameraVersion == take.version, hit.stamp == stamp { return hit }
        let stamps = take.members.compactMap(CacheStamp.init)
        guard stamps.count == take.members.count else { return nil }
        var bytes: Int64 = 0
        for member in stamps {
            guard member.size >= 0, bytes <= Int64.max - member.size else { return nil }
            bytes += member.size
        }
        let id = generation
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
        let audio = try? await asset.loadTracks(withMediaType: .audio).first
        let format = try? await audio?.load(.formatDescriptions).first
        guard id == generation, !Task.isCancelled, TakeScan.matchesVersion(take) else { return nil }
        let metadata = ArchiveMetadata(duration: Double(take.count) / frameRate, width: nil, height: nil,
                                       frameRate: frameRate, size: bytes, modified: stamp.modified,
                                       videoCodecs: ["h264"], audioCodecs: format?.mediaSubType.rawValue == kAudioFormatMPEG4AAC ? ["aac"] : [],
                                       hasAudio: true, hasSubtitles: false)
        let result = Entry(stamp: stamp, embedded: metadata, cameraVersion: take.version)
        if transient.count >= 1024 { transient.removeAll(keepingCapacity: true) }
        transient[key] = result
        return result
    }

    private func entry(for url: URL, refresh: Bool = false) async -> Entry? {
        load()
        let key = url.path
        guard let stamp = CacheStamp(url) else { return nil }
        if !refresh, let saved = transient[key] ?? snapshot.entries[key], saved.stamp == stamp { return saved }
        let id = generation
        guard let info = try? await SystemInspector.inspect(url, refresh: refresh), !Task.isCancelled,
              id == generation, CacheStamp(url) == stamp else { return nil }
        let track = info.videoTracks.first
        let data = ArchiveMetadata(duration: info.duration, width: track?.swapsAxes == true ? track?.height : track?.width,
                                   height: track?.swapsAxes == true ? track?.width : track?.height,
                                   frameRate: track?.frameRate, size: stamp.size, modified: stamp.modified,
                                   videoCodecs: info.videoTracks.compactMap(\.codec_name),
                                   audioCodecs: info.audioTracks.compactMap(\.codec_name),
                                   hasAudio: !info.audioTracks.isEmpty, hasSubtitles: !info.subtitleTracks.isEmpty)
        let result = Entry(stamp: stamp, embedded: data)
        if transient.count >= 1024 { transient.removeAll(keepingCapacity: true) }
        transient[key] = result
        return result
    }

    func scan(_ selection: LibrarySelection, rebuild: Bool = false,
              progress: @MainActor @Sendable (Int, Int) async -> Void) async throws -> LibraryScan {
        let id = UUID()
        generation = id
        paused = false
        load()
        var scan = LibraryScan()
        var visited = Set<URL>()
        var folders = selection.roots.filter(\.isFileURL).map { $0.resolvingSymlinksInPath().standardizedFileURL }
        let excluded = selection.exclusions.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        let archive = UserDefaults.standard.string(forKey: PlayerPreferences.archiveFolder).flatMap(MediaArchive.folderName) ?? PlayerPreferences.defaultArchiveFolder
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        while let folder = folders.popLast() {
            try await checkpoint(id)
            guard visited.insert(folder).inserted,
                  !excluded.contains(where: { folder.path == $0 || folder.path.hasPrefix($0 + "/") }) else { continue }
            if selection.skipArchives, [archive, "archive"].contains(where: {
                folder.lastPathComponent.caseInsensitiveCompare($0) == .orderedSame
            }) { continue }
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
            ) else { scan.inaccessible += 1; continue }
            for (offset, child) in children.enumerated() {
                if offset.isMultiple(of: 256) {
                    await progress(0, scan.files.count)
                    try await checkpoint(id)
                }
                guard let values = try? child.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if selection.recursive, values.isPackage != true { folders.append(child.standardizedFileURL) }
                } else if values.isRegularFile == true, MediaQueue.isCamera(child) ||
                           MediaQueue.supportedExtensions.contains(child.pathExtension.lowercased()) {
                    scan.files.append(child.standardizedFileURL)
                }
            }
        }
        let grouped = try await MediaQueue.grouped(scan.files, order: nil)
        scan.files = grouped?.files ?? []
        var fresh = Snapshot()
        for (number, url) in scan.files.enumerated() {
            try await checkpoint(id)
            let item: Entry?
            if let take = grouped?.takes[url] {
                item = await cameraEntry(for: url, take: take, refresh: rebuild)
            } else {
                item = await entry(for: url, refresh: rebuild)
            }
            if let item { fresh.entries[url.path] = item }
            else { scan.unprobed += 1 }
            if number.isMultiple(of: 32) || number + 1 == scan.files.count {
                await progress(number + 1, scan.files.count)
            }
        }
        try await checkpoint(id)
        // Do not discard the last saved index if all selected disks are offline.
        guard !scan.files.isEmpty || scan.inaccessible == 0 else { return scan }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try PropertyListEncoder().encode(fresh)
        try Task.checkCancellation()
        try data.write(to: database, options: .atomic)
        snapshot = fresh
        return scan
    }

    // Fixed-size slots cap disk use. The full digest in every slot rules out a
    // false hit on a collision. Missing or evicted previews are regenerated on demand.
    private func slot(_ url: URL, stamp: CacheStamp) -> (URL, Data)? {
        load()
        guard let entry = snapshot.entries[url.path], entry.stamp == stamp,
              let version = try? JSONEncoder.sorted.encode(stamp) else { return nil }
        let digest = Data(SHA256.hash(data: Data(url.path.utf8) + version))
        let index = (Int(digest[0]) << 2) | Int(digest[1] & 3)
        return (previews.appendingPathComponent(String(index)), digest)
    }

    private static let thumbnailBudget = 64 * 1024

    func thumbnail(for url: URL) -> CGImage? {
        guard !Task.isCancelled, let stamp = CacheStamp(url), let (file, key) = slot(url, stamp: stamp),
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let limit = key.count + Self.thumbnailBudget
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit, data.starts(with: key),
              let source = CGImageSourceCreateWithData(data.dropFirst(key.count) as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func storeThumbnail(_ image: CGImage, for url: URL, stamp: CacheStamp) {
        guard !Task.isCancelled, let (file, key) = slot(url, stamp: stamp), CacheStamp(url) == stamp else { return }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length <= Self.thumbnailBudget else { return }
        try? FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        try? (key + (data as Data)).write(to: file, options: .atomic)
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
