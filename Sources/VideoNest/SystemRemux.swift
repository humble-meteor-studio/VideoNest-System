// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Index selected Matroska and WebM tracks as a virtual or disposable MP4.
/// The caller owns temporary file cleanup, including after failure.
enum SystemRemux {
    enum TrackLoss: LocalizedError {
        case captions, extras
        var errorDescription: String? {
            switch self {
            case .captions: "The editor cannot retain embedded subtitles."
            case .extras: "The editor cannot retain Matroska attachments or chapters."
            }
        }
    }

    enum UnsupportedTrack: LocalizedError {
        case hevc, vp8, audio(String)

        var errorDescription: String? {
            switch self {
            case .hevc: "This HEVC (H.265) track cannot play directly from MKV. Try a compatible MP4 or MOV copy."
            case .vp8: "This VP8 file cannot play. Use constant-rate video without hidden frames and Opus or Vorbis audio."
            case .audio(let name): "The \(name) audio track cannot play in this file. Try reviewing without sound, or use a copy with AAC audio in MP4."
            }
        }
    }

    // Point samples into the original Matroska payload. Only the small tx3g
    // subtitle records require new bytes at the end of the virtual mdat.
    static func virtualMovie(input: Int32, size: Int, videoOnly: Bool) async throws -> (Data, Data) {
        let reader = Matroska(input: input, output: nil, videoOnly: videoOnly)
        try await reader.convert(size: size, previewURL: nil, onPreview: nil)
        let head = Matroska.header + u32(1) + ascii("mdat") + u64(16 + size + reader.text.count)
        return (head, try reader.text + reader.movie())
    }

    @concurrent static func copy(_ source: URL, to output: URL, videoOnly: Bool = false,
                                 requireAllTracks: Bool = false, previewURL: URL? = nil,
                                 onPreview: (@Sendable () async -> Void)? = nil) async throws {
        try Task.checkCancellation()
        do {
            guard !requireAllTracks || !videoOnly else { throw unsupported }
            try await convert(source, to: output, videoOnly: videoOnly, requireAllTracks: requireAllTracks,
                              previewURL: previewURL, onPreview: onPreview)
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }

    private static func convert(_ source: URL, to output: URL, videoOnly: Bool, requireAllTracks: Bool,
                                previewURL: URL?,
                                onPreview: (@Sendable () async -> Void)?) async throws {
        if let previewURL {
            guard previewURL.isFileURL, !previewURL.path.utf8.contains(0),
                  previewURL.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw unsupported }
        }
        guard source.isFileURL, output.isFileURL,
              !source.path.utf8.contains(0), !output.path.utf8.contains(0),
              source.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              output.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw unsupported }
        let input = open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw unsupported }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...68_719_476_736).contains(info.st_size) else { throw unsupported }
        let destination = open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard destination >= 0 else { throw unsupported }
        let file = FileHandle(fileDescriptor: destination, closeOnDealloc: true)
        do {
            let reader = Matroska(input: input, output: file, videoOnly: videoOnly)
            try await reader.convert(size: Int(info.st_size), previewURL: previewURL, onPreview: onPreview,
                                     requireAllTracks: requireAllTracks)
        } catch {
            try? file.close()
            throw error
        }
        try file.close()
    }
}

private struct UnsupportedContainer: LocalizedError {
    var errorDescription: String? {
        "This MKV or WebM file may be incomplete or use unsupported tracks. Check the original or try an MP4 copy with H.264 video and AAC audio."
    }
}
private let unsupported = UnsupportedContainer()

private final class Matroska {
    let input: Int32
    let output: FileHandle?
    var text = Data()
    let videoOnly: Bool
    var omittedAudio = Set<Int>()
    var buffer = Data()
    var start = 0
    var elements = 0
    var packets = 0
    var sampleCount = 0
    var position = 0
    var tracks = [Track]()

    init(input: Int32, output: FileHandle?, videoOnly: Bool) {
        self.videoOnly = videoOnly
        self.input = input
        self.output = output
    }

    // Only read a single sample or a small metadata window at once.
    func bytes(_ range: Range<Int>, limit: Int = 65_536) throws -> Data {
        guard range.count <= limit else { throw unsupported }
        if range.lowerBound < start || range.upperBound > start + buffer.count {
            start = range.lowerBound
            buffer = Data(count: max(output == nil ? 4096 : 65_536, range.count))
            let count = buffer.withUnsafeMutableBytes {
                pread(input, $0.baseAddress, $0.count, off_t(start))
            }
            guard count >= range.count else { throw unsupported }
            buffer.count = count
        }
        return buffer.subdata(in: (range.lowerBound - start)..<(range.upperBound - start))
    }

    func integer(_ range: Range<Int>) throws -> Int {
        guard (1...8).contains(range.count),
              let value = Int(exactly: try bytes(range).reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        else { throw unsupported }
        return value
    }

    // No recursion into arbitrary elements or out-of-parent reads.
    func children(_ range: Range<Int>, _ consume: (Int, Range<Int>) throws -> Void) throws {
        var offset = range.lowerBound
        while offset < range.upperBound {
            let (id, body) = try nextChild(&offset, end: range.upperBound)
            try consume(id, body)
        }
    }

    private func nextChild(_ offset: inout Int, end: Int, root: Bool = false) throws -> (Int, Range<Int>) {
        try Task.checkCancellation()
        elements += 1
        guard elements <= 3_000_000 else { throw unsupported }
        let header = try bytes(offset..<min(offset + 12, end))
        let width = header[0].leadingZeroBitCount + 1
        guard width <= 4, header.count > width else { throw unsupported }
        let length = header[width].leadingZeroBitCount + 1
        guard length <= 8, header.count >= width + length else { throw unsupported }
        let id = header.prefix(width).reduce(0) { $0 << 8 | Int($1) }
        let mask = (1 << (7 * length)) - 1
        let size = header[width..<(width + length)].reduce(0) { $0 << 8 | Int($1) } & mask
        offset += width + length
        // Pipe-recorded files can have a Segment without a backpatched size.
        // Only the single outer Segment may extend to the verified file end.
        if size == mask {
            guard root, id == 0x18538067 else { throw unsupported }
            let body = offset..<end
            offset = end
            return (id, body)
        }
        guard size <= end - offset else { throw unsupported }
        let body = offset..<(offset + size)
        offset += size
        return (id, body)
    }

    static let header = box("ftyp", ascii("isom") + u32(512) + ascii("isomiso2avc1mp41"))

    func convert(size: Int, previewURL: URL?, onPreview: (@Sendable () async -> Void)?,
                 requireAllTracks: Bool = false) async throws {
        // Reserve an extended 64-bit mdat size before writing the first payload.
        try output?.write(contentsOf: Self.header + u32(1) + ascii("mdat") + u64(0))
        position = Self.header.count + 16 + (output == nil ? size : 0)
        var matroska = false, segment = false, info = false
        var offset = 0
        var previewAttempted = false
        while offset < size {
            let (id, body) = try nextChild(&offset, end: size, root: true)
            switch id {
            case 0x1A45DFA3 where !matroska:
                try children(body) { id, field in
                    if id == 0x4282 { matroska = try [ascii("matroska"), ascii("webm")].contains(bytes(field)) }
                }
            case 0x18538067 where matroska && !segment:
                segment = true
                var cursor = body.lowerBound
                while cursor < body.upperBound {
                    let (id, field) = try nextChild(&cursor, end: body.upperBound)
                    switch id {
                    case 0x1549A966 where !info && packets == 0:
                        info = true
                        try children(field) { id, value in
                            if id == 0x2AD7B1 { guard try integer(value) == 1_000_000 else { throw unsupported } }
                        }
                    case 0x1654AE6B where tracks.isEmpty && omittedAudio.isEmpty:
                        try children(field) { id, entry in
                            if id == 0xAE { try track(entry) }
                        }
                        // A file can list audio first. Check video before suggesting silent review.
                        guard let video = tracks.first(where: { $0.type == 1 }) else { throw unsupported }
                        try video.configure()
                        if requireAllTracks, tracks.contains(where: { $0.type == 17 }) {
                            throw SystemRemux.TrackLoss.captions
                        }
                        try configureAlternates(requireAllTracks: requireAllTracks)
                    case 0x1F43B675 where info && !tracks.isEmpty:
                        try cluster(field)
                        if !previewAttempted, let previewURL, let onPreview,
                           cursor < body.upperBound, cursor < size * 9 / 10, canPreview {
                            previewAttempted = true
                            if try snapshot(at: previewURL) {
                                await onPreview()
                                try Task.checkCancellation()
                            }
                        }
                    case 0x1941A469, 0x1043A770:
                        // Linear playback ignores chapter navigation. Never open,
                        // extract or allocate payloads for arbitrary attachments.
                        if requireAllTracks { throw SystemRemux.TrackLoss.extras }
                    case 0x114D9B74, 0x1C53BB6B, 0x1254C367, 0xEC, 0xBF:
                        break
                    default: throw unsupported
                    }
                }
            case 0xEC: break
            default: throw unsupported
            }
        }
        if let output { try finalize(output) }
    }

    // Keep original track IDs. An unsupported alternative may be skipped only
    // when at least one audio track can actually be offered to the player.
    private func configureAlternates(requireAllTracks: Bool) throws {
        var firstFailure: SystemRemux.UnsupportedTrack?
        for track in tracks where track.type != 1 {
            do { try track.configure() }
            catch let reason as SystemRemux.UnsupportedTrack {
                guard !requireAllTracks, track.type == 2, case .audio = reason else { throw reason }
                omittedAudio.insert(track.id)
                if firstFailure == nil { firstFailure = reason }
            }
        }
        if let firstFailure {
            tracks.removeAll { omittedAudio.contains($0.id) }
            guard tracks.contains(where: { $0.type == 2 }) else { throw firstFailure }
        }
    }

    // Snapshot only complete clusters, after a gap-free decode sequence and
    // enough samples in every declared track. Late tracks defer the preview.
    private var canPreview: Bool {
        guard let video = tracks.first(where: { $0.type == 1 }),
              video.samples.count * video.step >= 12 * video.scale else { return false }
        let endMS = video.start + video.samples.count * video.step * 1000 / video.scale
        return tracks.allSatisfy { t in
            guard t.pending == 0, !t.samples.isEmpty else { return false }
            if t.type == 17 { return t.textEnd <= endMS + 250 }
            return abs(t.start + t.samples.count * t.step * 1000 / t.scale - endMS) <= 250
        }
    }

    // APFS snapshots the current extent map without copying the payload. This
    // independent inode gets its own index and mdat size, while the original
    // output remains at the next write position. On other volumes skip preview.
    private func snapshot(at url: URL) throws -> Bool {
        try Task.checkCancellation()
        guard let output, fclonefileat(output.fileDescriptor, AT_FDCWD, url.path, 0) == 0 else { return false }
        let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let snapshot = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            guard try snapshot.seekToEnd() == UInt64(position) else { throw unsupported }
            try finalize(snapshot)
            try snapshot.close()
            try Task.checkCancellation()
            return true
        } catch {
            try? snapshot.close()
            try? FileManager.default.removeItem(at: url)
            try Task.checkCancellation()
            return false
        }
    }

    func movie() throws -> Data {
        guard let video = tracks.first(where: { $0.type == 1 }) else { throw unsupported }
        for track in tracks { try track.finish() }
        let duration = tracks.map(\.duration).max() ?? 0
        var movie = box("mvhd", words(0, 0, 0, 1000, duration, 65536, 1 << 24, 0, 0)
                        + matrix + Data(count: 24) + u32(128))
        let preferredAudio = tracks.first { $0.type == 2 && $0.preferred } ?? tracks.first { $0.type == 2 }
        for track in tracks {
            try Task.checkCancellation()
            let enabled = track === video || track === preferredAudio || (track.type == 17 && track.preferred)
            movie += try track.atom(enabled: enabled, video: video)
        }
        return box("moov", movie)
    }

    private func finalize(_ file: FileHandle) throws {
        try file.write(contentsOf: movie())
        try file.seek(toOffset: UInt64(Self.header.count + 8))
        try file.write(contentsOf: u64(position - Self.header.count))
    }

    func track(_ entry: Range<Int>) throws {
        guard tracks.count + omittedAudio.count < 8, entry.count <= 131_072 else { throw unsupported }
        let t = Track()
        var seen = Set<Int>()
        try children(entry) { id, value in
            guard id == 0xEC || seen.insert(id).inserted else { throw unsupported }
            switch id {
            case 0xD7: t.id = try integer(value)
            case 0x83: t.type = try integer(value)
            case 0x86: t.codec = String(decoding: try bytes(value, limit: 32), as: UTF8.self)
            case 0x63A2: t.extra = try bytes(value)
            case 0x22B59C: t.language = try bytes(value, limit: 3)
            case 0x88: t.preferred = try integer(value) == 1
            case 0x23E383: t.frameNS = try integer(value)
            case 0x56AA: t.delayNS = try integer(value)
            case 0x56BB: guard try integer(value) <= 1_000_000_000 else { throw unsupported }
            case 0xE0:
                var geometry = Set<Int>()
                var displayWidth: Int?, displayHeight: Int?
                try children(value) { id, field in
                    if [0xB0, 0xBA, 0x54B2, 0x54B0, 0x54BA].contains(id), !geometry.insert(id).inserted { throw unsupported }
                    switch id {
                    case 0xB0: t.width = try integer(field)
                    case 0xBA: t.height = try integer(field)
                    case 0x54B0: displayWidth = try integer(field)
                    case 0x54BA: displayHeight = try integer(field)
                    case 0x54B2:
                        guard [0, 4].contains(try integer(field)) else { throw unsupported }
                    case 0x9A, 0x55B0, 0xBF, 0xEC: break
                    default: throw unsupported // e.g. cropping or anamorphic display
                    }
                }
                // Some muxers explicitly repeat both pixel dimensions. Compare
                // only after parsing so field order never changes validation.
                guard (displayWidth ?? t.width) == t.width,
                      (displayHeight ?? t.height) == t.height else { throw unsupported }
            case 0xE1:
                try children(value) { id, field in
                    switch id {
                    case 0x9F: t.channels = try integer(field)
                    case 0xB5:
                        guard field.count == 4 || field.count == 8 else { throw unsupported }
                        let bits = try integer(field)
                        let hz = field.count == 4 ? Double(Float(bitPattern: UInt32(bits))) : Double(bitPattern: UInt64(bits))
                        guard hz.isFinite, hz >= 16000, hz <= 48000, hz.rounded() == hz else { throw unsupported }
                        t.scale = Int(hz)
                    case 0x6264, 0xBF, 0xEC: break
                    default: throw unsupported
                    }
                }
            case 0x9C: t.lacingAllowed = try integer(value) == 1
            case 0x73C5, 0x55EE, 0x536E, 0x22B59D, 0xBF, 0xEC: break
            default: throw unsupported // including encryption, compression, time scaling
            }
        }
        guard seen.contains(0xE0) == (t.type == 1), seen.contains(0xE1) == (t.type == 2),
              (1...126).contains(t.id), !omittedAudio.contains(t.id),
              !tracks.contains(where: { $0.id == t.id || ($0.type == 1 && t.type == 1) }),
              t.language.count == 3, t.language.allSatisfy({ (97...122).contains($0) }),
              t.delayNS <= 1_000_000_000 else { throw unsupported }
        // Only a separate, explicitly requested silent review may omit all audio.
        // Keep subtitle and video track numbers exactly as in the source.
        if videoOnly && t.type == 2 {
            omittedAudio.insert(t.id)
            return
        }
        tracks.append(t)
    }

    func cluster(_ body: Range<Int>) throws {
        var base: Int?
        try children(body) { id, field in
            switch id {
            case 0xE7 where base == nil: base = try integer(field)
            case 0xA3: try block(field, base: base, duration: nil)
            case 0xA0:
                var sample: Range<Int>?, duration: Int?, discard: Int?
                try children(field) { id, value in
                    switch id {
                    case 0xA1 where sample == nil: sample = value
                    case 0x9B where duration == nil: duration = try integer(value)
                    case 0x75A2 where discard == nil:
                        // Only positive end padding for the last Opus or MP3 packet.
                        let n = try integer(value)
                        guard (1..<60_000_000).contains(n), try bytes(value)[0] < 128 else { throw unsupported }
                        discard = n
                    default: throw unsupported
                    }
                }
                guard let sample, duration != nil || discard != nil else { throw unsupported }
                try block(sample, base: base, duration: duration, discardNS: discard)
            case 0xBF, 0xEC, 0xA7, 0xAB: break
            default: throw unsupported
            }
        }
    }

    func block(_ body: Range<Int>, base: Int?, duration: Int?, discardNS: Int? = nil) throws {
        packets += 1
        guard packets <= 1_500_000, let base, base <= 21_600_000, body.count > 4 else { throw unsupported }
        let header = try bytes(body.prefix(4))
        guard header[0] > 128 else { throw unsupported }
        let trackID = Int(header[0]) - 128
        if omittedAudio.contains(trackID) { return }
        guard header[3] & 0x78 == 0, // no invisible frames
              let track = tracks.first(where: { $0.id == trackID }),
              discardNS == nil || track.codec == "A_OPUS" || track.codec == "A_MPEG/L3",
              track.type == 2 || (duration != nil) == (track.type == 17) else { throw unsupported }
        let time = base + Int(Int8(bitPattern: header[1])) * 256 + Int(header[2])
        guard time >= 0 else { throw unsupported }
        let payload = body.dropFirst(4)
        let lacing = (header[3] >> 1) & 3
        if lacing != 0 {
            guard track.type == 2, track.lacingAllowed, duration == nil,
                  payload.count <= 8_388_608 else { throw unsupported }
            let frames = try laceRanges(payload, mode: lacing)
            for (index, frame) in frames.enumerated() {
                try Task.checkCancellation()
                let data = try bytes(frame)
                // Only the first packet carries a timestamp. Derive the rest
                // from the exact sample clock instead of compounding rounding.
                let timestamp = index == 0 ? time : track.start +
                    ((track.samples.count * track.step - (track.overlap?.skipped ?? 0)) * 1000 + track.scale / 2) / track.scale
                _ = try track.check(data, time: timestamp, key: false)
                try append(data, to: track, timing: 0, source: frame)
            }
            if let discardNS { try track.trimEnd(discardNS) }
            return
        }
        guard payload.count <= (track.type == 1 ? 8_388_608 : 65_535) else { throw unsupported }
        // Video validation only inspects the VP9 frame prefix. Avoid reading
        // multi-megabyte frames when no payload copy is needed.
        let range = output == nil && track.type == 1 ? payload.prefix(5) : payload
        let data = try bytes(range, limit: 8_388_608)
        if let duration, track.type == 17 {
            guard (1...21_600_000).contains(duration), time >= track.textEnd,
                  String(data: data, encoding: .utf8) != nil else { throw unsupported }
            if time > track.textEnd {
                try append(u16(0), to: track, timing: time - track.textEnd)
            }
            try append(u16(data.count) + data, to: track, timing: duration)
            track.textEnd = time + duration
        } else {
            let composition = try track.check(data, time: time, key: header[3] & 128 != 0)
            if let duration, track.codec != "A_FLAC" {
                guard (1...((track.step * 1000 + track.scale - 1) / track.scale)).contains(duration) else { throw unsupported }
                track.trim = max(0, track.step - duration * track.scale / 1000)
            }
            if let discardNS { try track.trimEnd(discardNS) }
            try append(data, to: track, timing: composition, source: payload)
        }
    }

    // RFC 9559 §10.3. Only read the bounded size prefix. The virtual media
    // table then points directly to each individual compressed packet.
    private func laceRanges(_ payload: Range<Int>, mode: UInt8) throws -> [Range<Int>] {
        let count = Int(try bytes(payload.prefix(1))[0]) + 1
        let perSize = mode == 1 ? 258 : mode == 2 ? 0 : 8
        let header = try bytes(payload.prefix(min(65_536, 1 + (count - 1) * perSize)))
        guard count >= 2 else { throw unsupported }
        var cursor = 1
        var sizes = [Int]()
        sizes.reserveCapacity(count - 1)
        for index in 0..<(count - 1) {
            var size = 0
            switch mode {
            case 1: // Xiph
                while true {
                    guard cursor < header.count else { throw unsupported }
                    let n = Int(header[cursor])
                    cursor += 1
                    size += n
                    guard size <= 65_535 else { throw unsupported }
                    if n < 255 { break }
                }
            case 2: // Fixed
                guard (payload.count - 1).isMultiple(of: count) else { throw unsupported }
                size = (payload.count - 1) / count
            case 3: // EBML, unsigned first size then signed deltas
                guard cursor < header.count else { throw unsupported }
                let width = header[cursor].leadingZeroBitCount + 1
                guard width <= 8, cursor + width <= header.count else { throw unsupported }
                let bits = 7 * width
                let raw = header[cursor..<(cursor + width)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                size = Int(raw & ((1 << bits) - 1))
                if index > 0 { size += sizes[index - 1] - ((1 << (bits - 1)) - 1) }
                cursor += width
            default: throw unsupported
            }
            guard (1...65_535).contains(size) else { throw unsupported }
            sizes.append(size)
        }
        var start = payload.lowerBound + cursor
        var frames = [Range<Int>]()
        frames.reserveCapacity(count)
        for size in sizes {
            guard size < payload.upperBound - start else { throw unsupported }
            frames.append(start..<(start + size))
            start += size
        }
        guard (1...65_535).contains(payload.upperBound - start) else { throw unsupported }
        frames.append(start..<payload.upperBound)
        return frames
    }

    func append(_ data: Data, to track: Track, timing: Int, source: Range<Int>? = nil) throws {
        sampleCount += 1
        guard sampleCount <= 2_000_000 else { throw unsupported }
        if output == nil, let source {
            let offset = Self.header.count + 16 + source.lowerBound
            track.samples.append(try Sample(offset: offset, size: source.count, timing: timing))
            return
        }
        track.samples.append(try Sample(offset: position, size: data.count, timing: timing))
        if let output {
            try output.write(contentsOf: data)
        } else {
            guard text.count + data.count <= 8_388_608 else { throw unsupported }
            text.append(data)
        }
        position += data.count
    }
}

private struct Sample {
    let offset: Int
    let size: UInt32
    // Reuse the same four bytes for the video composition offset, text
    // duration or zero for fixed-step audio. No parallel array per frame.
    let timing: Int32

    init(offset: Int, size: Int, timing: Int) throws {
        guard let bytes = UInt32(exactly: size), let ticks = Int32(exactly: timing) else { throw unsupported }
        self.offset = offset
        self.size = bytes
        self.timing = ticks
    }
}

private final class Track {
    var id = 0, type = 0, width = 0, height = 0, scale = 1000, channels = 1
    var frameNS = 0, delayNS = 0, step = 0, trim = 0, textEnd = 0
    var preferred = true, lacingAllowed = true
    var codec = ""
    var extra = Data(), language = ascii("eng")
    var samples = [Sample]()
    var start = 0, duration = 0, mediaTime = 0, length = 0
    var sync = [Int]()
    var earliestOffset = 0, reordered = false
    var overlap: (mediaStart: Int, skipped: Int)?
    var lastAudioTime = -1
    var nextFrame = 0, pending: UInt64 = 0

    func configure() throws {
        switch (type, codec) {
        // HEVC is for direct system playback only. Reject before indexing any samples.
        case (1, "V_MPEGH/ISO/HEVC"): throw SystemRemux.UnsupportedTrack.hevc
        case (1, "V_VP8"): throw SystemRemux.UnsupportedTrack.vp8
        case (2, "A_DTS"): throw SystemRemux.UnsupportedTrack.audio("DTS")
        case (2, "A_TRUEHD"): throw SystemRemux.UnsupportedTrack.audio("Dolby TrueHD")
        case (2, "A_VORBIS"): throw SystemRemux.UnsupportedTrack.audio("Vorbis")
        case (2, "A_FLAC"):
            // Matroska CodecPrivate contains the FLAC signature and STREAMINFO.
            // Accept fixed-block streams only. The last frame may be shorter.
            guard extra.count >= 42, extra.starts(with: ascii("fLaC")),
                  extra[4] & 127 == 0, extra[5...7].elementsEqual([0, 0, 34]),
                  delayNS == 0, [1, 2, 6].contains(channels) else {
                throw SystemRemux.UnsupportedTrack.audio("FLAC")
            }
            if extra[4] == 0 {
                // Some muxers add a single Vorbis comment with a 5.1 layout.
                // dfLa needs only STREAMINFO. Do not lose a nonstandard mapping.
                guard extra.count >= 46, extra[42] == 132,
                      extra[43...45].reduce(0, { $0 << 8 | Int($1) }) == extra.count - 46,
                      Self.standardFLACComments(extra, channels: channels) else {
                    throw SystemRemux.UnsupportedTrack.audio("FLAC")
                }
                extra.count = 42
                extra[4] = 128
            } else if extra.count != 42 { throw SystemRemux.UnsupportedTrack.audio("FLAC") }
            let minimum = Int(extra[8]) << 8 | Int(extra[9])
            let maximum = Int(extra[10]) << 8 | Int(extra[11])
            let format = extra[18...21].reduce(0) { $0 << 8 | Int($1) }
            guard minimum == maximum, (16...16384).contains(maximum),
                  format >> 12 == scale, ((format >> 9) & 7) + 1 == channels,
                  [16, 24].contains(((format >> 4) & 31) + 1) else {
                throw SystemRemux.UnsupportedTrack.audio("FLAC")
            }
            step = maximum
        case (1, "V_MPEG4/ISO/AVC"), (1, "V_AV1"), (1, "V_VP9"):
            guard (1...8192).contains(width), (1...8192).contains(height),
                  (5_000_000...1_000_000_000).contains(frameNS), delayNS == 0 else { throw unsupported }
            switch codec {
            case "V_MPEG4/ISO/AVC":
                guard extra.count >= 11, extra[0] == 1, extra[4] & 3 == 3 else { throw unsupported }
            case "V_AV1":
                guard extra.count >= 4, extra[0] == 0x81 else { throw unsupported }
            default:
                guard extra.isEmpty else { throw unsupported }
            }
            scale = 120_000
            step = (frameNS * scale + 500_000_000) / 1_000_000_000
        case (2, "A_OPUS"):
            // Mapping family 0. Determine the constant step from the first packet.
            guard (1...2).contains(channels), scale == 48_000, extra.count == 19,
                  extra.starts(with: ascii("OpusHead") + Data([1, UInt8(channels)])),
                  extra[18] == 0 else { throw unsupported }
            let skip = Int(extra[10]) + Int(extra[11]) * 256
            guard (delayNS * scale + 500_000_000) / 1_000_000_000 == skip else { throw unsupported }
        case (2, "A_AAC"):
            // AAC-LC, 1024 samples, no explicit SBR or channel map.
            let rates = [48_000, 44_100, 32_000, 24_000, 22_050, 16_000]
            guard (1...6).contains(channels), let rate = rates.firstIndex(of: scale),
                  (2...64).contains(extra.count),
                  Int(extra[0]) << 8 | Int(extra[1]) == (2 << 11) | ((rate + 3) << 7) | (channels << 3)
            else { throw unsupported }
            step = 1024
        case (2, "A_MPEG/L3"):
            guard (1...2).contains(channels), [32_000, 44_100, 48_000].contains(scale),
                  extra.isEmpty, delayNS * scale < 1152_000_000_000 else { throw unsupported }
            step = 1152
        case (2, "A_AC3"), (2, "A_EAC3"):
            guard scale == 48000, channels == 6 || (codec == "A_AC3" && channels == 2),
                  extra.isEmpty else { throw unsupported }
            step = 1536
        case (17, "S_TEXT/UTF8"):
            guard extra.isEmpty, delayNS == 0, scale == 1000 else { throw unsupported }
        default: throw unsupported
        }
    }

    func check(_ data: Data, time: Int, key: Bool) throws -> Int {
        if samples.isEmpty { start = time }
        let ticks = (time - start) * scale
        guard ticks >= 0, trim == 0 else { throw unsupported }
        if type == 1 {
            // Validate a complete CFR presentation sequence while retaining
            // decode order. Reject gaps, duplicate PTS and deep reordering.
            let index = (ticks + step * 500) / (step * 1000)
            let delta = index - samples.count
            let slot = index - nextFrame
            guard abs(ticks - index * step * 1000) <= scale,
                  abs(delta) <= 16, (0..<32).contains(slot), pending & (1 << slot) == 0,
                  !samples.isEmpty || key else { throw unsupported }
            pending |= 1 << slot
            while pending & 1 == 1 { nextFrame += 1; pending >>= 1 }
            if codec == "V_VP9" && key {
                // VP9 profile 0, 8-bit 4:2:0 keyframe. Preserve range and
                // leave unreported primaries and transfer unspecified.
                guard data.count >= 5, data[0] & 0xFC == 0x80,
                      data[1] == 0x49, data[2] == 0x83, data[3] == 0x42,
                      data[4] >> 5 != 7 else { throw unsupported }
                let range = data[4] >> 4 & 1
                let config = Data([1, 0, 0, 0, 0, 0, 0x82 | range, 2, 2, 2, 0, 0])
                guard extra.isEmpty || extra == config else { throw unsupported }
                extra = config
            }
            earliestOffset = min(earliestOffset, delta * step)
            if delta != 0 { reordered = true }
            if key { sync.append(samples.count + 1) }
            return delta * step
        } else {
            let mediaStart = samples.count * step
            let lead = (mediaStart - (overlap?.skipped ?? 0)) * 1000 - ticks
            guard time > lastAudioTime else { throw unsupported }
            // Some resampled AAC recordings quantize both input and output
            // clocks. Allow a quarter millisecond more at the lower rates.
            let tolerance = codec == "A_AAC" && scale <= 32_000 ? scale * 5 / 4 : scale
            if abs(lead) > tolerance {
                // A recorder can splice two AAC sequences inside one packet.
                // Keep both packets, cut only the overlapping tail via elst,
                // and require the new clock to stay aligned thereafter.
                let skipped = (lead + 500) / 1000
                guard codec == "A_AAC", delayNS == 0, overlap == nil,
                      samples.count >= 2, skipped >= step / 2, skipped < step else { throw unsupported }
                overlap = (mediaStart, skipped)
            }
            lastAudioTime = time
            if codec == "A_OPUS" {
                let mode = data[0] >> 3
                // RFC 6716 §3.1, one frame per packet. Require a constant
                // duration so the generated sample table remains exact.
                let frames = mode < 12 ? [480, 960, 1920, 2880][Int(mode % 4)] :
                    mode < 16 ? [480, 960][Int(mode % 2)] : [120, 240, 480, 960][Int(mode % 4)]
                guard data[0] & 3 == 0, samples.isEmpty || step == frames else { throw unsupported }
                step = frames
            }
            if codec == "A_FLAC" {
                let frames = try flacBlockSize(data)
                guard frames > 0, frames <= step else { throw unsupported }
                // trim also prevents a later packet following a short frame.
                trim = step - frames
            } else if codec == "A_MPEG/L3" {
                // A Matroska packet must contain exactly one MPEG-1 Layer III frame.
                guard data.count > 4, data[0] == 255, data[1] & 254 == 250,
                      [44100, 48000, 32000, 0][Int(data[2] >> 2 & 3)] == scale,
                      channels == (data[3] >> 6 == 3 ? 1 : 2) else { throw unsupported }
                let rates = [0,32,40,48,56,64,80,96,112,128,160,192,224,256,320,0]
                let rate = rates[Int(data[2] >> 4)]
                guard data.count == 144000 * rate / scale + Int(data[2] >> 1 & 1) else { throw unsupported }
            } else if codec == "A_AC3" {
                // 48 kHz AC-3, 2/0 stereo without LFE or 3/2 with LFE.
                guard data.count >= 7, data.starts(with: [0x0B, 0x77]), data[4] <= 37, data[5] == 64,
                      channels == 2 ? data[6] & 0xE4 == 0x40 : data[6] & 0xE1 == 0xE1 else { throw unsupported }
                let rates = [32,40,48,56,64,80,96,112,128,160,192,224,256,320,384,448,512,576,640]
                let rateCode = data[4] >> 1
                let config = Data([0x10, (channels == 2 ? 0x08 : 0x3C) | (rateCode >> 3), rateCode << 5])
                guard data.count == 4 * rates[Int(rateCode)], extra.isEmpty || extra == config else { throw unsupported }
                extra = config
            } else if codec == "A_EAC3" {
                guard data.count == 1792, data.starts(with: [0x0B, 0x77, 3, 0x7F, 0x3F]),
                      data[5] >> 3 == 16 else { throw unsupported }
            }
            return 0
        }
    }

    private static func standardFLACComments(_ data: Data, channels: Int) -> Bool {
        var index = 46
        func number() -> Int? {
            guard index + 4 <= data.count else { return nil }
            defer { index += 4 }
            return data[index..<(index + 4)].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        guard let vendor = number() else { return false }
        index += vendor
        guard let count = number(), count <= 128 else { return false }
        let label = "WAVEFORMATEXTENSIBLE_CHANNEL_MASK="
        for _ in 0..<count {
            guard let size = number(), index + size <= data.count else { return false }
            let value = String(decoding: data[index..<(index + size)], as: UTF8.self).uppercased()
            if value.hasPrefix(label) {
                let mask = value.dropFirst(label.count)
                guard mask.hasPrefix("0X"), Int(mask.dropFirst(2), radix: 16) ==
                        (channels == 6 ? 63 : channels == 2 ? 3 : 4) else { return false }
            }
            index += size
        }
        return index == data.count
    }

    // RFC 9639 §9.1. Use the actual frame header for the final block instead
    // of rounding its Matroska timestamp to the nearest millisecond.
    private func flacBlockSize(_ data: Data) throws -> Int {
        guard data.count >= 8, data[0] == 255, data[1] == 248, data[3] & 1 == 0 else { throw unsupported }
        let assignment = Int(data[3] >> 4)
        guard assignment + 1 == channels || (channels == 2 && (8...10).contains(assignment)) else { throw unsupported }
        let code = Int(data[2] >> 4)
        switch code {
        case 1: return 192
        case 2...5: return 144 << code
        case 6, 7:
            let prefix = (~data[4]).leadingZeroBitCount
            let offset = 4 + max(1, prefix)
            guard prefix != 1, prefix <= 6, data.count >= offset + (code == 6 ? 4 : 5) else { throw unsupported }
            if code == 6 { return Int(data[offset]) + 1 }
            return (Int(data[offset]) << 8 | Int(data[offset + 1])) + 1
        case 8...15: return 1 << code
        default: throw unsupported
        }
    }

    func trimEnd(_ nanoseconds: Int) throws {
        trim = (nanoseconds * scale + 500_000_000) / 1_000_000_000
        guard (1..<step).contains(trim) else { throw unsupported }
    }

    func finish() throws {
        guard !samples.isEmpty else { throw unsupported }
        length = type == 17 ? textEnd : samples.count * step
        if pending != 0 {
            // AVC cuts can end P(+2), B(-1) without the final B picture.
            // Hold the final decoded B for one extra interval. This keeps
            // the already decoded P at its original presentation time.
            guard codec == "V_MPEG4/ISO/AVC", pending == 2, samples.count >= 3,
                  nextFrame == samples.count - 1, samples[samples.count - 2].timing == 2 * step,
                  samples[samples.count - 1].timing == -step else { throw unsupported }
            length += step
        }
        let delay = (delayNS * scale + 500_000_000) / 1_000_000_000
        guard length > delay + trim else { throw unsupported }
        // A nonnegative ctts plus a matching edit handles AVC B frames.
        mediaTime = type == 1 ? -earliestOffset : delay
        let played = length - delay - trim - (overlap?.skipped ?? 0)
        // A short FLAC packet actually contains fewer decoded samples.
        // Other codecs use trim as an edit over a full-sized final packet.
        if codec == "A_FLAC" { length -= trim }
        duration = start + (played * 1000 + scale / 2) / scale
    }

    func descriptionAtom() throws -> Data {
        let common = words(0, 1)
        if type == 1 {
            var fields = common + Data(count: 16) + u16(width) + u16(height)
            fields += words(72 << 16, 72 << 16, 0) + u16(1) + Data(count: 32)
            fields += u16(24) + u16(65535)
            switch codec {
            case "V_AV1": return box("av01", fields + box("av1C", extra))
            case "V_VP9": return box("vp09", fields + box("vpcC", extra))
            case "V_MPEG4/ISO/AVC": return box("avc1", fields + box("avcC", extra))
            default: throw unsupported
            }
        }
        if type == 17 {
            let style = words(0) + Data([1, 255]) + Data(count: 16) + u16(1) + Data([0, 18]) + u32(0xFFFFFFFF)
            let font = box("ftab", u16(1) + u16(1) + Data([5]) + ascii("Arial"))
            return box("tx3g", common + style + font)
        }
        let fields = common + words(0, 0, channels << 16 | 16, 0, scale << 16)
        switch codec {
        case "A_FLAC":
            return box("fLaC", fields + box("dfLa", u32(0) + extra.dropFirst(4)))
        case "A_OPUS":
            let config = Data([0, extra[9], extra[11], extra[10], extra[15], extra[14], extra[13],
                               extra[12], extra[17], extra[16], 0])
            return box("Opus", fields + box("dOps", config))
        case "A_MPEG/L3":
            return box(".mp3", words(0, 1, 1 << 16, 0, channels << 16 | 16, 0xFFFE0000,
                                     scale << 16, step, 0, 0, 2))
        case "A_AC3": return box("ac-3", fields + box("dac3", extra))
        case "A_EAC3": return box("ec-3", fields + box("dec3", Data([0x0E, 0, 0x20, 0x0F, 0])))
        default:
            func descriptor(_ tag: UInt8, _ body: Data) -> Data { Data([tag, UInt8(body.count)]) + body }
            let decoder = Data([0x40, 0x15]) + Data(count: 11) + descriptor(5, extra)
            let stream = u16(id) + Data([0]) + descriptor(4, decoder) + descriptor(6, Data([2]))
            return box("mp4a", fields + box("esds", u32(0) + descriptor(3, stream)))
        }
    }

    func atom(enabled: Bool, video: Track) throws -> Data {
        let group = type == 1 ? 0 : type == 2 ? 1 : 2
        let volume = type == 2 ? 1 << 24 : 0
        let dimensions = type == 2 ? words(0, 0) : words(video.width << 16, video.height << 16)
        var track = box("tkhd", words(enabled ? 3 : 2, 0, 0, id, 0, duration, 0, 0, group, volume) + matrix + dimensions)
        var edits = words(0, (start == 0 ? 1 : 2) + (overlap == nil ? 0 : 1))
        if start > 0 { edits += words(start, 0xFFFFFFFF, 65536) }
        if let overlap {
            let cut = ((overlap.mediaStart - overlap.skipped) * 1000 + scale / 2) / scale
            guard cut > 0, cut < duration - start else { throw unsupported }
            edits += words(cut, 0, 65536, duration - start - cut, overlap.mediaStart, 65536)
        } else {
            edits += words(duration - start, mediaTime, 65536)
        }
        track += box("edts", box("elst", edits))
        let lang = language.reduce(0) { ($0 << 5) | Int($1 - 96) }
        var media = box("mdhd", words(0, 0, 0, scale, length, lang << 16))
        let handler = type == 1 ? "vide" : type == 2 ? "soun" : "sbtl"
        media += box("hdlr", words(0, 0) + ascii(handler) + Data(count: 13))
        var info = type == 1 ? box("vmhd", words(1, 0, 0)) :
            type == 2 ? box("smhd", words(0, 0)) : box("nmhd", u32(0))
        info += box("dinf", box("dref", words(0, 1) + box("url ", u32(1))))
        // One sample per chunk keeps interleaving and file offsets explicit.
        let count = samples.count
        let wide = (samples.last?.offset ?? 0) > Int(UInt32.max)
        var table = try box("stsd", words(0, 1) + descriptionAtom())
        var times = type == 17 ? words(0, count) : words(0, 1, count, step)
        if codec == "A_FLAC", trim > 0 {
            times = count == 1 ? words(0, 1, 1, step - trim) : words(0, 2, count - 1, step, 1, step - trim)
        }
        if pending != 0 { times = words(0, 2, count - 1, step, 1, 2 * step) }
        var sizes = words(0, 0, count), positions = words(0, count)
        sizes.reserveCapacity(12 + 4 * count)
        positions.reserveCapacity(8 + (wide ? 8 : 4) * count)
        // One run covers the full video when decode order matches presentation.
        let ordered = type == 1 && !reordered
        var composition = ordered ? words(0, 1, count, mediaTime) : words(0, count)
        var keys = words(0, sync.count)
        for (i, sample) in samples.enumerated() {
            if i % 1024 == 0 { try Task.checkCancellation() }
            sizes.put(Int(sample.size))
            if wide { positions.append(u64(sample.offset)) }
            else { positions.put(sample.offset) }
            if type == 17 { times.put(1); times.put(Int(sample.timing)) }
            if type == 1 && !ordered { composition.put(1); composition.put(Int(sample.timing) + mediaTime) }
        }
        table += box("stts", times)
        if codec == "A_AAC" {
            // AAC-LC needs one packet of preroll. Declare it explicitly so
            // AVFoundation uses the Matroska timing rather than trimming an
            // inferred 2112 samples and leaving a gap at the next edit.
            table += box("sgpd", words(0x01000000) + ascii("roll") + words(2, 1) + u16(65535))
            table += box("sbgp", words(0) + ascii("roll") + words(1, count, 1))
        }
        if type == 1 {
            for index in sync { keys.put(index) }
            table += box("stss", keys) + box("ctts", composition)
        }
        table += box("stsc", words(0, 1, 1, 1, 1)) + box("stsz", sizes) + box(wide ? "co64" : "stco", positions)
        media += box("minf", info + box("stbl", table))
        return box("trak", track + box("mdia", media))
    }
}

private let matrix = words(65536, 0, 0, 0, 65536, 0, 0, 0, 1 << 30)
private func ascii(_ text: String) -> Data { Data(text.utf8) }
private func u16(_ n: Int) -> Data { withUnsafeBytes(of: UInt16(n).bigEndian) { Data($0) } }
private func u64(_ n: Int) -> Data { withUnsafeBytes(of: UInt64(n).bigEndian) { Data($0) } }
private func u32(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
private func words(_ values: Int...) -> Data { values.reduce(into: Data()) { $0.put($1) } }
private func box(_ type: String, _ body: Data) -> Data { u32(body.count + 8) + ascii(type) + body }
private extension Data {
    mutating func put(_ n: Int) {
        Swift.withUnsafeBytes(of: UInt32(n).bigEndian) { append(contentsOf: $0) }
    }
}
/// Byte ranges into the original file, never an intermediate movie. Times are
/// nanoseconds on one timeline, including any offset between sound and picture.
struct HEVCIndex: Sendable {
    struct Packet: Sendable {
        let offset: Int
        let size: Int
        fileprivate(set) var pts: Int64
        let key: Bool
    }

    let video: [Packet]           // decode order
    let presentationOrder: [Int]  // indices into video, ordered by PTS
    let audio: [Packet]
    let configuration: Data
    let audioConfig: Data
    let sampleRate: Int
    let channels: Int
    let width: Int
    let height: Int
    let duration: Int64

    static func read(_ url: URL, videoOnly: Bool) throws -> Self {
        guard url.isFileURL, !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw unsupported }
        let input = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw unsupported }
        defer { close(input) }
        return try read(input: input, videoOnly: videoOnly)
    }

    static func read(input: Int32, videoOnly: Bool) throws -> Self {
        try Task.checkCancellation()
        var initial = stat(), final = stat()
        guard fstat(input, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG,
              (1...68_719_476_736).contains(initial.st_size) else { throw unsupported }
        let reader = Matroska(input: input, output: nil, videoOnly: videoOnly)
        do {
            let index = try reader.hevcIndex(size: Int(initial.st_size))
            try Task.checkCancellation()
            guard fstat(input, &final) == 0, initial.st_size == final.st_size,
                  initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec,
                  initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec else { throw unsupported }
            return index
        } catch is UnsupportedContainer {
            // Called only after the normal Matroska route identified HEVC.
            throw SystemRemux.UnsupportedTrack.hevc
        }
    }
}

private extension Matroska {
    // Reuse the bounded EBML, track and lacing readers but bypass all MP4
    // configuration, composition offsets and output code.
    func hevcIndex(size: Int) throws -> HEVCIndex {
        var offset = 0, header = false, info = false
        var segment: Range<Int>?
        while offset < size {
            let (id, body) = try nextChild(&offset, end: size, root: true)
            switch id {
            case 0x1A45DFA3 where !header:
                try children(body) { id, value in
                    if id == 0x4282 { header = try bytes(value) == ascii("matroska") }
                }
            case 0x18538067 where header && segment == nil: segment = body
            case 0xEC: break
            default: throw unsupported
            }
        }
        guard let segment else { throw unsupported }

        var picture: Track?, sound: Track?
        var video = [HEVCIndex.Packet](), audio = [HEVCIndex.Packet]()
        var lastKey: Int64 = -1
        try children(segment) { id, field in
            switch id {
            case 0x1549A966 where !info && packets == 0:
                info = true
                try children(field) { id, value in
                    if id == 0x2AD7B1, try integer(value) != 1_000_000 { throw unsupported }
                }
            case 0x1654AE6B where picture == nil:
                try children(field) { id, entry in
                    if id == 0xAE { try track(entry) }
                }
                guard let track = tracks.first(where: { $0.type == 1 }),
                      track.codec == "V_MPEGH/ISO/HEVC", track.delayNS == 0,
                      (1...8192).contains(track.width), (1...8192).contains(track.height),
                      track.width * track.height <= 8192 * 4320,
                      track.frameNS == 0 || (1_000_000...1_000_000_000).contains(track.frameNS)
                else { throw unsupported }
                // Validate the fixed fields here. The decoder inspects every
                // parameter set and NAL length before submitting compressed data.
                let config = track.extra
                guard config.count >= 23, config[0] == 1, [1, 2].contains(config[1] & 31),
                      config[16] & 3 == 1, [0, 2].contains(config[17] & 7),
                      config[17] & 7 == config[18] & 7,
                      config[21] & 3 == 3, config[22] >= 3 else { throw unsupported }
                picture = track
                sound = try hevcAudio()
            case 0x1F43B675 where info && picture != nil:
                var base: Int?
                try children(field) { id, element in
                    switch id {
                    case 0xE7 where base == nil: base = try integer(element)
                    case 0xA3: try record(element, base: base, groupKey: nil)
                    case 0xA0:
                        var block: Range<Int>?, reference = false
                        try children(element) { id, value in
                            switch id {
                            case 0xA1 where block == nil: block = value
                            case 0xFB: reference = true
                            case 0x9B, 0xBF, 0xEC: break
                            default: throw unsupported // includes CodecState and BlockAdditions
                            }
                        }
                        guard let block else { throw unsupported }
                        try record(block, base: base, groupKey: !reference)
                    case 0xBF, 0xEC, 0xA7, 0xAB: break
                    default: throw unsupported
                    }
                }
            case 0x114D9B74, 0x1C53BB6B, 0x1254C367, 0xEC, 0xBF, 0x1941A469, 0x1043A770: break
            default: throw unsupported
            }
        }

        func record(_ body: Range<Int>, base: Int?, groupKey: Bool?) throws {
            packets += 1
            guard packets <= 1_500_000, let base, base <= 21_600_000, body.count > 4 else { throw unsupported }
            let h = try bytes(body.prefix(4))
            guard h[0] > 128 else { throw unsupported }
            let id = Int(h[0]) - 128
            guard id == picture?.id || id == sound?.id else {
                guard omittedAudio.contains(id) || tracks.contains(where: { $0.id == id }) else { throw unsupported }
                return
            }
            let time = base + Int(Int8(bitPattern: h[1])) * 256 + Int(h[2])
            guard (0...21_600_000).contains(time), h[3] & 0x78 == 0 else { throw unsupported }
            let pts = Int64(time) * 1_000_000
            let payload = body.dropFirst(4)
            let lace = (h[3] >> 1) & 3
            if id == picture?.id {
                guard lace == 0, (7...16_777_216).contains(payload.count), video.count < 1_000_000 else { throw unsupported }
                let key = groupKey ?? (h[3] & 128 != 0)
                guard key || !video.isEmpty else { throw unsupported }
                if key {
                    guard pts > lastKey else { throw unsupported }
                    try checkHEVCKey(payload)
                    lastKey = pts
                }
                video.append(.init(offset: payload.lowerBound, size: payload.count, pts: pts, key: key))
            } else if let sound {
                guard payload.count <= 8_388_608, lace == 0 || sound.lacingAllowed else { throw unsupported }
                let frames = lace == 0 ? [payload] : try laceRanges(payload, mode: lace)
                for (i, frame) in frames.enumerated() {
                    let time = pts + Int64(i) * 1_024_000_000_000 / Int64(sound.scale)
                    guard (1...65_535).contains(frame.count), (audio.count < 1_000_000),
                          time > (audio.last?.pts ?? -1) else { throw SystemRemux.UnsupportedTrack.audio("AAC") }
                    audio.append(.init(offset: frame.lowerBound, size: frame.count, pts: time, key: true))
                }
            }
        }

        guard let picture, let first = video.first else { throw unsupported }
        if sound != nil && audio.isEmpty { throw SystemRemux.UnsupportedTrack.audio("AAC") }
        // MKV adds CodecDelay to the encoded timestamps. Subtract it before
        // choosing a common origin so AAC priming never shifts picture against sound.
        let delay = Int64(sound?.delayNS ?? 0)
        let start = min(first.pts, (audio.first?.pts ?? first.pts) - delay)
        var comparisons = 0
        let order = try video.indices.sorted {
            comparisons += 1
            if comparisons.isMultiple(of: 16_384) { try Task.checkCancellation() }
            return video[$0].pts < video[$1].pts
        }
        guard order.first == 0, let last = order.last else { throw unsupported }
        var previous: Int64 = -1
        for i in order {
            try Task.checkCancellation()
            video[i].pts -= start
            guard video[i].pts > previous else { throw unsupported }
            previous = video[i].pts
        }
        // A 1024-sample AAC packet at 48 kHz is 21⅓ ms. Restore the sample
        // clock inside Matroska's 1 ms timestamp precision, retaining actual gaps.
        var audioEnd: Int64 = 0
        if let sound {
            var anchor = 0
            for i in audio.indices {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                audio[i].pts -= start + delay
                let expected = audio[anchor].pts + Int64(i - anchor) * 1_024_000_000_000 / Int64(sound.scale)
                if abs(audio[i].pts - expected) < 1_000_000 {
                    audio[i].pts = expected
                } else {
                    guard audio[i].pts >= expected else { throw SystemRemux.UnsupportedTrack.audio("AAC") }
                    anchor = i
                }
            }
            audioEnd = audio[anchor].pts + Int64(audio.count - anchor) * 1_024_000_000_000 / Int64(sound.scale)
        }
        let fallback = order.count > 1 ? video[last].pts - video[order[order.count - 2]].pts : 40_000_000
        let step = picture.frameNS > 0 ? Int64(picture.frameNS) : fallback
        let videoEnd = video[last].pts + step
        return HEVCIndex(video: video, presentationOrder: order, audio: audio, configuration: picture.extra,
                         audioConfig: sound?.extra ?? Data(), sampleRate: sound?.scale ?? 0,
                         channels: sound?.channels ?? 0, width: picture.width, height: picture.height,
                         duration: max(videoEnd, audioEnd))
    }

    func hevcAudio() throws -> Track? {
        let candidates = tracks.filter { $0.type == 2 }
        guard let first = candidates.first else { return nil }
        var fallback: Track?
        for t in candidates where t.codec == "A_AAC" && t.channels <= 2 {
            guard (try? t.configure()) != nil else { continue }
            if t.preferred { return t }
            if fallback == nil { fallback = t }
        }
        if let fallback { return fallback }
        let names = ["A_AAC": "AAC", "A_TRUEHD": "Dolby TrueHD", "A_DTS": "DTS", "A_AC3": "AC-3",
                     "A_EAC3": "E-AC-3", "A_FLAC": "FLAC", "A_OPUS": "Opus", "A_VORBIS": "Vorbis",
                     "A_MPEG/L3": "MP3"]
        throw SystemRemux.UnsupportedTrack.audio(names[first.codec] ?? "embedded")
    }

    // Do not trust a container flag alone when starting a new decode session.
    func checkHEVCKey(_ payload: Range<Int>) throws {
        var cursor = payload.lowerBound
        for _ in 0..<128 {
            guard payload.upperBound - cursor >= 6 else { throw unsupported }
            let h = try bytes(cursor..<(cursor + 6))
            let size = h.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard size >= 3, size <= payload.upperBound - cursor - 4 else { throw unsupported }
            let type = (h[4] >> 1) & 63
            if type < 32 {
                guard (19...21).contains(type) else { throw unsupported } // IDR or CRA
                return
            }
            cursor += 4 + size
        }
        throw unsupported
    }
}
