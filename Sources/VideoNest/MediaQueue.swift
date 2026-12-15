// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Foundation

struct MediaQueue {
    enum SortOrder: String, CaseIterable {
        case name = "Name"
        case newest = "Newest Modified First"
        case oldest = "Oldest Modified First"
    }

    static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "mpg", "mpeg", "vob", "avi", "wmv", "asf", "flv",
        "qt", "divx", "f4v", "m2v", "ogv", "mxf", "dv", "rm", "rmvb",
        "3gp", "3g2", "ts", "mts", "m2ts", "mpegts"
    ]
    static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "flac", "aif", "aiff", "caf", "aac", "oga", "opus"]
    static let supportedExtensions = videoExtensions.union(audioExtensions)

    private(set) var files: [URL]
    private(set) var index: Int
    private(set) var revision = UUID()
    var current: URL { files[index] }

    // Each media row has exactly one URL. An INSV URL is a representative only
    // and must never be treated as an ordinary file for playback or file actions.
    private(set) var takes: [URL: Take] = [:]
    var currentTake: Take? { takes[current] }
    static func isCamera(_ url: URL) -> Bool { url.pathExtension.lowercased() == "insv" }

    func take(for url: URL) -> Take? {
        guard Self.isCamera(url) else { return nil }
        return takes[url] ?? takes.values.first { $0.members.contains(url) }
    }

    func canReview(_ url: URL) -> Bool {
        Self.isCamera(url) ? takes[url]?.reviewable == true : !Self.isAudio(url)
    }

    func matches(_ url: URL, query: String) -> Bool {
        Self.matches(url, query: query) || takes[url]?.members.contains { Self.matches($0, query: query) } == true
    }

    func selecting(_ member: URL) -> MediaQueue? {
        let selection = takes[member] != nil || !Self.isCamera(member) ? member :
            takes.first(where: { $0.value.members.contains(member) })?.key ?? member
        let audio = Self.isAudio(member)
        let siblings = files.filter { Self.isAudio($0) == audio }
        guard let index = siblings.firstIndex(of: selection) else { return nil }
        return MediaQueue(files: siblings, index: index, takes: audio ? [:] : takes)
    }

    static func open(_ urls: [URL], order: SortOrder = .name, expandSingle: Bool = true) async throws -> MediaQueue {
        let selection = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        let selected = expandSingle && selection.count == 1 && isMediaFile(selection[0]) ? selection[0] : nil
        var files: [URL] = []
        for url in selection {
            try Task.checkCancellation()
            if !expandSingle {
                guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      supportedExtensions.contains(url.pathExtension.lowercased()) || isCamera(url) else { continue }
                files.append(url)
            } else if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                files += try mediaFiles(in: url).sorted(by: byName)
            } else if isMediaFile(url) {
                files.append(url)
            }
        }
        if let selected {
            let audio = isAudio(selected)
            let siblings = (try? mediaFiles(in: selected.deletingLastPathComponent())) ?? []
            files += siblings.filter { isAudio($0) == audio }
        }
        guard var result = try await grouped(files, order: selection.count > 1 && expandSingle ? nil : order,
                                             preferred: selected) else { throw PlaybackError.noMedia }
        if let selected, let chosen = result.selecting(selected) { result = chosen }
        return result
    }

    /// Probe only groups touched by this selection, always against the complete directory.
    /// Bound work to one pair at a time (the two lenses are already probed in parallel).
    static func grouped(_ candidates: [URL], order: SortOrder?, reusing previous: [URL: Take] = [:],
                        preferred: URL? = nil) async throws -> MediaQueue? {
        guard !candidates.isEmpty else { return nil }
        var takes = [URL: Take]()
        var representatives = [URL: URL]()
        let cameras = candidates.filter(isCamera)
        if !cameras.isEmpty {
            // The same folder can be selected by more than one path. Resolve
            // parents once, never the individual files (lens links must fail).
            var spellings = [URL: URL](), physicalRoots = [URL: URL]()
            var buckets = [URL: [URL]](), roots = [URL]()
            for url in cameras {
                let folder = url.deletingLastPathComponent()
                if spellings[folder] == nil {
                    let physical = folder.resolvingSymlinksInPath()
                    if physicalRoots[physical] == nil {
                        physicalRoots[physical] = folder
                        roots.append(folder)
                    }
                    spellings[folder] = physicalRoots[physical]
                }
                buckets[spellings[folder] ?? folder, default: []].append(url)
            }
            let previousByFolder = Dictionary(grouping: previous.values) { $0.members.first?.deletingLastPathComponent() }
            func identifier(_ url: URL) -> String {
                TakeScan.candidateID(url.lastPathComponent) ?? "unknown:" + url.lastPathComponent
            }
            if let preferred, let root = spellings[preferred.deletingLastPathComponent()],
               let index = roots.firstIndex(of: root) {
                roots.swapAt(index, 0)
            }
            for root in roots {
                try Task.checkCancellation()
                let requested = buckets[root] ?? []
                let ids = Set(requested.map(identifier))
                let groups = try await TakeScan.scan(root, reusing: previousByFolder[root] ?? [],
                                                     selecting: ids, preferred: preferred.map(identifier))
                var byName = [String: URL]()
                for take in groups {
                    let members = take.members.filter { isCamera($0) && !$0.lastPathComponent.hasPrefix(".") }
                    guard let key = take.master.flatMap({ members.contains($0) ? $0 : nil }) ?? members.first else { continue }
                    takes[key] = take
                    for member in members { byName[member.lastPathComponent] = key }
                }
                for url in requested { representatives[url] = byName[url.lastPathComponent] }
            }
        }
        var seen = Set<URL>()
        var files = [URL]()
        for candidate in candidates {
            let url: URL
            if isCamera(candidate) {
                guard let key = representatives[candidate] else { continue }
                url = key
            } else { url = candidate }
            if seen.insert(url).inserted { files.append(url) }
        }
        guard !files.isEmpty else { return nil }
        var queue = MediaQueue(files: files, index: 0, takes: takes)
        if let order { queue.sort(by: order) }
        let explicit = preferred.flatMap { queue.files.firstIndex(of: representatives[$0] ?? $0) }
        let firstPlayable = order == nil ? nil : queue.files.firstIndex { takes[$0]?.playable != false }
        queue.index = explicit ?? firstPlayable ?? 0
        return queue
    }

    static func isAudio(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased())
    }

    mutating func sort(by order: SortOrder) {
        revision = UUID()
        let selected = current
        switch order {
        case .name:
            files = files.map { (file: $0, name: $0.lastPathComponent) }.sorted { first, second in
                let order = first.name.localizedStandardCompare(second.name)
                return order == .orderedSame ? first.file.path < second.file.path : order == .orderedAscending
            }.map(\.file)
        case .newest, .oldest:
            var dates: [URL: Date] = [:]
            for file in files {
                guard !Task.isCancelled else { return }
                dates[file] = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            files.sort { first, second in
                switch (dates[first], dates[second]) {
                case let (a?, b?) where a != b:
                    return order == .newest ? a > b : a < b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return Self.byName(first, second)
                }
            }
        }
        if let position = files.firstIndex(of: selected) { index = position }
    }

    static func matches(_ url: URL, query: String) -> Bool {
        query.isEmpty || url.lastPathComponent.localizedStandardContains(query)
    }

    private static func byName(_ first: URL, _ second: URL) -> Bool {
        let order = first.lastPathComponent.localizedStandardCompare(second.lastPathComponent)
        return order == .orderedSame ? first.path < second.path : order == .orderedAscending
    }

    func canMove(_ offset: Int) -> Bool {
        files.indices.contains(index + offset)
    }

    mutating func move(_ offset: Int) -> Bool {
        guard canMove(offset) else { return false }
        index += offset
        return true
    }

    mutating func removeCurrent() -> Bool {
        revision = UUID()
        takes[current] = nil
        files.remove(at: index)
        guard !files.isEmpty else { return false }
        index = min(index, files.count - 1)
        return true
    }

    mutating func restore(_ url: URL, at originalIndex: Int, select: Bool, take: Take? = nil) {
        guard !files.contains(url), !Self.isCamera(url) || take?.master == url else { return }
        if let take { takes[url] = take }
        let position = min(originalIndex, files.count)
        files.insert(url, at: position)
        if select { index = position }
        else if position <= index { index += 1 }
        revision = UUID()
    }

    private static func mediaFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                    options: [.skipsHiddenFiles])
            .filter(isMediaFile)
            .map(\.standardizedFileURL)
    }

    private static func isMediaFile(_ url: URL) -> Bool {
        (isCamera(url) || supportedExtensions.contains(url.pathExtension.lowercased()))
            && (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }
}


// Keep the list and the indexes in the underlying queue together. Moving the
// selection does not invalidate either one.
struct VisibleMedia {
    private(set) var files: [URL]
    private(set) var videoCount: Int
    let totalVideoCount: Int
    private var indexes: [Int]?

    init(files: [URL], query: String, takes: [URL: Take] = [:], reviewing: Bool = false, knownTotal: Int? = nil, includes: ((URL) -> Bool)? = nil) {
        func counted(_ url: URL) -> Bool {
            if let take = takes[url] { return reviewing ? take.reviewable : take.playable }
            return !MediaQueue.isAudio(url)
        }
        totalVideoCount = (takes.isEmpty ? knownTotal : nil) ?? files.count(where: counted)
        guard !query.isEmpty || includes != nil || (reviewing && !takes.isEmpty) else {
            self.files = files
            videoCount = totalVideoCount
            indexes = nil
            return
        }
        let matches = files.indices.filter {
            let url = files[$0]
            guard !reviewing || counted(url) else { return false }
            let match = MediaQueue.matches(url, query: query) ||
                takes[url]?.members.contains { MediaQueue.matches($0, query: query) } == true
            return match && (includes?(url) ?? true)
        }
        indexes = matches
        self.files = matches.map { files[$0] }
        videoCount = self.files.count(where: counted)
    }

    private func insertionPoint(_ index: Int) -> Int {
        guard let indexes else { return index }
        var start = 0, end = indexes.count
        while start < end {
            let mid = start + (end - start) / 2
            if indexes[mid] < index { start = mid + 1 } else { end = mid }
        }
        return start
    }

    func position(of index: Int) -> Int? {
        let i = insertionPoint(index)
        guard files.indices.contains(i), (indexes?[i] ?? i) == index else { return nil }
        return i + 1
    }

    // A single decision only changes one row, even in a very large filtered list.
    mutating func updateVideo(_ url: URL, index: Int, included: Bool) {
        guard indexes != nil else { return }
        let i = insertionPoint(index)
        let present = files.indices.contains(i) && indexes?[i] == index
        if present && !included {
            indexes?.remove(at: i)
            files.remove(at: i)
            videoCount -= 1
        } else if !present && included {
            indexes?.insert(index, at: i)
            files.insert(url, at: i)
            videoCount += 1
        }
    }

    func next(after index: Int, matching eligible: (URL) -> Bool) -> URL? {
        let split = insertionPoint(index + 1)
        return files[split...].first(where: eligible) ?? files[..<split].first(where: eligible)
    }

    func neighbor(of index: Int, direction: Int) -> URL? {
        let i = insertionPoint(index + (direction > 0 ? 1 : 0)) - (direction < 0 ? 1 : 0)
        return files.indices.contains(i) ? files[i] : nil
    }
}
