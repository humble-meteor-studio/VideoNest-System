// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Foundation

/// Copy RIFF/AVI and OpenDML AVIX segments to QuickTime. Rebuild sample tables
/// in movi order and preserve empty video ticks. The virtual reader can use
/// matching OpenDML indexes only if they tile the whole segment without gaps.
enum AVIContainer {
    enum Failure: LocalizedError {
        case unsupported, legacyCodec, packedOrReordered, decoderRequired, trackOffset
        var errorDescription: String? {
            switch self {
            case .packedOrReordered:
                "This AVI uses packed frames or B-frames. Try an indexed MPEG-4 Part 2 copy with MP3 or 16-bit PCM audio."
            case .decoderRequired:
                "This AVI uses an unsupported legacy video or WMA audio track. Try an MP4 copy with H.264 video and AAC audio."
            case .trackOffset:
                "This AVI has a delayed track that VideoNest cannot synchronize. Try an MP4 copy that preserves the audio timing."
            case .unsupported, .legacyCodec:
                "This AVI may be incomplete or use unsupported tracks. Check the original or try an MP4 copy with H.264 video and AAC audio."
            }
        }
    }

    // AVFoundation can report only the first RIFF segment as a playable movie.
    @concurrent static func hasContinuation(_ source: URL) async -> Bool {
        guard source.isFileURL, !source.path.utf8.contains(0),
              source.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { return false }
        let fd = open(source.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        var header = [UInt8](repeating: 0, count: 12)
        guard pread(fd, &header, 12, 0) == 12, header.starts(with: "RIFF".utf8),
              header[8...].elementsEqual("AVI ".utf8) else { return false }
        let size = header[4..<8].reversed().reduce(Int64.zero) { ($0 << 8) | Int64($1) }
        let next = 8 + size + size % 2
        return next + 12 <= info.st_size && pread(fd, &header, 12, next) == 12 &&
            header.starts(with: "RIFF".utf8) && header[8...].elementsEqual("AVIX".utf8)
    }

    // Make a MOV index whose sample offsets point directly inside the AVI.
    // The existing RIFF traversal and validation are shared with the writer.
    static func virtualMovie(input: Int32, size: Int) async throws -> (Data, Data) {
        let reader = AVIReader(input, nil)
        try await reader.writeMovie(size: size, previewURL: nil, onPreview: nil)
        let size64 = withUnsafeBytes(of: UInt64(size + 16).bigEndian) { Data($0) }
        return (AVIReader.ftyp + words(1) + Data("mdat".utf8) + size64, try reader.movie(partial: false))
    }

    @concurrent static func copy(_ source: URL, to output: URL, previewURL: URL? = nil,
                                 onPreview: (@Sendable () async -> Void)? = nil) async throws {
        try Task.checkCancellation()
        for url in [source, output, previewURL].compactMap({ $0 }) {
            guard url.isFileURL, !url.path.utf8.contains(0),
                  url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw invalidAVI }
        }
        let fd = open(source.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw invalidAVI }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (12...68_719_476_736).contains(info.st_size) else { throw invalidAVI }
        let dst = open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard dst >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let writer = FileHandle(fileDescriptor: dst, closeOnDealloc: true)
        do {
            try await AVIReader(fd, writer).writeMovie(size: Int(info.st_size), previewURL: previewURL, onPreview: onPreview)
            try writer.close()
            try Task.checkCancellation()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }
}

private let invalidAVI = AVIContainer.Failure.unsupported

private extension Data {
    func little(_ i: Int, _ count: Int = 4) -> Int {
        self[i..<(i + count)].reversed().reduce(0) { ($0 << 8) | Int($1) }
    }
    func fourCC(_ i: Int) -> String { String(decoding: self[i..<(i + 4)], as: UTF8.self) }
    mutating func add(_ n: Int) {
        Swift.withUnsafeBytes(of: UInt32(n).bigEndian) { append(contentsOf: $0) }
    }
}

private final class AVIReader {
    private let input: Int32
    private let output: FileHandle?
    private var tracks = [AVITrack]()
    private var indexes = [Data]()
    private var needsJoinedMP3 = false
    private var chunksRead = 0
    private var position = 0

    init(_ fd: Int32, _ file: FileHandle?) { input = fd; output = file }

    private func read(_ pos: Int, _ count: Int) throws -> Data {
        guard (1...16_777_216).contains(count) else { throw invalidAVI }
        var result = Data(count: count)
        let bytes = result.withUnsafeMutableBytes { pread(input, $0.baseAddress, count, off_t(pos)) }
        guard bytes == count else { throw invalidAVI }
        return result
    }

    private func chunks(_ range: Range<Int>, visit: (String, Range<Int>) async throws -> Void) async throws {
        var offset = range.lowerBound
        while offset < range.upperBound {
            try Task.checkCancellation()
            chunksRead += 1
            guard chunksRead <= 500_000, range.upperBound - offset >= 8 else { throw invalidAVI }
            let h = try read(offset, 8)
            let size = h.little(4)
            let body = offset + 8
            offset = body + size + size % 2
            guard offset <= range.upperBound else { throw invalidAVI }
            let id = h.fourCC(0)
            if id == "LIST" {
                guard size >= 4 else { throw invalidAVI }
                try await visit("LIST" + read(body, 4).fourCC(0), (body + 4)..<(body + size))
            } else {
                try await visit(id, body..<(body + size))
            }
        }
    }

    static let ftyp = atom("ftyp", Data("qt  ".utf8) + words(0) + Data("qt  ".utf8))

    func writeMovie(size: Int, previewURL: URL?, onPreview: (@Sendable () async -> Void)?) async throws {
        let ftyp = Self.ftyp
        try output?.write(contentsOf: ftyp + words(1) + Data("mdat".utf8) + words(0, 0))
        position = ftyp.count + 16
        var next = 0, segments = 0, published = false
        while next < size {
            try Task.checkCancellation()
            segments += 1
            guard segments <= 1024, size - next >= 12 else { throw invalidAVI }
            let header = try read(next, 12)
            let length = header.little(4)
            let end = next + 8 + length
            guard header.fourCC(0) == "RIFF", header.fourCC(8) == (next == 0 ? "AVI " : "AVIX"),
                  length >= 4, end <= size, length.isMultiple(of: 2) else { throw invalidAVI }
            var sawMovie = false
            try await chunks((next + 12)..<end) { id, body in
                switch id {
                case "LISThdrl":
                    guard tracks.isEmpty, segments == 1 else { throw invalidAVI }
                    var count: Int?
                    var streams = [(header: Data, format: Data, index: Data)]()
                    try await chunks(body) { kind, contents in
                        if kind == "avih" {
                            guard contents.count >= 56, count == nil else { throw invalidAVI }
                            let h = try read(contents.lowerBound, 56)
                            guard h.little(12) & 32 == 0 else { throw invalidAVI } // AVIF_MUSTUSEINDEX
                            count = h.little(24)
                        }
                        if kind == "LISTstrl" {
                            guard streams.count < 2 else { throw invalidAVI }
                            streams.append(try await readTrack(contents))
                        }
                    }
                    // A DivX 3 video can request the decoder before we see the
                    // audio header. Check every dwStart first. The demuxer can
                    // normalize offsets to zero and hide a delayed track.
                    guard count == streams.count,
                          streams.filter({ $0.header.fourCC(0) == "vids" }).count == 1 else { throw invalidAVI }
                    tracks = try streams.map { try AVITrack($0.header, $0.format) }
                    indexes = streams.map { $0.index }
                case "LISTmovi":
                    guard !tracks.isEmpty, !sawMovie else { throw invalidAVI }
                    sawMovie = true
                    if output == nil, try indexedSamples(in: body, segment: segments - 1) { return }
                    try await chunks(body) { kind, data in
                        if kind == "LISTrec " { try await chunks(data, visit: sample) }
                        else { try sample(kind, data) }
                        if !published, let url = previewURL, let onPreview,
                           tracks.allSatisfy({ $0.elapsedMS >= 12_000 }) {
                            published = true
                            if try publish(url, headerSize: ftyp.count) {
                                try Task.checkCancellation()
                                await onPreview()
                            }
                        }
                    }
                case "RIFF": throw invalidAVI
                default: break
                }
            }
            guard sawMovie else { throw invalidAVI }
            next = end
        }
        if needsJoinedMP3 { throw AVIContainer.Failure.legacyCodec }
        if let output { try finish(output, headerSize: ftyp.count, partial: false) }
    }

    /// Take an independent APFS snapshot only once. If cloning isn't available,
    /// keep the original sequential path without a second full-size copy.
    private func publish(_ url: URL, headerSize: Int) throws -> Bool {
        guard let output, fclonefileat(output.fileDescriptor, AT_FDCWD, url.path, 0) == 0 else { return false }
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(position))
            try finish(file, headerSize: headerSize, partial: true)
            return true
        } catch {
            try? FileManager.default.removeItem(at: url)
            try Task.checkCancellation()
            return false
        }
    }

    func movie(partial: Bool) throws -> Data {
        for track in tracks { try track.finish(partial: partial) }
        let duration = tracks.map(\.duration).max() ?? 0
        var movie = atom("mvhd", words(0, 0, 0, 1000, duration, 65536, 1 << 24, 0, 0)
                         + identity + Data(count: 24) + words(tracks.count + 1))
        for (index, track) in tracks.enumerated() {
            movie += try track.atomData(id: index + 1)
        }
        return atom("moov", movie)
    }

    private func finish(_ file: FileHandle, headerSize: Int, partial: Bool) throws {
        try file.write(contentsOf: movie(partial: partial))
        try file.seek(toOffset: UInt64(headerSize + 8))
        try file.write(contentsOf: withUnsafeBytes(of: UInt64(position - headerSize).bigEndian) { Data($0) })
    }

    private func readTrack(_ range: Range<Int>) async throws -> (header: Data, format: Data, index: Data) {
        var header: Data?, format: Data?
        var index = Data()
        try await chunks(range) { kind, data in
            if kind == "strh" {
                guard data.count >= 48, header == nil else { throw invalidAVI }
                header = try read(data.lowerBound, 48)
            } else if kind == "indx", output == nil, (24...65_536).contains(data.count) {
                index = try read(data.lowerBound, data.count)
            } else if kind == "strf" {
                guard data.count <= 65_536, format == nil else { throw invalidAVI }
                format = try read(data.lowerBound, data.count)
            }
        }
        guard let header, let format, ["vids", "auds"].contains(header.fourCC(0)) else { throw invalidAVI }
        guard header.little(28) == 0 else { throw AVIContainer.Failure.trackOffset }
        return (header, format, index)
    }

    // A cold OpenDML file can otherwise require hundreds of thousands of
    // disjoint reads. Only the MJPEG/PCM subset has independently decodable
    // chunks with fixed timing. Defer other layouts to the sequential scan.
    private func indexedSamples(in body: Range<Int>, segment: Int) throws -> Bool {
        guard tracks.allSatisfy({ $0.codec == "jpeg" || $0.codec == "sowt" }) else { return false }
        var entries = [(offset: Int, bytes: Int, track: Int)]()
        var end = body.upperBound
        for i in tracks.indices.reversed() {
            let index = indexes[i]
            let id = "0" + String(i)
            let kind = id + (tracks[i].video ? "dc" : "wb")
            let entry = 24 + segment * 16
            guard index.count >= entry + 16, index.little(0) == 4, index.fourCC(8) == kind,
                  index.little(4) > segment, index.little(4) <= (index.count - 24) / 16 else { return false }
            let length = index.little(entry + 8)
            guard (40...4_000_032).contains(length), length <= end - body.lowerBound else { return false }
            end -= length
            // Derive the index position from the end of movi, never by
            // seeking to an unverified 64-bit offset from the file.
            guard index.little(entry, 8) == end else { return false }
            let table = try read(end, length)
            let count = table.little(12)
            guard table.fourCC(0) == "ix" + id, table.little(4) == length - 8,
                  table.little(8) == 0x01000002, table.fourCC(16) == kind,
                  table.little(20, 8) == body.lowerBound - 4,
                  length == 32 + 8 * count, chunksRead + entries.count + count <= 500_000 else { return false }
            var last = body.lowerBound
            for j in 0..<count {
                if j.isMultiple(of: 1024) { try Task.checkCancellation() }
                let pos = body.lowerBound - 4 + table.little(32 + j * 8)
                let size = table.little(36 + j * 8)
                guard pos >= last + 8, (1...16_777_216).contains(size), pos + size <= end,
                      tracks[i].video ? size >= 2 : size.isMultiple(of: tracks[i].channels * 2)
                else { return false }
                if j == 0 || j == count - 1 {
                    let head = try read(pos - 8, 10)
                    guard head.fourCC(0) == kind, head.little(4) == size,
                          !tracks[i].video || head.little(8, 2) == 0xD8FF else { return false }
                }
                entries.append((pos, size, i))
                last = pos + size
            }
        }
        entries.sort { $0.offset < $1.offset }
        var cursor = body.lowerBound
        for e in entries {
            guard e.offset == cursor + 8 else { return false }
            cursor = e.offset + e.bytes + (e.bytes & 1)
        }
        guard cursor == end else { return false }
        chunksRead += entries.count
        for e in entries {
            tracks[e.track].recordChunk(size: e.bytes, at: position + e.offset)
        }
        return true
    }

    private func sample(_ kind: String, _ range: Range<Int>) throws {
        if kind == "JUNK" || kind.hasPrefix("ix") { return }
        guard kind.count == 4, let index = Int(kind.prefix(2)), tracks.indices.contains(index) else { throw invalidAVI }
        let t = tracks[index]
        if t.video {
            guard kind.hasSuffix("dc") || kind.hasSuffix("db") else { throw invalidAVI }
            if range.isEmpty { try t.skip(); return }
        } else {
            guard kind.hasSuffix("wb") else { throw invalidAVI }
            if t.codec == ".mp2" && range.isEmpty { return }
            if t.codec == ".mp3" {
                if needsJoinedMP3 { return }
                // Some AVI muxers emit empty audio chunks as interleave padding.
                guard !range.isEmpty else { return }
                let bytes = try read(range.lowerBound, range.count)
                let offset = output == nil ? position + range.lowerBound : position
                do {
                    let written = try t.recordMP3(bytes, at: offset, output: output)
                    if output != nil { position += written }
                } catch AVIContainer.Failure.legacyCodec where output == nil {
                    // Keep scanning video for B pictures even if an earlier MP3
                    // frame spans chunks. Simple video still uses the copy path.
                    needsJoinedMP3 = true
                }
                return
            }
            guard !range.isEmpty else { throw invalidAVI }
        }
        guard let output else {
            // AVC needs byte rewriting, so leave that case to the copy path.
            guard t.codec != "avc1", range.count <= 16_777_216 else { throw invalidAVI }
            let size = t.audioStride > 0 ? 0 : t.codec == "jpeg" ? min(2, range.count) : range.count
            let sample = size == 0 ? Data() : try read(range.lowerBound, size)
            try t.record(sample, at: position + range.lowerBound, byteCount: range.count)
            return
        }
        let data = try t.reframeAVC(read(range.lowerBound, range.count))
        try t.record(data, at: position)
        try output.write(contentsOf: data)
        position += data.count
    }
}

private final class AVITrack {
    let video: Bool, codec: String, scale: Int, step: Int, expected: Int
    var width = 0, height = 0, channels = 0, duration = 0
    // A non-zero stride means one fixed-size audio frame per sample.
    private(set) var audioStride = 0
    private var extra = Data()
    private var sizes = [Int](), offsets = [Int](), lengths = [Int](), keys = [Int]()
    private var ticks = 0

    init(_ h: Data, _ fmt: Data) throws {
        expected = h.little(32)
        video = h.fourCC(0) == "vids"
        if video {
            guard fmt.count >= 40, (40...fmt.count).contains(fmt.little(0)) else { throw invalidAVI }
            width = fmt.little(4)
            height = fmt.little(8)
            step = h.little(20)
            scale = h.little(24)
            guard (1...8192).contains(width), (1...8192).contains(height),
                  (1...1_000_000).contains(step), (step...step * 240).contains(scale) else { throw invalidAVI }
            let fourCC = fmt.fourCC(16).uppercased()
            // These tags are candidates only. The decoder independently checks
            // stream IDs, timestamps, indexing, dimensions and audio format.
            if ["DIV3", "DIV4", "DIV5", "DIV6", "MP43", "MPG3", "AP41", "COL1", "COL0"].contains(fourCC) {
                throw AVIContainer.Failure.decoderRequired
            }
            let isMPEG4 = ["XVID", "DIVX", "DX50", "FMP4", "MP4V"].contains(fourCC)
            guard fmt.little(0) == 40 || isMPEG4 || ["MPEG", "MPG1"].contains(fourCC) else { throw invalidAVI }
            switch fourCC {
            case "FMP4", "DIVX", "DX50", "XVID", "MP4V":
                codec = "mp4v"
                // A VOL may live after BITMAPINFOHEADER instead of the first I picture.
                if (45...8232).contains(fmt.count) {
                    let header = Data(fmt.dropFirst(40))
                    if header.starts(with: [0, 0, 1]),
                       header.range(of: Data([0, 0, 1, 0x20])) != nil,
                       header.range(of: Data([0, 0, 1, 0xB6])) == nil {
                        extra = header
                    }
                }
            case "H264", "AVC1", "X264": codec = "avc1"
            case "MPEG", "MPG1": codec = "mp1v"
            case "MJPG", "JPEG": codec = "jpeg"
            default: throw invalidAVI
            }
        } else {
            guard h.fourCC(0) == "auds", fmt.count >= 16 else { throw invalidAVI }
            channels = fmt.little(2, 2)
            scale = fmt.little(4)
            guard (1...2).contains(channels), (8000...48000).contains(scale) else { throw invalidAVI }
            switch fmt.little(0, 2) {
            case 0x160, 0x161: throw AVIContainer.Failure.decoderRequired
            case 1 where fmt.little(14, 2) == 16 && fmt.little(12, 2) == channels * 2:
                codec = "sowt"; step = 1; audioStride = channels * 2
            case 1, 6, 7:
                guard fmt.little(14, 2) == 8, fmt.little(12, 2) == channels,
                      fmt.little(8) == scale * channels else { throw invalidAVI }
                let tag = fmt.little(0, 2)
                codec = tag == 1 ? "raw " : (tag == 6 ? "alaw" : "ulaw")
                step = 1; audioStride = channels
            case 80 where [32000, 44100, 48000].contains(scale):
                codec = ".mp2"; step = 1152
            case 85 where [32000, 44100, 48000].contains(scale):
                codec = ".mp3"; step = 1152
            default: throw invalidAVI
            }
        }
    }

    // Baseline AVC in Annex B carries parameter sets in band. Preserve each
    // slice and convert only start codes and the sample description for MOV.
    private var sps = Data(), pps = Data()

    func reframeAVC(_ data: Data) throws -> Data {
        guard codec == "avc1" else { return data }
        let prefix = Data([0, 0, 1])
        guard var marker = data.range(of: prefix), marker.lowerBound <= 1,
              marker.lowerBound == 0 || data[0] == 0 else { throw invalidAVI }
        var result = Data(), sliceType: UInt8?, count = 0
        while true {
            try Task.checkCancellation()
            count += 1
            let start = marker.upperBound
            let next = data.range(of: prefix, in: start..<data.count)
            var end = next?.lowerBound ?? data.count
            if end > start && next != nil && data[end - 1] == 0 { end -= 1 }
            guard count <= 128, end > start, data[start] & 0x80 == 0 else { throw invalidAVI }
            let type = data[start] & 31
            let unit = data[start..<end]
            switch type {
            case 7:
                guard (4...65535).contains(unit.count), data[start + 1] == 66,
                      sps.isEmpty || sps == unit else { throw invalidAVI }
                sps = Data(unit)
            case 8:
                guard (2...65535).contains(unit.count), pps.isEmpty || pps == unit else { throw invalidAVI }
                pps = Data(unit)
            case 1, 5, 6, 9, 12:
                if type == 1 || type == 5 {
                    guard sliceType == nil || sliceType == type else { throw invalidAVI }
                    sliceType = type
                }
                result.add(unit.count)
                result.append(unit)
            default: throw invalidAVI
            }
            guard let next else { break }
            marker = next
        }
        guard let sliceType, !sps.isEmpty, !pps.isEmpty, !offsets.isEmpty || sliceType == 5 else { throw invalidAVI }
        if sliceType == 5 { keys.append(offsets.count + 1) }
        return result
    }

    func skip() throws {
        guard !lengths.isEmpty else { throw invalidAVI }
        lengths[lengths.count - 1] += step
        ticks += step
    }

    func record(_ data: Data, at pos: Int, byteCount: Int? = nil) throws {
        let count = byteCount ?? data.count
        if video {
            if codec == "mp4v" {
                let vop = Data([0, 0, 1, 0xB6])
                guard let frame = data.range(of: vop), frame.upperBound < data.count else { throw invalidAVI }
                let type = data[frame.upperBound] >> 6
                // Some Xvid files signal Advanced Simple Profile but contain only
                // I and P pictures. Only route actual B or packed pictures to the helper.
                if type == 2 || data.range(of: vop, in: frame.upperBound..<data.count) != nil {
                    throw AVIContainer.Failure.packedOrReordered
                }
                guard type <= 1 else { throw invalidAVI }
                if type == 0 { keys.append(offsets.count + 1) }
                if offsets.isEmpty {
                    let end = data.range(of: Data([0, 0, 1, 0xB3]))?.lowerBound ?? frame.lowerBound
                    guard type == 0, end <= frame.lowerBound else { throw invalidAVI }
                    if end == 0 {
                        guard !extra.isEmpty else { throw invalidAVI }
                    } else {
                        guard (5...8192).contains(end), data.starts(with: [0, 0, 1]) else { throw invalidAVI }
                        extra = data.prefix(end)
                    }
                }
            } else if codec == "mp1v" {
                if try MPEG1AVI.picture(data, width: width, height: height) { keys.append(offsets.count + 1) }
                guard !keys.isEmpty else { throw invalidAVI }
            } else if codec == "jpeg" {
                guard data.starts(with: [255, 216]) else { throw invalidAVI }
            }
        } else if codec == ".mp2" {
            try MPEG1AVI.audioFrame(data, channels: channels, rate: scale)
        } else {
            guard audioStride > 0, count.isMultiple(of: audioStride) else { throw invalidAVI }
        }
        recordChunk(size: count, at: pos)
    }

    // One MPEG-1 Layer III frame may be split across interleaved chunks.
    // The virtual reader needs contiguous bytes. Only the copy route can join
    // fragments, and writes complete frames so offsets never span a video chunk.
    private var mp3Tail = Data()

    func recordMP3(_ bytes: Data, at pos: Int, output: FileHandle?) throws -> Int {
        let data = mp3Tail.isEmpty ? bytes : mp3Tail + bytes
        var i = 0
        while data.count - i >= 4 {
            guard offsets.count < 500_000 else { throw invalidAVI }
            let size = try MPEG1AVI.audioFrameLength(data, at: i, channels: channels, rate: scale, layer: .mp3)
            guard size <= data.count - i else { break }
            sizes.append(size)
            offsets.append(pos + i)
            lengths.append(step)
            ticks += step
            i += size
        }
        // At most 1440 bytes can remain, one byte short of the longest frame.
        guard i == data.count || output != nil else { throw AVIContainer.Failure.legacyCodec }
        mp3Tail = i == data.count ? Data() : Data(data[i...])
        if i > 0 { try output?.write(contentsOf: data.prefix(i)) }
        return i
    }

    func recordChunk(size count: Int, at pos: Int) {
        sizes.append(count)
        offsets.append(pos)
        let length = audioStride > 0 ? count / audioStride : step
        lengths.append(length)
        ticks += length
    }

    var elapsedMS: Int { (ticks * 1000 + scale / 2) / scale }

    func finish(partial: Bool) throws {
        guard !offsets.isEmpty, ticks <= Int(UInt32.max), partial || mp3Tail.isEmpty,
              !video || partial || ticks / step == expected else { throw invalidAVI }
        duration = elapsedMS
        guard duration <= Int(UInt32.max) else { throw invalidAVI }
    }

    private func sampleEntry() -> Data {
        if video {
            var fields = words(0, 1) + Data(count: 16) + words(width << 16 | height, 72 << 16, 72 << 16, 0)
            fields += Data([0, 1]) + Data(count: 32) + words(24 << 16 | 65535)
            if codec == "mp4v" {
                fields += MPEG4SampleDescription.esds(extra)
            }
            if codec == "avc1" {
                var config = Data([1, sps[1], sps[2], sps[3], 255, 225])
                config += words(sps.count).suffix(2) + sps
                config.append(1)
                config += words(pps.count).suffix(2) + pps
                fields += atom("avcC", config)
            }
            return atom(codec, fields)
        }
        if codec == ".mp3" || codec == ".mp2" {
            return atom(codec, words(0, 1, 1 << 16, 0, channels << 16 | 16, 0xFFFE0000,
                                     scale << 16, step, 0, 0, 2))
        }
        let bits = audioStride * 8 / channels
        return atom(codec, words(0, 1, 0, 0, channels << 16 | bits, 0, scale << 16))
    }

    func atomData(id: Int) throws -> Data {
        let volume = video ? 0 : 1 << 24
        let dimensions = words(width << 16, height << 16)
        let track = atom("tkhd", words(3, 0, 0, id, 0, duration, 0, 0, 0, volume) + identity + dimensions)
        var media = atom("mdhd", words(0, 0, 0, scale, ticks, 0))
        media += atom("hdlr", words(0, 0) + Data((video ? "vide" : "soun").utf8) + Data(count: 13))
        var info = video ? atom("vmhd", words(1, 0, 0)) : atom("smhd", words(0, 0))
        info += atom("dinf", atom("dref", words(0, 1) + atom("url ", words(1))))
        let fixed = audioStride > 0
        var table = atom("stsd", words(0, 1) + sampleEntry())
        var times = Data(), layout = Data(), positions = words(0, offsets.count)
        var sizesTable = fixed ? words(0, audioStride, ticks) : words(0, 0, offsets.count)
        let wide = (offsets.last ?? 0) > Int(UInt32.max)
        var run = 0
        for i in offsets.indices {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            if wide {
                withUnsafeBytes(of: UInt64(offsets[i]).bigEndian) { positions.append(contentsOf: $0) }
            } else {
                positions.add(offsets[i])
            }
            if !fixed { sizesTable.add(sizes[i]) }
            if fixed {
                if i == 0 || lengths[i] != lengths[i - 1] { layout += words(i + 1, lengths[i], 1) }
            } else if i + 1 == lengths.count || lengths[i + 1] != lengths[i] {
                times += words(i + 1 - run, lengths[i])
                run = i + 1
            }
        }
        if fixed { times = words(ticks, 1) } else { layout = words(1, 1, 1) }
        table += atom("stts", words(0, times.count / 8) + times)
        if !keys.isEmpty {
            var sync = words(0, keys.count)
            for value in keys { sync.add(value) }
            table += atom("stss", sync)
        }
        table += atom("stsc", words(0, layout.count / 12) + layout)
        table += atom("stsz", sizesTable) + atom(wide ? "co64" : "stco", positions)
        media += atom("minf", info + atom("stbl", table))
        return atom("trak", track + atom("mdia", media))
    }
}

// Shared by AVI and ASF. MPEG-4 descriptors use 7-bit groups with a
// continuation bit. Codec configurations often include long encoder tags.
enum MPEG4SampleDescription {
    static func esds(_ extra: Data) -> Data {
        func descriptor(_ tag: UInt8, _ body: Data) -> Data {
            var n = body.count
            var length = [UInt8(n & 127)]
            while n >= 128 {
                n >>= 7
                length.append(0x80 | UInt8(n & 127))
            }
            return Data([tag]) + Data(length.reversed()) + body
        }
        let decoder = Data([0x20, 0x11]) + Data(count: 11) + descriptor(5, extra)
        let stream = Data([0, 1, 0]) + descriptor(4, decoder) + descriptor(6, Data([2]))
        return atom("esds", words(0) + descriptor(3, stream))
    }
}

private let identity = words(65536, 0, 0, 0, 65536, 0, 0, 0, 1 << 30)
private func words(_ entries: Int...) -> Data { entries.reduce(into: Data()) { $0.add($1) } }
private func atom(_ type: String, _ body: Data) -> Data { words(body.count + 8) + Data(type.utf8) + body }
