// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum NLEVariants {
    enum Failure: LocalizedError {
        case mapping, selection, moved
        var errorDescription: String? {
            switch self {
            case .mapping: "Check the recovered time spans against both media files."
            case .selection: "Select an intact verified repair for the entire clip and its linked media."
            case .moved: "Choose the media folder containing matching copies of the original files."
            }
        }
    }

    /// The caller identifies the result of a repair and supplies its recovered
    /// spans. A checksum establishes identity, not the quality of a repair.
    @concurrent static func attaching(_ url: URL, to source: NLESource, kind: NLEVariant.Kind,
                                     segments: [NLEVariant.Segment]? = nil) async throws -> NLESource {
        guard let original = source.fingerprint else { throw Failure.mapping }
        let scanned = try await NLEImport.scan(url)
        guard let hash = scanned.fingerprint, segments != nil || scanned.duration == source.duration
        else { throw Failure.mapping }
        let variant = NLEVariant(kind: kind, url: url, originalFingerprint: original, fingerprint: hash,
            duration: scanned.duration, segments: segments ?? [
                .init(originalStart: 0, originalEnd: source.duration, copyStart: 0)
            ])
        guard variant.valid(for: source) else { throw Failure.mapping }
        if kind == .repaired { try verifyTimes(source, scanned, variant) }
        var result = source
        result.variants.append(variant)
        return result
    }

    /// Structural choices only. Never infer permission from a matching filename,
    /// duration, or the absence of the original. Export reopens and hashes the file.
    static func allowedExportSources(for clip: NLEClip, source: NLESource) -> [UUID] {
        guard clip.sourceID == source.id, source.fingerprint != nil else { return [] }
        // Recovered segments can move source-time keys and change the
        // framing. Coverage has only been positioned on the original.
        guard clip.masks == nil, clip.motion77 == nil, clip.stabilization == nil, clip.keyframes?.isEmpty != false else { return [source.id] }
        return [source.id] + source.variants.compactMap { variant in
            guard variant.kind == .repaired, variant.valid(for: source),
                  variant.segments.contains(where: {
                      $0.originalStart <= clip.sourceIn && clip.sourceOut <= $0.originalEnd
                  }) else { return nil }
            return variant.id
        }
    }

    // Walk both ordered indexes once. Neither a different cadence nor an
    // extra frame inserted inside a recovered span is an equivalent timeline.
    fileprivate static func verifyTimes(_ original: NLESource, _ copy: NLESource,
                                        _ variant: NLEVariant) throws {
        let a = original.presentationTimes, b = copy.presentationTimes
        var i = 0, j = 0
        for span in variant.segments {
            while i < a.count && a[i] < span.originalStart { i += 1 }
            while j < b.count && b[j] < span.copyStart { j += 1 }
            guard i < a.count, j < b.count, a[i] == span.originalStart, b[j] == span.copyStart
            else { throw Failure.mapping }
            while i < a.count && a[i] < span.originalEnd {
                guard j < b.count, b[j] < span.copyEnd, a[i] - span.originalStart == b[j] - span.copyStart
                else { throw Failure.mapping }
                i += 1
                j += 1
            }
            guard j == b.count || b[j] >= span.copyEnd else { throw Failure.mapping }
        }
    }

    /// Prepare additional relative references for files inside a chosen media
    /// folder. Retain the canonical URLs for offline editing and external files.
    static func references(in project: NLEProject, under root: URL) throws -> NLEProject {
        try project.validate()
        guard root.isFileURL else { throw Failure.moved }
        let base = root.standardizedFileURL.pathComponents
        func path(_ url: URL) -> [String]? {
            let components = url.standardizedFileURL.pathComponents
            guard components.starts(with: base), components.count > base.count else { return nil }
            return Array(components.dropFirst(base.count))
        }
        var result = project
        for i in result.sources.indices {
            result.sources[i].portablePath = path(project.sources[i].url)
            for j in result.sources[i].variants.indices {
                result.sources[i].variants[j].portablePath = path(project.sources[i].variants[j].url)
            }
        }
        try result.validate()
        return result
    }

    /// Only resolve relative components inside a user-selected folder. Do not
    /// scan the volume or search other roots. Missing cache files stay optional.
    @concurrent static func resolve(_ project: NLEProject, under root: URL) async throws -> NLEProject {
        try project.validate()
        guard root.isFileURL else { throw Failure.moved }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        func candidate(_ components: [String]) throws -> URL {
            var url = base
            for part in components {
                url.appendPathComponent(part, isDirectory: false)
                var st = stat()
                if lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFLNK { throw Failure.moved }
            }
            return url
        }
        var result = project
        for i in project.sources.indices {
            let source = project.sources[i]
            if let path = source.portablePath {
                result.sources[i] = try await NLEMedia.relink(source, to: candidate(path))
                result.sources[i].portablePath = path
            }
            for j in source.variants.indices {
                let variant = source.variants[j]
                guard let path = variant.portablePath else { continue }
                let url = try candidate(path)
                if FileManager.default.fileExists(atPath: url.path) {
                    guard try NLEMedia.fingerprint(url) == variant.fingerprint else { throw Failure.moved }
                }
                result.sources[i].variants[j].url = url
            }
        }
        try result.validate()
        return result
    }
}

extension NLEExportJob {
    /// Explicit clip ID -> repair ID choices. Remap a frozen copy only.
    /// The editor's original references, marks and history remain unchanged.
    @concurrent static func usingRepairs(project: NLEProject, sequenceID: UUID, to url: URL,
                                        range: Range<Int64>? = nil, repairs: [UUID: UUID]) async throws -> NLEExportJob {
        try project.validate()
        guard let index = project.sequences.firstIndex(where: { $0.id == sequenceID }),
              !repairs.isEmpty else { throw NLEVariants.Failure.selection }
        var result = project
        var sequence = project.sequences[index]
        let interval = range ?? 0..<sequence.duration
        let sources = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        let clips = sequence.tracks.flatMap(\.clips)
        var selections = repairs
        var replacements: [UUID: NLESource] = [:]
        for t in sequence.tracks.indices {
            for c in sequence.tracks[t].clips.indices {
                var clip = sequence.tracks[t].clips[c]
                guard let choice = selections.removeValue(forKey: clip.id) else { continue }
                guard clip.start < interval.upperBound, interval.lowerBound < clip.end,
                      let source = sources[clip.sourceID],
                      let variant = source.variants.first(where: { $0.id == choice }),
                      NLEVariants.allowedExportSources(for: clip, source: source).contains(choice),
                      let start = variant.copyTime(at: clip.sourceIn)
                else { throw NLEVariants.Failure.selection }
                if let link = clip.linkID, clips.contains(where: {
                    $0.linkID == link && $0.sourceID == clip.sourceID && repairs[$0.id] != choice
                }) { throw NLEVariants.Failure.selection }

                let replacement: NLESource
                if let cached = replacements[choice] {
                    replacement = cached
                } else {
                    replacement = try await NLEImport.scan(variant.url)
                    guard replacement.fingerprint == variant.fingerprint, replacement.duration == variant.duration
                    else { throw NLEVariants.Failure.selection }
                    try NLEVariants.verifyTimes(source, replacement, variant)
                    replacements[choice] = replacement
                    result.sources.append(replacement)
                    // Source-bound titles follow recovered material across cuts.
                    for mark in project.sequences[index].marks where mark.anchor == .source(source.id) {
                        for span in variant.segments {
                            let lo = max(mark.start, span.originalStart), hi = min(mark.end, span.originalEnd)
                            guard lo < hi else { continue }
                            var mapped = mark
                            mapped.id = UUID()
                            mapped.anchor = .source(replacement.id)
                            mapped.start = span.copyStart + (lo - span.originalStart)
                            mapped.end = span.copyStart + (hi - span.originalStart)
                            sequence.marks.append(mapped)
                        }
                    }
                }
                clip.sourceID = replacement.id
                clip.sourceOut = start + (clip.sourceOut - clip.sourceIn)
                clip.sourceIn = start
                sequence.tracks[t].clips[c] = clip
            }
        }
        guard selections.isEmpty else { throw NLEVariants.Failure.selection }
        result.sequences[index] = sequence
        return try NLEExportJob(project: result, sequenceID: sequenceID, to: url, range: range)
    }
}
