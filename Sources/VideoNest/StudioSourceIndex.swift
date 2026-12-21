// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CryptoKit
import Vision

/// On this Mac only, keyed by verified media content. No indexes are built
/// implicitly and neither the transcript nor the index travels with a project.
struct StudioSourceIndex: Sendable {
    typealias Issue = SequenceText.Failure
    struct Line: Codable, Identifiable, Sendable {
        var id = UUID()
        let start, end: Int64
        var text: String
    }
    struct Entry: Codable, Sendable {
        var location: URL
        var duration: Int64
        var words = [Line]()
        var images = [Line]()
    }
    struct Record: Codable, Sendable {
        var id = UUID()
        var version = 1
        var items = [String: Entry]()
    }
    struct Hit: Identifiable, Sendable {
        let url: URL
        let key: String
        let line: Line
        let visual: Bool
        var id: UUID { line.id }
    }
    private(set) var record = Record()
    private var revision: NLERevision?
    private static func location(_ directory: URL) -> URL {
        directory.appendingPathComponent("NLE Projects/SourceSearch.vnindex")
    }
    @concurrent static func load(_ directory: URL) async throws -> Self {
        let url = location(directory)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT else { throw NLEDocument.Failure.privateFolder }
            return Self()
        }
        let (bytes, stamp) = try NLERevisionFile(url, index: true).read(limit: NLEDocument.payloadLimit)
        let content = bytes.dropLast(32)
        guard !content.isEmpty, bytes.suffix(32).elementsEqual(SHA256.hash(data: content)) else {
            throw Issue("Source Search has an invalid checksum. No changes were saved.")
        }
        var result = Self()
        result.record = try JSONDecoder().decode(Record.self, from: content)
        try result.validate()
        let id = result.record.id
        result.revision = NLERevision(id: id, url: url, projectID: id, isDraft: false, previousID: nil,
                                      stamp: stamp, checksum: Data(SHA256.hash(data: bytes)))
        return result
    }

    private func validate() throws {
        guard record.version == 1 else { throw NLEDocument.Failure.invalid }
        var ids = Set<UUID>()
        for (hash, entry) in record.items {
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit), entry.location.isFileURL,
                  entry.duration > 0, entry.words.count <= 10_000, entry.images.count <= 1200 else {
                throw Issue("Invalid media or too many timed rows in Source Search.")
            }
            for item in entry.words + entry.images {
                guard ids.insert(item.id).inserted, item.start >= 0, item.start < item.end, item.end <= entry.duration,
                      item.text.utf8.count <= 32768, !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Issue("Check the text and times. Every row must fit inside the source.")
                }
            }
        }
    }

    @concurrent func saving(_ directory: URL, key: String, entry: Entry?) async throws -> Self {
        var result = self
        result.record.items[key] = entry
        try result.validate()
        let url = Self.location(directory)
        guard revision.map({ $0.url == url }) ?? true else { throw NLEDocument.Failure.conflict }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw NLEDocument.Failure.privateFolder }
        var bytes = try JSONEncoder().encode(result.record)
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        guard bytes.count <= NLEDocument.payloadLimit else { throw Issue("Source Search exceeds 64 MiB.") }
        try Task.checkCancellation()
        let file = try NLERevisionFile(url, writing: true, index: true)
        if let revision { _ = try file.verified(revision) }
        let stamp = try file.publish(bytes, replacing: revision)
        result.revision = NLERevision(id: record.id, url: url, projectID: record.id, isDraft: false,
                                      previousID: nil, stamp: stamp, checksum: Data(SHA256.hash(data: bytes)))
        return result
    }

    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Keep a phrase searchable across adjacent word-level cues. Do not assign
    /// part of an imported phrase a fabricated timestamp.
    @concurrent func hits(_ text: String, sources: [URL: String], limit: Int = 500) async throws -> [Hit] {
        let query = Self.tokens(text)
        if query.count > 40 { return [] }
        let aliases = ["hund":"dog","hunden":"dog","hundar":"dog","katt":"cat","katten":"cat","bil":"car","bilar":"car",
                       "gras":"grass","graset":"grass","vattnet":"water","sjo":"lake","himmel":"sky","strand":"beach",
                       "springer":"running","bat":"boat","skog":"forest","cykel":"bicycle","berg":"mountain","sno":"snow"]
        let visualQuery = query.filter { !["en","ett","pa","i","over","och","the","on","a","and"].contains($0) }
            .map { aliases[$0] ?? $0 }
        var results = [Hit]()
        var seen = Set<String>()
        for (location,key) in sources.sorted(by: { $0.key.path < $1.key.path }) {
            guard seen.insert(key).inserted, let item = record.items[key] else { continue }
            for (i,word) in item.words.enumerated() {
                try Task.checkCancellation()
                var matched = query.isEmpty
                var line = word
                if !matched, let first = query.first, word.text.localizedStandardContains(first) {
                    var words = Self.tokens(word.text)
                    for j in i..<min(i + query.count, item.words.count) {
                        if j > i {
                            let next = item.words[j]
                            if next.start - item.words[j - 1].end > 2 * NLETime.scale { break }
                            words += Self.tokens(next.text)
                            line = Line(id: word.id, start: word.start, end: next.end, text: line.text + " " + next.text)
                        }
                        if words.joined(separator: " ").contains(query.joined(separator: " ")) { matched = true; break }
                    }
                }
                if matched { results.append(Hit(url: location, key: key, line: line, visual: false)) }
                if results.count >= limit { return results }
            }
            for frame in item.images {
                try Task.checkCancellation()
                let labels = Self.tokens(frame.text)
                if query.isEmpty || (!visualQuery.isEmpty && visualQuery.allSatisfy({ token in labels.contains { $0.contains(token) } })) {
                    results.append(Hit(url: location, key: key, line: frame, visual: true))
                    if results.count >= limit { return results }
                }
            }
        }
        return results
    }

    static func transcript(_ source: NLESource, language: SequenceAutoCaptions.Language,
                           progress: @escaping SequenceAutoCaptions.Progress) async throws -> [Line] {
        guard source.isStill != true else { throw Issue("Choose a recording with speech.") }
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let seq = NLESequence(name: "Transcribe", tracks: [.init(name: "A1",kind: .audio,clips: [clip])])
        let project = NLEProject(sources: [source], sequences: [seq], activeSequenceID: seq.id)
        return try await SequenceAutoCaptions.transcribe(project: project, sequence: seq, language: language,
            limit: 10_000, wordTimes: true, progress: progress).map { Line(start: $0.start, end: $0.end, text: $0.text) }
    }

    @concurrent static func images(_ source: NLESource, progress: @escaping SequenceAutoCaptions.Progress) async throws -> [Line] {
        guard source.audioOnly != true else { throw Issue("Choose a picture or movie.") }
        let asset = NLEImport.restrictedAsset(source.url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let step = source.isStill == true ? 5 * NLETime.scale : max(2 * NLETime.scale, (source.duration - 1)/1200 + 1)
        var frames = [Line]()
        let end = source.isStill == true ? Int64(1) : source.duration
        for t in stride(from: Int64(0), to: end, by: Int(step)) {
            try Task.checkCancellation()
            let tick = source.presentationTime(at: t) ?? source.presentationTimes.first ?? t
            let image: CGImage
            if source.isStill == true, let still = await SequenceLibrary.thumbnail(source.url) { image = still }
            else { image = try await generator.image(at: CMTime(value: tick, timescale: CMTimeScale(NLETime.scale))).image }
            let labels: [String] = try autoreleasepool {
                let classifier = VNClassifyImageRequest()
                let text = VNRecognizeTextRequest()
                text.recognitionLevel = .fast
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([classifier, text])
                let nouns = (classifier.results ?? []).filter { $0.confidence >= 0.12 }.prefix(12).map(\.identifier)
                let words = (text.results ?? []).prefix(8).compactMap { $0.topCandidates(1).first?.string }
                return nouns + words
            }
            if !labels.isEmpty {
                frames.append(Line(start: tick, end: tick + min(step,source.duration - tick), text: labels.joined(separator: " · ")))
            }
            await progress(Double(t + 1)/Double(end))
        }
        guard !frames.isEmpty else { throw Issue("No subjects or text found in sampled images.") }
        return frames
    }
}

extension StudioSourceIndex {
    /// Project source cues only through clips with an unambiguous source clock.
    /// This does not transcribe the mix or infer timings inside a cut word.
    @concurrent func mapped(_ track: NLETrack, project: NLEProject) async throws -> [NLEMark] {
        var result = [NLEMark]()
        let byID = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        var verified = Set<UUID>()
        for clip in track.clips.sorted(by: { $0.start < $1.start }) {
            try Task.checkCancellation()
            guard track.kind == .audio, clip.reverse != true, (clip.ramp ?? 0) == 0,
                  clip.duration == clip.sourceOut - clip.sourceIn,
                  (clip.audio?.offset ?? 0) == 0, (clip.audioIndex ?? 0) == 0, clip.frozenAt == nil else {
                throw Issue("Source text needs normal speed, first audio stream and no sound offset. Transcribe the mix instead.")
            }
            guard let source = byID[clip.sourceID], let hash = source.fingerprint,
                  let item = record.items[hash], !item.words.isEmpty else {
                throw Issue("A recording on this track needs a transcript. Open Source Search first.")
            }
            if verified.insert(source.id).inserted { try await NLEMedia.verify(source) }
            for word in item.words where word.start >= clip.sourceIn && word.end <= clip.sourceOut {
                guard result.count < 10_000 else { throw NLEDocument.Failure.capacity }
                let lo = clip.start + (word.start - clip.sourceIn), hi = clip.start + (word.end - clip.sourceIn)
                guard lo >= (result.last?.end ?? 0) else { throw Issue("Overlapping source cues. Transcribe the mix instead.") }
                result.append(NLEMark(anchor: .sequence, start: lo, end: hi, text: word.text, subtitle: true))
            }
        }
        guard !result.isEmpty else { throw Issue("No complete source cues in these clips.") }
        return result
    }
}
