// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Darwin

/// Reconstruct an MP4 index for H.264 captures with in-band parameter sets.
/// A bad avcC can prevent startup, while an unannounced size change or a
/// damaged sample can stall decoding. Expose real configurations at IDRs
/// and retain the original presentation times of the usable pictures.
struct AVCRecovery: MovieBytes {
    private struct VideoAnalysis {
        var samples = 0
        var omitted = IndexSet()
        var headerMismatch = false
        var resolutionChanges = false
    }

    let summary: RepairSummary
    private let file: FileHandle
    private let size: Int
    private let oldType: Range<Int>
    private let index: Data
    var length: Int64 { Int64(size + index.count) }

    @concurrent static func open(_ asset: AVURLAsset, stamp: CacheStamp) async throws -> LocalMovie? {
        guard let input = try await prepare(asset, stamp: stamp) else { return nil }
        return try LocalMovie(input: input, source: asset.url, stamp: stamp, mp4: true)
    }

    /// The player and the export writer must use exactly the same index.
    @concurrent static func prepare(_ asset: AVURLAsset, stamp: CacheStamp) async throws -> Self? {
        let url = asset.url
        guard url.isFileURL, ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()),
              (32...68_719_476_736).contains(stamp.size),
              (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == true,
              let tracks = try? await asset.loadTracks(withMediaType: .video), tracks.count == 1,
              let formats = try? await tracks[0].load(.formatDescriptions), formats.count == 1,
              formats[0].mediaSubType == .h264,
              try await tracks[0].load(.canProvideSampleCursors),
              let first = tracks[0].makeSampleCursorAtFirstSampleInDecodeOrder()
        else { return nil }

        try Task.checkCancellation()
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, CacheStamp(info) == stamp else { return nil }
        let size = Int(stamp.size)
        // Ordinary avc1 files keep parameter sets only in avcC. Do not scan
        // their sample tables or issue random reads throughout the movie.
        let range = first.currentSampleStorageRange
        guard range.offset >= 0, range.length > 0, range.length <= stamp.size - range.offset,
              case .key = try picture(file, offset: Int(range.offset), count: Int(range.length)) else { return nil }

        var position = 0
        var media: Range<Int>?
        var metadata: Range<Int>?
        for _ in 0..<128 {
            if position == size { break }
            let header = try bytes(file, position, min(16, size - position))
            guard header.count >= 8 else { throw invalid }
            let type = String(decoding: header[4..<8], as: UTF8.self)
            let extended = header.word(0) == 1
            let start = position + (extended ? 16 : 8)
            guard start <= size else { throw invalid }
            let count = extended ? try header.wide(8) : header.word(0)
            guard count >= start - position, count <= size - position else { throw invalid }
            let end = position + count
            switch type {
            case "moov":
                guard !extended, metadata == nil, count <= 16 << 20 else { return nil }
                metadata = position..<end
            case "mdat":
                guard media == nil else { return nil }
                media = start..<end
            case "moof", "sidx": return nil
            default: break
            }
            position = end
        }
        guard position == size, let media, let metadata else { return nil }
        let moov = try bytes(file, metadata.lowerBound, metadata.count)
        var analysis = VideoAnalysis()
        guard let video = try rebuild(moov, media: media, file: file, analysis: &analysis) else { return nil }
        var plans: [Int32: AVCAudioTiming.Plan] = [:]
        let index = try AVCAudioTiming.repair(video, plans: &plans)
        guard index != moov else { return nil }
        try Task.checkCancellation()
        let type = metadata.lowerBound + 4
        let duration = try await asset.load(.duration).seconds
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        try Task.checkCancellation()
        guard CacheStamp(url) == stamp else { throw invalid }
        let gaps = try videoGaps(analysis.omitted, cursor: first)
        let audioGaps = plans.values.flatMap(\.gaps).sorted {
            ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound)
        }
        let summary = RepairSummary(
            source: url, stamp: stamp, duration: duration.isFinite ? duration : 0,
            originalFrames: analysis.samples, recoveredFrames: analysis.samples - analysis.omitted.count,
            headerRepaired: analysis.headerMismatch, resolutionChanges: analysis.resolutionChanges,
            hasAudio: hasAudio, audioTimingRepaired: index != video,
            audioPlans: plans, videoGaps: gaps, audioGaps: audioGaps,
            damage: (gaps + audioGaps).sorted { $0.lowerBound < $1.lowerBound }
        )
        return Self(summary: summary, file: file, size: size, oldType: type..<(type + 4), index: index)
    }

    /// Skipping is limited to ordered tracks without composition offsets.
    /// Use original presentation timestamps, not an estimated frame rate.
    private static func videoGaps(_ skipped: IndexSet, cursor: AVSampleCursor) throws -> [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var position = 0
        for group in skipped.rangeView {
            try Task.checkCancellation()
            let step = Int64(group.lowerBound - position)
            guard cursor.stepInDecodeOrder(byCount: step) == step else { break }
            let start = cursor.presentationTimeStamp.seconds
            let last = Int64(group.count - 1)
            if last > 0, cursor.stepInDecodeOrder(byCount: last) != last { break }
            position = group.upperBound - 1
            let end = cursor.presentationTimeStamp.seconds + cursor.currentSampleDuration.seconds
            if start.isFinite && end.isFinite && start >= 0 && end > start { ranges.append(start...end) }
        }
        return ranges
    }

    /// Mask the old moov as free, even for fast-start files. Appending the
    /// replacement means every original media offset is still valid.
    func read(offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, (0...16_777_216).contains(count), offset <= length - Int64(count) else { throw Self.invalid }
        let start = Int(offset), end = start + count
        var data = try Self.bytes(file, start, max(0, min(size, end) - start))
        if oldType.overlaps(start..<end) {
            let free = Array("free".utf8)
            for i in oldType.clamped(to: start..<end) { data[i - start] = free[i - oldType.lowerBound] }
        }
        if end > size { data.append(index[max(0, start - size)..<(end - size)]) }
        return data
    }

    private static let invalid = CocoaError(.fileReadCorruptFile)

    private static func bytes(_ file: FileHandle, _ offset: Int, _ count: Int) throws -> Data {
        if count == 0 { return Data() }
        var result = Data(count: count)
        guard result.withUnsafeMutableBytes({ pread(file.fileDescriptor, $0.baseAddress, count, off_t(offset)) }) == count
        else { throw invalid }
        return result
    }

    private struct Configuration: Hashable {
        let sps: Data
        let pps: Data

        func entry(from template: Data) throws -> Data {
            let description = try CMVideoFormatDescription(h264ParameterSets: [sps, pps])
            let dimensions = description.presentationDimensions(usePixelAspectRatio: false)
            guard (1...8192).contains(description.dimensions.width),
                  (1...8192).contains(description.dimensions.height),
                  Int(description.dimensions.width) * Int(description.dimensions.height) <= 8192 * 4320,
                  let w = UInt16(exactly: dimensions.width), let h = UInt16(exactly: dimensions.height),
                  (1...8192).contains(w), (1...8192).contains(h), Int(w) * Int(h) <= 8192 * 4320 else { throw invalid }
            var body = Data(template[8..<86])
            body.replaceSubrange(24..<28, with: short(w) + short(h))
            var config = Data([1, sps[1], sps[2], sps[3], 0xff, 0xe1])
            config += short(UInt16(sps.count)) + sps
            config.append(1)
            config += short(UInt16(pps.count)) + pps
            body += avcAtom("avcC", config)
            for box in try template.children(from: 86) where box.name == "pasp" || box.name == "colr" {
                body.append(template[box.range])
            }
            return avcAtom("avc1", body)
        }
    }

    private enum Picture {
        case key(Configuration)
        case other
        case damaged
    }

    /// Check the entire chain of length-prefixed NALs, including those after
    /// the first slice. Skip large payloads instead of reading or decoding them.
    /// A valid but unfamiliar layout is not evidence that a frame is lost.
    private static func picture(_ file: FileHandle, offset: Int, count: Int, sync: Bool = true) throws -> Picture {
        // At most four 1 KiB reads per sync sample. Dependent pictures
        // only need a short prefix to check their NAL lengths.
        let limit = sync ? 1024 : 64
        var prefix = try bytes(file, offset, min(count, limit))
        var base = 0, pos = 0, reads = 1
        var sps: Data?, pps: Data?, idr = false
        for _ in 0..<256 {
            if pos == count {
                if idr, let sps, let pps { return .key(Configuration(sps: sps, pps: pps)) }
                return .other
            }
            guard count - pos >= 5 else { return .damaged }
            if pos - base + 5 > prefix.count {
                guard sync && reads < 4 else { return .other }
                base = pos
                prefix = try bytes(file, offset + pos, min(count - pos, limit))
                reads += 1
            }
            let length = prefix.word(pos - base)
            pos += 4
            let i = pos - base
            let header = prefix[i]
            guard length > 0, length <= count - pos, header & 0x80 == 0 else { return .damaged }
            let type = header & 31
            if type == 5 {
                idr = true
            } else if sync && !idr && (type == 7 || type == 8) {
                guard length <= prefix.count - i else { return .other }
                // Some encoders prepend a bank of PPS records before the
                // actual SPS/PPS pair. Restart at each SPS, never mix pairs.
                if type == 7 && length >= 4 {
                    sps = Data(prefix[i..<(i + length)])
                    pps = nil
                } else if type == 8 && length >= 2 && sps != nil && pps == nil {
                    pps = Data(prefix[i..<(i + length)])
                } else if type == 7 || length < 2 { return .other }
            }
            pos += length
        }
        return .other
    }

    /// Roll skipped decode durations into the last known picture. This leaves
    /// later presentation times, the movie duration and the audio clock intact.
    /// Do not renumber auxiliary sample tables or guess at presentation order.
    private static func repairedTiming(_ timing: Data, sizes: Data, skipped: IndexSet) throws -> Data {
        guard timing.count >= 24, timing.word(8) == 0,
              timing.count == 16 + 8 * timing.word(12) else { throw invalid }
        let count = sizes.word(16)
        var sample = 0, durations = [Int](), lengths = Data()
        for row in stride(from: 16, to: timing.count, by: 8) {
            let run = timing.word(row), duration = timing.word(row + 4)
            guard run > 0, run <= count - sample, duration > 0 else { throw invalid }
            for _ in 0..<run {
                if sample % 512 == 0 { try Task.checkCancellation() }
                if skipped.contains(sample) {
                    guard let prior = durations.last, prior + duration <= UInt32.max else { throw invalid }
                    durations[durations.count - 1] = prior + duration
                } else {
                    durations.append(duration)
                    let start = 20 + 4 * sample
                    lengths.append(sizes[start..<(start + 4)])
                }
                sample += 1
            }
        }
        guard sample == count, durations.count == count - skipped.count else { throw invalid }
        var times = Data(), start = 0
        while start < durations.count {
            var end = start + 1
            while end < durations.count && durations[end] == durations[start] { end += 1 }
            times += word(end - start) + word(durations[start])
            start = end
        }
        return avcAtom("stts", word(0) + word(times.count / 8) + times)
            + avcAtom("stsz", word(0) + word(0) + word(durations.count) + lengths)
    }

    private static func rebuild(_ moov: Data, media: Range<Int>, file: FileHandle,
                                analysis: inout VideoAnalysis) throws -> Data? {
        let boxes = try moov.children()
        guard !boxes.contains(where: { $0.name == "mvex" }) else { return nil }
        let tracks = boxes.filter { $0.name == "trak" }
        guard tracks.count <= 64 else { return nil }
        for track in tracks {
            let mediaBox = try moov.child("mdia", in: track)
            let handler = try moov.child("hdlr", in: mediaBox)
            let handlerStart = handler.range.lowerBound
            guard handler.range.count >= 20 else { throw invalid }
            guard moov.word(handlerStart + 16) == 0x76696465 else { continue } // vide
            let info = try moov.child("minf", in: mediaBox)
            let table = try moov.child("stbl", in: info)
            let original = Data(moov[table.range])
            guard let replacement = try rebuildTable(original, media: media, file: file, analysis: &analysis) else { return nil }
            if replacement == original { return moov } // Audio timing may still need recovery.
            var result = moov
            result.replaceSubrange(table.range, with: replacement)
            let delta = replacement.count - table.range.count
            for box in [track, mediaBox, info] {
                let i = box.range.lowerBound
                result.replaceSubrange(i..<(i + 4), with: word(box.range.count + delta))
            }
            result.replaceSubrange(0..<4, with: word(result.count))
            return result
        }
        return nil
    }

    private static func rebuildTable(_ table: Data, media: Range<Int>, file: FileHandle,
                                analysis: inout VideoAnalysis) throws -> Data? {
        let boxes = try table.children()
        func field(_ name: String) throws -> Data {
            let matches = boxes.filter { $0.name == name }
            guard matches.count == 1 else { throw invalid }
            return Data(table[matches[0].range])
        }
        let descriptions = try field("stsd")
        // The template may be replicated up to 32 times.
        guard (102...65_536).contains(descriptions.count), descriptions.word(12) == 1,
              descriptions.word(16) == descriptions.count - 16, descriptions.word(20) == 0x61766331 else { return nil }
        let template = Data(descriptions.dropFirst(16))
        let configs = try template.children(from: 86).filter { $0.name == "avcC" }
        guard configs.count == 1, let avc = configs.first, avc.range.count >= 15,
              template[avc.range.lowerBound + 8] == 1, template[avc.range.lowerBound + 12] & 3 == 3 else { return nil }

        let sizes = try field("stsz"), sync = try field("stss"), chunks = try field("stsc")
        let wide = boxes.contains { $0.name == "co64" }
        let offsets = try field(wide ? "co64" : "stco")
        let stride = wide ? 8 : 4
        guard sizes.count >= 20, sizes.word(12) == 0, sizes.word(16) <= 1_000_000,
              sizes.count == 20 + 4 * sizes.word(16),
              sync.count >= 20, sync.word(12) <= 8192, sync.count == 16 + 4 * sync.word(12),
              chunks.count >= 28, chunks.count == 16 + 12 * chunks.word(12), chunks.word(16) == 1,
              offsets.count >= 20, offsets.count == 16 + stride * offsets.word(12),
              !boxes.contains(where: { ["senc", "saiz", "saio", "stz2", wide ? "stco" : "co64"].contains($0.name) })
        else { return nil }

        // Split a chunk only where a new description begins. stsc uses
        // one-based indices for both chunks and sample descriptions.
        var entries = [Data](), ids = [Configuration: Int]()
        var map = Data(), positions = Data(), keys = Data()
        var sample = 0, key = 16, row = 16, active = 0, lastCount = 0, lastID = 0
        func appendChunk(_ offset: Int, _ count: Int) {
            if count != lastCount || active != lastID {
                map += word(positions.count / 8 + 1) + word(count) + word(active)
                lastCount = count
                lastID = active
            }
            var value = UInt64(offset).bigEndian
            withUnsafeBytes(of: &value) { positions.append(contentsOf: $0) }
        }
        let sampleCount = sizes.word(16)
        let profile = avc.range.lowerBound + 9
        var headerMismatch = false
        var skipped = IndexSet(), recovering = false
        // Inspect dependent pictures only on smaller local captures.
        // Combined with the sync limit above, at most 39 MiB of NAL data.
        let scanAll = sampleCount <= 100_000 && media.count <= 512 << 20
        let canSkip = boxes.allSatisfy {
            ["stsd", "stsc", "stsz", "stss", "stco", "co64", "stts", "free"].contains($0.name)
        }
        var previousEnd = media.lowerBound
        for chunk in 1...offsets.word(12) {
            if row + 12 < chunks.count && chunks.word(row + 12) == chunk { row += 12 }
            guard chunks.word(row + 8) == 1 else { throw invalid }
            let base = 16 + (chunk - 1) * stride
            var offset = wide ? try offsets.wide(base) : offsets.word(base)
            let count = chunks.word(row + 4)
            guard count > 0, count <= sampleCount - sample,
                  offset >= previousEnd, media.contains(offset) else { throw invalid }
            var start = offset, run = 0
            for _ in 0..<count {
                if sample % 512 == 0 { try Task.checkCancellation() }
                let length = sizes.word(20 + 4 * sample)
                sample += 1
                guard length > 0, length <= media.upperBound - offset else { throw invalid }
                let syncSample = key < sync.count && sample == sync.word(key)
                if syncSample {
                    try Task.checkCancellation()
                    key += 4
                }
                if syncSample || (canSkip && scanAll && !recovering) {
                    switch try picture(file, offset: offset, count: length, sync: syncSample) {
                    case .key(let config) where syncSample:
                        if active == 0 {
                            headerMismatch = !template[profile..<(profile + 3)].elementsEqual(config.sps[1...3])
                        }
                        if ids[config] == nil {
                            guard entries.count < 32 else { return nil }
                            entries.append(try config.entry(from: template))
                            ids[config] = entries.count
                        }
                        if let next = ids[config], active != next {
                            if run > 0 { appendChunk(start, run); start = offset; run = 0 }
                            active = next
                        }
                        recovering = false
                        keys += word(sample - skipped.count)
                    case .damaged:
                        guard canSkip else { return nil }
                        recovering = true
                    default: break
                    }
                }
                guard active > 0 else { return nil }
                if recovering {
                    if run > 0 { appendChunk(start, run); run = 0 }
                    skipped.insert(sample - 1)
                    start = offset + length
                } else {
                    run += 1
                }
                offset += length
            }
            if run > 0 { appendChunk(start, run) }
            previousEnd = offset
        }
        guard let first = entries.first, sample == sampleCount, key == sync.count,
              row + 12 == chunks.count else { return nil }
        analysis = VideoAnalysis(samples: sampleCount, omitted: skipped, headerMismatch: headerMismatch,
                                 resolutionChanges: entries.contains { $0.word(32) != first.word(32) })
        guard headerMismatch || !skipped.isEmpty || analysis.resolutionChanges else { return table }
        var result = Data()
        if !skipped.isEmpty {
            result += try repairedTiming(field("stts"), sizes: sizes, skipped: skipped)
        }
        for box in boxes {
            if !skipped.isEmpty && (box.name == "stts" || box.name == "stsz") { continue }
            switch box.name {
            case "stsd": result += avcAtom("stsd", word(0) + word(entries.count) + entries.reduce(Data(), +))
            case "stsc": result += avcAtom("stsc", word(0) + word(map.count / 12) + map)
            case "stco", "co64": result += avcAtom("co64", word(0) + word(positions.count / 8) + positions)
            case "stss": result += avcAtom("stss", word(0) + word(keys.count / 4) + keys)
            default: result.append(table[box.range])
            }
        }
        return avcAtom("stbl", result)
    }
}

struct Box {
    let name: String
    let range: Range<Int>
}

extension Data {
    func word(_ i: Int) -> Int {
        withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
    }

    func wide(_ i: Int) throws -> Int {
        guard word(i) < 0x80000000 else { throw CocoaError(.fileReadCorruptFile) }
        return (word(i) << 32) | word(i + 4)
    }

    func children(from start: Int = 8, to end: Int? = nil) throws -> [Box] {
        let limit = end ?? count
        var result = [Box]()
        var i = start
        while i < limit {
            guard limit - i >= 8, result.count < 4096 else { throw CocoaError(.fileReadCorruptFile) }
            let size = word(i)
            guard size >= 8, size <= limit - i else { throw CocoaError(.fileReadCorruptFile) }
            result.append(Box(name: String(decoding: self[(i + 4)..<(i + 8)], as: UTF8.self), range: i..<(i + size)))
            i += size
        }
        return result
    }

    func child(_ name: String, in parent: Box) throws -> Box {
        let children = try children(from: parent.range.lowerBound + 8, to: parent.range.upperBound)
        guard let box = children.first(where: { $0.name == name }) else { throw CocoaError(.fileReadCorruptFile) }
        return box
    }
}

private func short(_ value: UInt16) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
}

func word(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
}

func avcAtom(_ type: String, _ body: Data) -> Data {
    word(body.count + 8) + Data(type.utf8) + body
}
