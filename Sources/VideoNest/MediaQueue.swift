// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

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

    nonisolated static func open(_ urls: [URL], order: SortOrder = .name, expandSingle: Bool = true) throws -> MediaQueue {
        let selection = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        let selectedFile = expandSingle && selection.count == 1 && isMediaFile(selection[0]) ? selection[0] : nil
        let files = try selection.flatMap { url -> [URL] in
            if !expandSingle {
                guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true,
                      supportedExtensions.contains(url.pathExtension.lowercased()) else { return [] }
                return [url]
            }
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                return try mediaFiles(in: url)
            }
            return isMediaFile(url) ? [url] : []
        }
        var candidates = files
        if expandSingle, let selectedFile {
            let audio = isAudio(selectedFile)
            let siblings = (try? mediaFiles(in: selectedFile.deletingLastPathComponent())) ?? []
            candidates += siblings.filter { isAudio($0) == audio }
        }
        let ordered = Array(Set(candidates))
        guard !ordered.isEmpty else { throw PlaybackError.noMedia }
        var queue = MediaQueue(files: ordered, index: 0)
        queue.sort(by: order)
        queue.index = selectedFile.flatMap { queue.files.firstIndex(of: $0) } ?? 0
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
        files.remove(at: index)
        guard !files.isEmpty else { return false }
        index = min(index, files.count - 1)
        return true
    }

    mutating func restore(_ url: URL, at originalIndex: Int, select: Bool) {
        guard !files.contains(url) else { return }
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
        supportedExtensions.contains(url.pathExtension.lowercased())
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

    init(files: [URL], query: String, knownTotal: Int? = nil, includes: ((URL) -> Bool)? = nil) {
        totalVideoCount = knownTotal ?? files.count { !MediaQueue.isAudio($0) }
        guard !query.isEmpty || includes != nil else {
            self.files = files
            videoCount = totalVideoCount
            indexes = nil
            return
        }
        let matches = files.indices.filter {
            MediaQueue.matches(files[$0], query: query) && (includes?(files[$0]) ?? true)
        }
        indexes = matches
        self.files = matches.map { files[$0] }
        videoCount = self.files.count { !MediaQueue.isAudio($0) }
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
