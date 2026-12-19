// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import CoreServices
import Darwin
import Foundation

struct FolderOptions: Equatable, Sendable {
    var showFolders = true
    var showArchive = false
    var recursive = false
    var archive = "archive"

    static var current: Self {
        let defaults = UserDefaults.standard
        let name = defaults.string(forKey: PlayerPreferences.archiveFolder) ?? ""
        return Self(showFolders: defaults.object(forKey: "sidebarShowFolders") as? Bool ?? true,
                    showArchive: defaults.bool(forKey: "sidebarShowArchive"),
                    recursive: defaults.bool(forKey: "sidebarRecursive"),
                    archive: MediaArchive.folderName(name) ?? PlayerPreferences.defaultArchiveFolder)
    }

    var includesArchiveFiles: Bool { recursive && showArchive }
}

struct FolderListing: Sendable {
    let root: URL
    let folders: [URL]
    var media: MediaQueue?
    let options: FolderOptions
    let audioOnly: Bool?
    let skipped: Int
    var deferredRecordings = false

    /// Production reads always verify camera candidates before delivering a queue.
    static func load(_ root: URL, options: FolderOptions, order: MediaQueue.SortOrder,
                     audioOnly: Bool? = nil, reusing previous: [URL: Take] = [:],
                     preferred: URL? = nil, fastStart: Bool = false) async throws -> Self {
        let scan = try scanFolder(root, options: options, order: order, audioOnly: audioOnly, includeCandidates: true)
        var listing = scan.listing
        if scan.hasCamera, let candidates = listing.media?.files {
            // Never hand raw lens URLs to the UI. Return just the requested row
            // while larger camera folders are validated by the queue refresh.
            // Sorting role 00 rather than LRV / 10 keeps the final folder order.
            if fastStart, candidates.lazy.filter(MediaQueue.isCamera).prefix(4).count == 4 {
                var choice = preferred
                if choice == nil {
                    let rows = candidates.filter {
                        !MediaQueue.isCamera($0) || $0.lastPathComponent.contains("_00_")
                    }
                    if !rows.isEmpty {
                        var ordered = MediaQueue(files: rows, index: 0)
                        ordered.sort(by: order)
                        choice = ordered.files.first
                    }
                }
                if let choice, candidates.contains(choice),
                   let first = try await MediaQueue.grouped([choice], order: nil, preferred: choice),
                   first.currentTake?.playable != false {
                    listing.media = first
                    listing.deferredRecordings = true
                    return listing
                }
            }
            listing.media = try await MediaQueue.grouped(candidates, order: order, reusing: previous,
                                                         preferred: preferred)
        }
        return listing
    }

    // Inspect only the current level unless the user explicitly includes descendants.
    static func read(_ root: URL, options: FolderOptions, order: MediaQueue.SortOrder,
                     audioOnly: Bool? = nil, includeCandidates: Bool = false) throws -> Self {
        try scanFolder(root, options: options, order: order, audioOnly: audioOnly, includeCandidates: includeCandidates).listing
    }

    private static func scanFolder(_ root: URL, options: FolderOptions, order: MediaQueue.SortOrder,
                                   audioOnly: Bool?, includeCandidates: Bool) throws -> (listing: Self, hasCamera: Bool) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        var pending = [root]
        var folders = [URL]()
        var files = [URL]()
        var skipped = 0
        var hasCamera = false
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            try autoreleasepool {
                let children: [URL]
                do {
                    children = try FileManager.default.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                } catch {
                    if directory == root { throw error }
                    skipped += 1
                    return
                }
                for child in children {
                    try Task.checkCancellation()
                    guard let info = try? child.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
                    if info.isDirectory == true {
                        guard info.isPackage != true else { continue }
                        if !options.showArchive && child.lastPathComponent.caseInsensitiveCompare(options.archive) == .orderedSame {
                            continue
                        }
                        if directory == root && options.showFolders { folders.append(child.standardizedFileURL) }
                        if options.recursive { pending.append(child.standardizedFileURL) }
                    } else if info.isRegularFile == true {
                        let ext = child.pathExtension.lowercased()
                        let camera = includeCandidates && ext == "insv"
                        guard MediaQueue.supportedExtensions.contains(ext) || camera else { continue }
                        let audio = MediaQueue.audioExtensions.contains(ext)
                        if let audioOnly, audio != audioOnly { continue }
                        if directory == root || !audio {
                            if camera { hasCamera = true }
                            files.append(child.standardizedFileURL)
                        }
                    }
                }
            }
        }
        try Task.checkCancellation()
        folders.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var media: MediaQueue?
        if !files.isEmpty {
            var sorted = MediaQueue(files: files, index: 0)
            if !hasCamera {
                sorted.sort(by: order)
                _ = sorted.move(-sorted.index)
            }
            media = sorted
        }
        return (Self(root: root, folders: folders, media: media, options: options, audioOnly: audioOnly, skipped: skipped), hasCamera)
    }
}

// Watch only the directory by default. Recursive listings also subscribe to
// subtree notifications so large archives do not need a descriptor per folder.
final class FolderWatch {
    private let task: Task<Void, Never>

    typealias Refresh = @MainActor @Sendable () async -> Void

    init(root: URL, recursive: Bool, refresh: @escaping Refresh) {
        task = Task.detached(priority: .utility) {
            let local = (try? root.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal != false
            while !Task.isCancelled {
                let fd = Darwin.open(root.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
                if fd >= 0 {
                    await Self.observe(fd, root: root, recursive: recursive, local: local, refresh: refresh)
                } else {
                    await refresh()
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    deinit { task.cancel() }

    private static func observe(_ fd: Int32, root: URL, recursive: Bool, local: Bool,
                                refresh: @escaping Refresh) async {
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .link, .attrib, .rename, .delete, .revoke],
            queue: .global(qos: .utility))
        source.setEventHandler {
            if source.data.intersection([.rename, .delete, .revoke]).isEmpty {
                signal.yield(())
            } else {
                signal.finish()
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.activate()
        // Directory writes alone do not report the last bytes of a camera copy.
        let subtree = SubtreeEvents(root: root, recursive: recursive, signal: signal)
        // Network volumes may not report changes made by another client.
        let fallback = local && subtree != nil ? nil : Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(4))
                signal.yield(())
            }
        }
        defer {
            subtree?.stop()
            source.cancel()
            fallback?.cancel()
        }
        signal.yield(()) // Close the gap between the initial listing and registration.
        for await _ in events {
            do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            await refresh()
        }
        if !Task.isCancelled { await refresh() }
    }

    private final class SubtreeEvents {
        private final class Sink {
            let signal: AsyncStream<Void>.Continuation
            let cameraParent: String?
            init(_ signal: AsyncStream<Void>.Continuation, cameraParent: String?) {
                self.signal = signal
                self.cameraParent = cameraParent
            }

            func receive(_ paths: UnsafeMutableRawPointer, count: Int) {
                if let cameraParent {
                    let names = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                    guard (0..<count).contains(where: { index in
                        let path = String(cString: names[index])
                        guard path.lowercased().hasSuffix(".insv") else { return false }
                        let parent = (path as NSString).deletingLastPathComponent
                        return parent == cameraParent ||
                            URL(fileURLWithPath: parent, isDirectory: true).resolvingSymlinksInPath().path == cameraParent
                    }) else { return }
                }
                signal.yield(())
            }
        }
        private let stream: FSEventStreamRef

        init?(root: URL, recursive: Bool, signal: AsyncStream<Void>.Continuation) {
            let sink = Sink(signal, cameraParent: recursive ? nil : root.resolvingSymlinksInPath().path)
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
                retain: { info in
                    _ = Unmanaged<Sink>.fromOpaque(info!).retain()
                    return info
                }, release: { info in Unmanaged<Sink>.fromOpaque(info!).release() }, copyDescription: nil)
            let created = withExtendedLifetime(sink) {
                FSEventStreamCreate(nil, { _, info, count, paths, _, _ in
                    guard let info else { return }
                    Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue().receive(paths, count: count)
                }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.1, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents))
            }
            guard let created else { return nil }
            stream = created
            FSEventStreamSetDispatchQueue(created, DispatchQueue.global(qos: .utility))
            guard FSEventStreamStart(created) else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
                return nil
            }
        }

        func stop() {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

struct FolderBrowser {
    enum Direction { case visit, back, forward, refresh, playing }
    struct Position {
        var offset: CGFloat = 0
        var file: URL?
    }

    private(set) var root: URL?
    private(set) var folders: [URL] = []
    private(set) var back: [URL] = []
    private(set) var forward: [URL] = []
    private(set) var highlighted: URL?
    private(set) var restored = Position()
    private(set) var revision = UUID()
    private(set) var skipped = 0
    private var positions: [URL: Position] = [:]
    private var recent: [URL] = []
    private(set) var preview: FolderListing?
    private(set) var matches = VisibleMedia(files: [], query: "")
    var query = "" {
        didSet {
            refreshMatches()
        }
    }
    var loading = false
    var parent: URL? { root.flatMap { $0.path == "/" ? nil : $0.deletingLastPathComponent() } }
    var ancestors: [URL] {
        var path = [URL]()
        var next = parent
        while let item = next {
            path.append(item)
            next = item.path == "/" ? nil : item.deletingLastPathComponent()
        }
        return path
    }

    private mutating func refreshMatches() {
        matches = VisibleMedia(files: preview?.media?.files ?? [],
                               query: query.trimmingCharacters(in: .whitespacesAndNewlines),
                               takes: preview?.media?.takes ?? [:])
    }

    // Keep navigation, search and scroll state intact on passive changes.
    mutating func updateContents(_ listing: FolderListing, detachedQuery: String? = nil) {
        let fresh = listing.folders
        skipped = listing.skipped
        let removed = Set(folders).subtracting(fresh)
        folders = fresh
        if let detachedQuery {
            preview = listing
            query = detachedQuery
        } else if preview != nil {
            preview = listing
            refreshMatches()
        }
        if let highlighted, removed.contains(highlighted) { self.highlighted = nil }
        back.removeAll { removed.contains($0) }
        forward.removeAll { removed.contains($0) }
    }

    mutating func forgetPositions() {
        recent.removeAll()
        positions.removeAll()
        restored = Position()
    }

    mutating func updateSelection(in folder: URL?, file: URL) {
        if let folder { positions[folder]?.file = file }
    }

    mutating func remember(_ position: Position) {
        guard let root else { return }
        positions[root] = position
        recent.removeAll { $0 == root }
        recent.append(root)
        if recent.count > 64 { positions.removeValue(forKey: recent.removeFirst()) }
    }

    mutating func display(_ listing: FolderListing, direction: Direction, linked: Bool) {
        let previous = root
        if let previous, previous != listing.root {
            switch direction {
            case .back: _ = back.popLast(); forward.append(previous)
            case .forward: _ = forward.popLast(); back.append(previous)
            case .visit, .playing: back.append(previous); forward.removeAll()
            case .refresh: break
            }
            if back.count > 64 { back.removeFirst() }
        }
        root = listing.root
        folders = listing.folders
        skipped = listing.skipped
        highlighted = direction == .playing ? nil : previous.flatMap { folders.contains($0) ? $0 : nil }
        restored = direction == .playing ? Position() : positions[listing.root] ?? Position()
        preview = linked ? nil : listing
        query = direction == .refresh ? query : ""
        loading = false
        revision = UUID()
    }

    mutating func link(to folder: URL?, folders: [URL] = [], skipped: Int = 0) {
        root = folder
        self.folders = folders
        self.skipped = skipped
        highlighted = nil
        restored = Position()
        preview = nil
        query = ""
        loading = false
        revision = UUID()
    }
}
