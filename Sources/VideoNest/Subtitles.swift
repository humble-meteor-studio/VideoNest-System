// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A language suffix can also be part of a second movie's name.
/// Index the folder once, then check only the prefixes of each sidecar.
struct SubtitleOwners: Sendable {
    private var byStem: [String: [URL]] = [:]

    init(_ files: [URL], protectAudio: Bool = false) {
        let extensions = protectAudio ? MediaQueue.supportedExtensions : MediaQueue.videoExtensions
        for file in files where extensions.contains(file.pathExtension.lowercased()) || MediaQueue.isCamera(file) {
            byStem[file.deletingPathExtension().lastPathComponent.lowercased(), default: []].append(file)
        }
    }

    func otherOwner(of track: URL, besides video: URL) -> URL? {
        for stem in SubtitleTrack.ownerStems(of: track) {
            if let other = byStem[stem.lowercased()]?.first(where: { $0.lastPathComponent != video.lastPathComponent }) {
                return other
            }
        }
        return nil
    }

    func archiveConflict(video: URL, subtitles: [URL]) -> String? {
        for track in subtitles {
            if let other = otherOwner(of: track, besides: video) {
                return "Archive paused. \(track.lastPathComponent) also matches \(other.path). Resolve the conflict in Finder and refresh."
            }
        }
        return nil
    }
}

struct SubtitleTrack: Sendable {
    let url: URL
    let title: String
    let language: String?
    var requiresManualSelection = false
    static let playbackFormats: Set<String> = ["srt", "vtt", "webvtt", "ass", "ssa"]

    // Only the last component can be a language tag. Episode.01.sv-SE
    // can match Episode.01 or Episode.01.sv-SE, never Episode.
    static func ownerStems(of track: URL) -> [String] {
        let name = track.deletingPathExtension().lastPathComponent
        guard let dot = name.lastIndex(of: "."),
              isLanguageSuffix(String(name[name.index(after: dot)...])) else { return [name] }
        return [name, String(name[..<dot])]
    }

    fileprivate static func isLanguageSuffix(_ code: String) -> Bool {
        code.range(of: #"^[a-zA-Z]{2,3}(?:[-_][a-zA-Z0-9]{2,8})*$"#, options: .regularExpression) != nil
    }

    static func alongside(_ media: URL, languages: [String] = Locale.preferredLanguages) -> [SubtitleTrack] {
        let folder = media.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        // Moving sidecars remains an explicit SRT-only archive option.
        return matching(media, in: files.filter { $0.pathExtension.lowercased() == "srt" }, languages: languages)
    }

    fileprivate static func matching(_ media: URL, in files: [URL], languages: [String]) -> [SubtitleTrack] {
        let stem = media.deletingPathExtension().lastPathComponent
        func languageRank(_ code: String) -> Int {
            let normalized = code.lowercased()
            return languages.firstIndex { preference in
                let language = preference.lowercased()
                let base = language.split(separator: "-").first.map(String.init)
                return language == normalized || base == normalized
            } ?? languages.count
        }
        let tracks: [(track: SubtitleTrack, rank: Int)] = files.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            if name == stem { return (SubtitleTrack(url: url, title: "Default", language: nil), -1) }
            guard name.hasPrefix(stem + ".") else { return nil }
            let code = String(name.dropFirst(stem.count + 1))
            guard isLanguageSuffix(code) else { return nil }
            let label = Locale(identifier: "en").localizedString(forIdentifier: code) ?? code
            return (SubtitleTrack(url: url, title: label.capitalized, language: code), languageRank(code))
        }
        return tracks.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            let firstSRT = $0.track.url.pathExtension.lowercased() == "srt"
            if firstSRT != ($1.track.url.pathExtension.lowercased() == "srt") { return firstSRT }
            return $0.track.url.lastPathComponent.localizedStandardCompare($1.track.url.lastPathComponent) == .orderedAscending
        }.map(\.track)
    }
}

/// Playback only. File operations always enumerate the live directory via alongside().
actor SubtitleDirectory {
    static let shared = SubtitleDirectory()
    private var snapshot: (folder: URL, stamp: CacheStamp, names: [String: [URL]], owners: SubtitleOwners)?

    func tracks(for media: URL) -> [SubtitleTrack] {
        guard !Task.isCancelled else { return [] }
        let folder = media.deletingLastPathComponent()
        let stem = media.deletingPathExtension().lastPathComponent
        func matches(_ names: [String: [URL]], _ owners: SubtitleOwners) -> [SubtitleTrack] {
            var tracks = SubtitleTrack.matching(media, in: names[stem] ?? [], languages: Locale.preferredLanguages)
            for i in tracks.indices {
                tracks[i].requiresManualSelection = owners.otherOwner(of: tracks[i].url, besides: media) != nil
            }
            return tracks
        }
        let stamp = CacheStamp(folder)
        if let snapshot, snapshot.folder == folder, snapshot.stamp == stamp {
            return matches(snapshot.names, snapshot.owners)
        }
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [], options: .skipsHiddenFiles
        ) else { snapshot = nil; return [] }
        var names: [String: [URL]] = [:]
        for file in files {
            if Task.isCancelled { return [] }
            guard SubtitleTrack.playbackFormats.contains(file.pathExtension.lowercased()) else { continue }
            for stem in SubtitleTrack.ownerStems(of: file) { names[stem, default: []].append(file) }
        }
        let owners = SubtitleOwners(names.isEmpty ? [] : files)
        guard !Task.isCancelled, CacheStamp(folder) == stamp else { return [] }
        if let stamp { snapshot = (folder, stamp, names, owners) }
        return matches(names, owners)
    }
}

struct SubtitleCues {
    private struct Cue {
        let start: Double
        let end: Double
        let text: String
    }

    private let cues: [Cue]
    private let latestEnd: [Double]

    init(_ url: URL) throws {
        // A neighboring file can be replaced during discovery. Check and read
        // the same descriptor and cap the read even if the file grows.
        guard url.isFileURL, !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else {
            throw URLError(.unsupportedURL)
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let limit = 8_000_000
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...limit).contains(Int(info.st_size)),
              let data = try handle.read(upToCount: limit + 1), data.count == info.st_size
        else { throw CocoaError(.fileReadCorruptFile) }
        guard let source = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
              !source.contains("\0") else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        let content = source.replacingOccurrences(of: "\u{feff}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let format = url.pathExtension.lowercased()
        if format == "ass" || format == "ssa" {
            cues = Self.dialogue(content).sorted { $0.start < $1.start }
        } else {
            cues = Self.timedText(content, webVTT: format == "vtt" || format == "webvtt").sorted { $0.start < $1.start }
        }
        guard !cues.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var maximum = 0.0
        latestEnd = cues.map {
            maximum = max(maximum, $0.end)
            return maximum
        }
    }

    // Both standard ASS and SSA event layouts put the text after nine fields.
    // Read dialogue only, without executing style, font or drawing instructions.
    private static func dialogue(_ content: String) -> [Cue] {
        var inEvents = false
        var result: [Cue] = []
        for line in content.split(separator: "\n") {
            if line.hasPrefix("[") {
                inEvents = line.trimmingCharacters(in: .whitespaces).lowercased() == "[events]"
                continue
            }
            guard inEvents, line.hasPrefix("Dialogue:") else { continue }
            let fields = line.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
            guard fields.count == 10, let start = seconds(String(fields[1])), let end = seconds(String(fields[2])),
                  end > start, !fields[9].contains(#"\p1"#) else { continue }
            let text = fields[9].replacingOccurrences(of: #"\{[^{}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\N"#, with: "\n")
                .replacingOccurrences(of: #"\n"#, with: "\n")
                .replacingOccurrences(of: #"\h"#, with: "\u{a0}")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result.append(Cue(start: start, end: end, text: text)) }
        }
        return result
    }

    private static func timedText(_ content: String, webVTT: Bool) -> [Cue] {
        let blocks = content.replacingOccurrences(of: #"\n[\t ]*\n+"#, with: "\n\n", options: .regularExpression)
            .components(separatedBy: "\n\n")
        return blocks.compactMap { block in
            let lines = block.components(separatedBy: "\n")
            if webVTT, let header = lines.first?.split(whereSeparator: \.isWhitespace).first,
               ["NOTE", "STYLE", "REGION", "WEBVTT"].contains(header) { return nil }
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = lines[index].components(separatedBy: "-->")
            guard timing.count == 2, let start = seconds(timing[0], short: webVTT),
                  let end = seconds(timing[1], short: webVTT), end > start else { return nil }
            var text = lines.dropFirst(index + 1).joined(separator: "\n")
                .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"</?(?:font|i|b|u|s)(?:\s[^>]*)?>"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if webVTT {
                text = text.replacingOccurrences(of: #"</?(?:c|v|lang|ruby|rt|b|i|u)(?:[.\s][^>]*)?>|<[0-9:.]+>"#,
                                                  with: "", options: .regularExpression)
            }
            for (entity, value) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
                text = text.replacingOccurrences(of: entity, with: value)
            }
            return text.isEmpty ? nil : Cue(start: start, end: end, text: text)
        }
    }

    func text(at time: Double) -> String {
        guard time.isFinite, time >= 0 else { return "" }
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if cues[middle].start <= time { lower = middle + 1 }
            else { upper = middle }
        }
        var active: [String] = []
        while lower > 0, latestEnd[lower - 1] > time {
            lower -= 1
            if cues[lower].end > time { active.append(cues[lower].text) }
        }
        return active.reversed().joined(separator: "\n")
    }

    private static func seconds(_ timing: String, short: Bool = false) -> Double? {
        guard let timestamp = timing.split(whereSeparator: \.isWhitespace).first else { return nil }
        var parts = timestamp.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        if short && parts.count == 2 { parts.insert("0", at: 0) }
        guard parts.count == 3, let hours = Int(parts[0]), let minutes = Int(parts[1]), let seconds = Double(parts[2]),
              (0...999).contains(hours), (0..<60).contains(minutes), (0..<60).contains(seconds) else { return nil }
        return Double(hours * 3600 + minutes * 60) + seconds
    }
}
