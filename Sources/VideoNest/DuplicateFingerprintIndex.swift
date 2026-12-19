// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SQLite3

/// A representative is always the first file. Every candidate must match
/// that file directly, never just a different excerpt in the same group.
struct DuplicateFingerprintIndex {
    private typealias Frame = DuplicateFingerprint.Frame

    private struct Entry {
        let sample: DuplicateFingerprint?
        var files: [DuplicateFile]
        var evidence: [URL: DuplicateEvidence] = [:]
    }

    private var references: [Int: Entry] = [:]
    private var postings: [Int: [Int]] = [:]
    private var completed: [DuplicateGroup] = []
    private var next = 0
    private var archive: Archive?

    mutating func enableDeepScan() throws {
        precondition(next == 0)
        archive = try Archive()
    }

    private func candidates(_ bands: Set<Int>) throws -> [Int] {
        if let archive { return try archive.candidates(bands) }
        var votes: [Int: Int] = [:]
        for key in bands {
            guard let hits = postings[key] else { continue }
            for id in hits { votes[id, default: 0] += 1 }
        }
        let ranked = votes.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        return ranked.prefix(12).map(\.key)
    }

    // A hit in one hash band only nominates candidates for pixel comparison.
    private func keys(_ frames: [Frame]) -> Set<Int> {
        var result = Set<Int>()
        for frame in frames {
            for band in 0..<4 {
                result.insert((band << 16) | Int((frame.hash >> (16 * band)) & 0xffff))
            }
        }
        return result
    }

    private static let transforms: [(String, [Int])] = {
        let names = ["Original", "Rotated 90°", "Rotated 180°", "Rotated 270°",
                     "Mirrored horizontally", "Mirrored and rotated 90°", "Mirrored vertically", "Mirrored and rotated 270°"]
        return names.enumerated().map { n, name in
            let permutation = (0..<256).map { i in
                var x = i % 16, y = i / 16
                if n >= 4 { x = 15 - x }
                for _ in 0..<(n % 4) { (x, y) = (15 - y, x) }
                return y * 16 + x
            }
            return (name, permutation)
        }
    }()

    mutating func insert(_ file: DuplicateFile, sample: DuplicateFingerprint) throws {
        var best: (id: Int, match: DuplicateEvidence)?
        for (transform, permutation) in Self.transforms {
            try Task.checkCancellation()
            if references.isEmpty { break }
            let frames = transform == "Original" ? sample.frames : sample.frames.map { frame in
                Frame(frame.tick, permutation.map { frame.pixels[$0] })
            }
            for id in try candidates(keys(frames)) {
                try Task.checkCancellation()
                let sampleFromDisk = try archive?.read(id)
                guard let reference = references[id]?.sample ?? sampleFromDisk,
                      let match = Self.compare(reference, sample, frames: frames, transform: transform) else { continue }
                if best == nil || match.similarity > best!.match.similarity { best = (id, match) }
            }
        }
        if let best {
            references[best.id]?.files.append(file)
            references[best.id]?.evidence[file.url] = best.match
            return
        }

        // Bound both the lookback and the cost of very common patterns.
        if archive == nil, let old = references.removeValue(forKey: next - 4096), let original = old.sample {
            if old.files.count > 1 { completed.append(DuplicateGroup(files: old.files, evidence: old.evidence)) }
            for key in keys(original.frames) {
                if postings[key]?.first == next - 4096 { postings[key]?.removeFirst() }
                if postings[key]?.isEmpty == true { postings[key] = nil }
            }
        }
        let bands = keys(sample.frames)
        if let archive {
            try archive.add(sample, id: next, bands: bands)
        } else {
            for key in bands {
                if postings[key]?.count == 48 { postings[key]?.removeFirst() }
                postings[key, default: []].append(next)
            }
        }
        references[next] = Entry(sample: archive == nil ? sample : nil, files: [file])
        next += 1
    }

    func groups() throws -> [DuplicateGroup] {
        let active = references.keys.sorted().compactMap { id -> DuplicateGroup? in
            guard let entry = references[id], entry.files.count > 1 else { return nil }
            return DuplicateGroup(files: entry.files, evidence: entry.evidence)
        }
        return try (completed + active).compactMap { entry in
            try Task.checkCancellation()
            let files = try entry.files.filter { file in
                try Task.checkCancellation()
                return file.unchanged
            }
            guard files.count > 1, files.first?.url == entry.files[0].url else { return nil }
            let valid = Set(files.map(\.url))
            return DuplicateGroup(files: files, evidence: entry.evidence.filter { valid.contains($0.key) })
        }
    }

    private static func compare(_ a: DuplicateFingerprint, _ b: DuplicateFingerprint,
                                frames: [Frame], transform: String) -> DuplicateEvidence? {
        // Each similar pair votes for one timeline offset. A consistent
        // offset must explain substantial motion across most of the shorter clip.
        var offsets: [Int: Int] = [:]
        for left in a.frames {
            for right in frames {
                let bits = (left.hash ^ right.hash).nonzeroBitCount
                if bits <= 12 { offsets[right.tick - left.tick, default: 0] += 13 - bits }
            }
        }
        let ranked = offsets.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            if abs($0.key) != abs($1.key) { return abs($0.key) < abs($1.key) }
            return $0.key < $1.key
        }
        let byTick = Dictionary(uniqueKeysWithValues: frames.map { ($0.tick, $0) })
        let shorter = min(a.duration, b.duration)
        let interval = Double(max(a.step, b.step)) / 8
        var best: DuplicateEvidence?
        for (delta, _) in ranked.prefix(6) {
            let offset = Double(delta) / 8
            let available = min(a.duration, b.duration - offset) - max(0, -offset)
            guard available >= 0.6 * shorter else { continue }
            var pairs: [(Frame, Frame)] = []
            var compared = 0, error = 0.0
            for left in a.frames {
                guard let right = byTick[left.tick + delta] else { continue }
                compared += 1
                let distance = left.distance(to: right)
                if distance <= 10 {
                    pairs.append((left, right))
                    error += distance
                }
            }
            guard pairs.count >= 4, pairs.count * 10 >= compared * 7,
                  Double(pairs.count) * interval >= 0.55 * shorter,
                  let first = pairs.first, let last = pairs.last else { continue }
            let start = Double(first.0.tick) / 8, end = Double(last.0.tick) / 8
            guard end - start >= 0.45 * shorter else { continue }

            // Reject static slates, shared backgrounds with independent motion,
            // and repeated single frames. The between-video difference should
            // be small relative to actual movement in both clips.
            var movement = 0.0, changes = 0
            for (left, right) in pairs.dropFirst() {
                let change = min(first.0.distance(to: left), first.1.distance(to: right))
                movement += change
                if change >= 3 { changes += 1 }
            }
            let mean = error / Double(pairs.count)
            guard changes >= 2, mean <= 7,
                  movement / Double(pairs.count - 1) >= max(3, mean * 1.5) else { continue }
            // Score only observed samples. Penalize both luminance error and
            // missed frames. This is a similarity measure, not a probability.
            let missRate = 1 - Double(pairs.count) / Double(compared)
            let similarity = Int((100 - 2 * mean - 30 * missRate).rounded())
            guard similarity > (best?.similarity ?? 0) else { continue }
            let audio = b.audio.flatMap { a.audio?.similarity(to: $0, offset: delta, from: first.0.tick, through: last.0.tick) }
            let beginning = max(0, -offset, start - interval)
            let overlap = min(a.duration, b.duration - offset, end + interval) - beginning
            best = DuplicateEvidence(similarity: similarity, offset: offset, referenceStart: beginning,
                                     overlap: overlap, matchedFrames: pairs.count, comparedFrames: compared,
                                     transform: transform, audioSimilarity: audio,
                                     partial: max(a.duration, b.duration) - overlap > 0.25 || abs(offset) > 0.25)
        }
        return best
    }
}

extension DuplicateFingerprintIndex {
    /// An empty SQLite filename creates a private temporary database. It is
    /// deleted on close, including when a scan throws or is cancelled. Only
    /// integer IDs, sample pixels and audio fingerprints enter this database.
    private final class Archive {
        private let db: OpaquePointer
        private let encoder = PropertyListEncoder()
        private let decoder = PropertyListDecoder()

        init() throws {
            var handle: OpaquePointer?
            guard sqlite3_open("", &handle) == SQLITE_OK, let handle else {
                sqlite3_close(handle)
                throw CocoaError(.fileWriteUnknown)
            }
            db = handle
            encoder.outputFormat = .binary
            sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
            try execute("""
                PRAGMA cache_size=-4096;
                PRAGMA journal_mode=OFF;
                PRAGMA synchronous=OFF;
                CREATE TABLE samples(id INTEGER PRIMARY KEY, payload BLOB);
                CREATE TABLE hits(band INTEGER, ref INTEGER, PRIMARY KEY(band,ref)) WITHOUT ROWID;
                BEGIN;
                """)
        }

        deinit { sqlite3_close(db) }

        private func execute(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                try Task.checkCancellation()
                throw CocoaError(sqlite3_errcode(db) == SQLITE_FULL ? .fileWriteOutOfSpace : .fileWriteUnknown)
            }
        }

        private func prepare(_ sql: String) throws -> OpaquePointer {
            var result: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &result, nil) == SQLITE_OK, let result else {
                try Task.checkCancellation()
                throw CocoaError(.fileReadUnknown)
            }
            return result
        }

        func add(_ sample: DuplicateFingerprint, id: Int, bands: Set<Int>) throws {
            let bytes = try encoder.encode(sample)
            let query = try prepare("INSERT INTO samples VALUES(\(id), ?)")
            try bytes.withUnsafeBytes { data in
                defer { sqlite3_finalize(query) }
                guard sqlite3_bind_blob(query, 1, data.baseAddress, Int32(data.count), nil) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_DONE else {
                    try Task.checkCancellation()
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let values = bands.map { "(\($0),\(id))" }.joined(separator: ",")
            try execute("INSERT INTO hits VALUES " + values)
        }

        func read(_ id: Int) throws -> DuplicateFingerprint {
            let query = try prepare("SELECT payload FROM samples WHERE id=\(id)")
            defer { sqlite3_finalize(query) }
            guard sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_blob(query, 0) else {
                try Task.checkCancellation()
                throw CocoaError(.fileReadUnknown)
            }
            return try decoder.decode(DuplicateFingerprint.self,
                from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 0))))
        }

        func candidates(_ bands: Set<Int>) throws -> [Int] {
            let values = bands.map(String.init).joined(separator: ",")
            let query = try prepare("""
                SELECT ref FROM hits WHERE band IN (\(values))
                GROUP BY ref ORDER BY COUNT(*) DESC, ref LIMIT 24
                """)
            defer { sqlite3_finalize(query) }
            var result = [Int]()
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW: result.append(Int(sqlite3_column_int64(query, 0)))
                case SQLITE_DONE: return result
                default:
                    try Task.checkCancellation()
                    throw CocoaError(.fileReadUnknown)
                }
            }
        }
    }
}
