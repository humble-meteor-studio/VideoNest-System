// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Local, fixed-packet ASF. Container support is separate from Windows Media decoding.
enum ASFContainer {
    enum Failure: LocalizedError {
        case unsupportedVideo(String), unsupportedAudio, unsupportedLayout, invalid
        var errorDescription: String? {
            switch self {
            case .unsupportedVideo(let name): return "This Windows Media file uses unsupported \(name) video. Try an MP4 copy with H.264 video and AAC audio."
            case .unsupportedAudio: return "This Windows Media audio track cannot play. Try reviewing without sound, or use a copy with AAC audio in MP4."
            case .unsupportedLayout: return "This Windows Media file uses an unsupported layout. Try an MP4 copy with H.264 video and AAC audio."
            case .invalid: return "This Windows Media file may be incomplete. Check the original or try another copy."
            }
        }
    }

    static func matches(_ prefix: Data) -> Bool {
        prefix.starts(with: [0x30,0x26,0xb2,0x75,0x8e,0x66,0xcf,0x11,0xa6,0xd9,0,0xaa,0,0x62,0xce,0x6c])
    }

    @concurrent static func copy(_ source: URL, to output: URL, videoOnly: Bool = false, previewURL: URL? = nil,
                                 firstPictureOnly: Bool = false, onPreview: (@Sendable () async -> Void)? = nil) async throws {
        try Task.checkCancellation()
        for url in [source, output, previewURL].compactMap({ $0 }) {
            guard url.isFileURL, !url.path.utf8.contains(0),
                  url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw Failure.invalid }
        }
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalid }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var file = stat()
        guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              (80...68_719_476_736).contains(file.st_size) else { throw Failure.invalid }
        let reader = Reader()
        try reader.header(input, size: Int(file.st_size), videoOnly: videoOnly)
        let out = open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw Failure.invalid }
        let destination = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        do {
            try await reader.write(input, to: destination, previewURL: previewURL,
                                   firstPictureOnly: firstPictureOnly, onPreview: onPreview)
            try destination.close()
            try Task.checkCancellation()
        } catch {
            try? destination.close()
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// One media sample can span several ASF packets. Preserve the byte
    /// ranges in completed sample order, skipping packet headers and padding.
    struct Indexed: Sendable {
        struct Span: Sendable {
            let at: Int, source: Int, count: Int
        }
        let file: FileHandle
        let header: Data, trailer: Data
        let spans: [Span]
        let mediaEnd: Int
        var length: Int64 { Int64(mediaEnd + trailer.count) }

        func read(offset: Int64, count: Int) throws -> Data {
            guard (0...16_777_216).contains(count), offset >= 0,
                  offset <= length - Int64(count) else { throw Failure.invalid }
            var at = Int(offset)
            let end = at + count
            var result = Data(capacity: count)
            if at < header.count {
                result.append(header[at..<min(header.count,end)])
                at += result.count
            }
            var low = 0, high = spans.count
            while low < high {
                let mid = (low + high) / 2
                if spans[mid].at + spans[mid].count <= at { low = mid + 1 }
                else { high = mid }
            }
            while at < min(end, mediaEnd) {
                guard low < spans.count else { throw Failure.invalid }
                let span = spans[low]
                let delta = at - span.at
                let n = min(end-at, span.count-delta)
                guard delta >= 0, n > 0 else { throw Failure.invalid }
                let start = result.count
                result.count += n
                let got = result.withUnsafeMutableBytes {
                    pread(file.fileDescriptor, $0.baseAddress! + start, n, off_t(span.source + delta))
                }
                guard got == n else { throw Failure.invalid }
                at += n
                low += 1
            }
            if at < end { result.append(trailer[(at-mediaEnd)..<(end-mediaEnd)]) }
            return result
        }
    }

    @concurrent static func index(_ source: URL, videoOnly: Bool = false) async throws -> Indexed {
        try Task.checkCancellation()
        guard source.isFileURL, !source.path.utf8.contains(0),
              source.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw Failure.invalid }
        let fd = open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (80...68_719_476_736).contains(info.st_size) else { throw Failure.invalid }
        let reader = Reader()
        try reader.header(file, size: Int(info.st_size), videoOnly: videoOnly)
        // Annex B requires rewriting NAL lengths. Retain the copy path.
        guard reader.video?.avc == false else { throw Failure.unsupportedLayout }
        let prefix = atom("ftyp", Data("qt  ".utf8) + words(0) + Data("qt  ".utf8))
        reader.bytesWritten = prefix.count + 16
        let base = Int(try file.offset())
        let size = reader.packetSize
        var packet = Data(count: size)
        for i in 0..<reader.packetCount {
            try Task.checkCancellation()
            let pos = base + i * size
            guard packet.withUnsafeMutableBytes({ pread(fd, $0.baseAddress!, size, off_t(pos)) }) == size
            else { throw Failure.invalid }
            try reader.packet(packet, to: nil, at: pos)
        }
        let size64 = UInt64(reader.bytesWritten - prefix.count).bigEndian
        let header = prefix + words(1) + Data("mdat".utf8) + withUnsafeBytes(of: size64) { Data($0) }
        let trailer = try reader.metadata(end: reader.duration, partial: false)
        return Indexed(file: file, header: header, trailer: trailer, spans: reader.spans, mediaEnd: reader.bytesWritten)
    }

    private struct Cursor {
        var data: Data
        var i = 0
        var remaining: Int { data.count - i }
        mutating func take(_ n: Int) throws -> Data {
            guard n >= 0, n <= remaining else { throw Failure.invalid }
            defer { i += n }
            return data.subdata(in: i..<(i+n))
        }
        mutating func number(_ width: Int) throws -> Int {
            guard width <= remaining else { throw Failure.invalid }
            var value: UInt64 = 0
            for shift in 0..<width {
                value |= UInt64(data[i]) << (8 * shift)
                i += 1
            }
            guard let result = Int(exactly: value) else { throw Failure.invalid }
            return result
        }
        mutating func field(_ type: Int) throws -> Int { try number([0,1,2,4][type & 3]) }
    }

    private final class Reader {
        var packetSize = 0, packetCount = 0, duration = 0, preroll = 0
        var video: Stream?
        var audio: Stream?
        var bytesWritten = 0
        var fragments = 0
        var spans = [Indexed.Span]()

        private var omittedAudioID: Int?

        func header(_ input: FileHandle, size: Int, videoOnly: Bool) throws {
            var unsupportedAudio = false
            var start = Cursor(data: try input.read(upToCount: 30) ?? Data(), i: 16)
            guard matches(start.data) else { throw Failure.invalid }
            let length = try start.number(8)
            let count = try start.number(4)
            guard (30...1_048_576).contains(length), (1...256).contains(count),
                  try start.number(2) == 0x0201 else { throw Failure.invalid }
            var objects = Cursor(data: try input.read(upToCount: length - 30) ?? Data())
            guard objects.data.count == length - 30 else { throw Failure.invalid }
            for _ in 0..<count {
                let guid = try objects.take(16)
                let objectSize = try objects.number(8)
                var body = Cursor(data: try objects.take(objectSize - 24))
                if guid == Data([0xa1,0xdc,0xab,0x8c,0x47,0xa9,0xcf,0x11,0x8e,0xe4,0,0xc0,0x0c,0x20,0x53,0x65]) {
                    body.i = 16
                    guard packetSize == 0, try body.number(8) == size else { throw Failure.invalid }
                    body.i = 32
                    packetCount = try body.number(8)
                    let playTime = try body.number(8) / 10_000
                    body.i = 56
                    preroll = try body.number(8)
                    duration = playTime - preroll
                    let flags = try body.number(4)
                    packetSize = try body.number(4)
                    guard flags & 1 == 0, (1...21_600_000).contains(duration), preroll <= 60_000,
                          (1...22_000_000).contains(packetCount), (64...65_536).contains(packetSize),
                          try body.number(4) == packetSize else { throw Failure.invalid }
                } else if guid == Data([0x91,7,0xdc,0xb7,0xb7,0xa9,0xcf,0x11,0x8e,0xe6,0,0xc0,0x0c,0x20,0x53,0x65]) {
                    let kind = try body.take(16)
                    body.i = 32
                    guard try body.number(8) == 0 else { throw Failure.invalid }
                    let dataSize = try body.number(4)
                    let correction = try body.number(4)
                    let id = try body.number(2)
                    body.i = 54
                    guard (1...127).contains(id), id != video?.id, id != audio?.id, id != omittedAudioID,
                          body.remaining == dataSize + correction else { throw Failure.invalid }
                    var format = Cursor(data: try body.take(dataSize))
                    let stream = Stream(id: id)
                    if kind == Data([0xc0,0xef,0x19,0xbc,0x4d,0x5b,0xcf,0x11,0xa8,0xfd,0,0x80,0x5f,0x5c,0x44,0x2b]) {
                        guard video == nil else { throw Failure.invalid }
                        try stream.parseVideo(&format)
                        video = stream
                    } else if kind == Data([0x40,0x9e,0x69,0xf8,0x4d,0x5b,0xcf,0x11,0xa8,0xfd,0,0x80,0x5f,0x5c,0x44,0x2b]) {
                        guard audio == nil, omittedAudioID == nil, dataSize >= 16 else { throw Failure.invalid }
                        if videoOnly {
                            omittedAudioID = id
                        } else {
                            do {
                                try stream.parseAudio(&format)
                                audio = stream
                            } catch Failure.unsupportedAudio {
                                // Check the video codec before suggesting a silent retry.
                                unsupportedAudio = true
                                omittedAudioID = id
                            }
                        }
                    } else { throw Failure.invalid }
                }
            }
            var data = Cursor(data: try input.read(upToCount: 50) ?? Data())
            let bytes = 50 + packetSize * packetCount
            guard objects.remaining == 0, data.remaining == 50, video != nil, packetSize > 0,
                  bytes <= size - length, try data.take(16) == Data([0x36,0x26,0xb2,0x75,0x8e,0x66,0xcf,0x11,0xa6,0xd9,0,0xaa,0,0x62,0xce,0x6c]),
                  try data.number(8) == bytes else { throw Failure.invalid }
            data.i = 40
            guard try data.number(8) == packetCount else { throw Failure.invalid }
            if unsupportedAudio { throw Failure.unsupportedAudio }
        }

        func packet(_ packet: Data, to out: FileHandle?, at packetStart: Int = 0) throws {
            var cursor = Cursor(data: packet)
            guard packet.count == packetSize, try cursor.number(3) == 0x82 else { throw Failure.invalid }
            let flags = try cursor.number(1)
            guard flags & 0x80 == 0, try cursor.number(1) == 0x5D else { throw Failure.invalid }
            let size = try cursor.field(flags >> 5)
            _ = try cursor.field(flags >> 1)
            let padding = try cursor.field(flags >> 3)
            cursor.i += 6
            let multi = flags & 1 == 1
            let info = multi ? try cursor.number(1) : 1
            let count = info & 63
            guard count > 0, size == 0 || size == packetSize else { throw Failure.invalid }
            for _ in 0..<count {
                fragments += 1
                guard fragments <= 24_000_000 else { throw Failure.invalid }
                let index = try cursor.number(1)
                let stream = index & 127 == video?.id ? video : audio
                let sequence = try cursor.number(1)
                let offset = try cursor.number(4)
                guard try cursor.number(1) == 8 else { throw Failure.invalid }
                let length = try cursor.number(4)
                let stamp = try cursor.number(4) - preroll
                let payload = multi ? try cursor.field(info >> 6) : cursor.remaining - padding
                guard (1...8_388_608).contains(length), stamp >= 0, stamp < duration, payload > 0,
                      payload <= cursor.remaining, offset + payload <= length else { throw Failure.invalid }
                if index & 127 == omittedAudioID {
                    cursor.i += payload
                    continue
                }
                guard let stream, stream.id == index & 127, offset == stream.pending else { throw Failure.invalid }
                if offset == 0 {
                    stream.time = stamp
                    stream.number = sequence
                    stream.expected = length
                    stream.sync = index >= 128
                }
                guard stream.time == stamp, stream.number == sequence, stream.expected == length else { throw Failure.invalid }
                if out == nil {
                    guard fragments <= 2_000_000 else { throw Failure.unsupportedLayout }
                    stream.parts.append((packetStart + cursor.i, payload))
                }
                // Index PCM and compressed video by span. Only a copy or MPEG audio
                // validation needs payload bytes in memory at this point.
                if out != nil || stream.mpegAudio != nil {
                    stream.buffer.append(try cursor.take(payload))
                } else {
                    cursor.i += payload
                }
                stream.pending += payload
                if stream.pending == length {
                    if out == nil {
                        var at = bytesWritten
                        for (source,count) in stream.parts {
                            spans.append(.init(at: at, source: source, count: count))
                            at += count
                        }
                        stream.parts.removeAll(keepingCapacity: true)
                    }
                    try stream.emit(to: out, position: &bytesWritten)
                }
            }
            guard cursor.remaining == padding else { throw Failure.invalid }
        }
        func write(_ input: FileHandle, to output: FileHandle, previewURL: URL?,
                   firstPictureOnly: Bool, onPreview: (@Sendable () async -> Void)?) async throws {
            guard let video else { throw Failure.invalid }
            let prefix = atom("ftyp", Data("qt  ".utf8) + words(0) + Data("qt  ".utf8))
            try output.write(contentsOf: prefix + words(1) + Data("mdat".utf8) + words(0,0))
            bytesWritten = prefix.count + 16
            var published = false
            for i in 0..<packetCount {
                try Task.checkCancellation()
                if firstPictureOnly && (i + 1) * packetSize > 8 * 1024 * 1024 { throw Failure.unsupportedLayout }
                // Bound Foundation's temporary packet storage even on long, uninterrupted reads.
                try autoreleasepool {
                    try packet(input.read(upToCount: packetSize) ?? Data(), to: output)
                }
                if firstPictureOnly, let last = video.chunks.last?.time {
                    try finish(output, headerSize: prefix.count, end: min(last + 100, duration), partial: true)
                    return
                }
                if !published, let url = previewURL, let onPreview, video.chunks.count > 1,
                   let last = video.chunks.last?.time, last >= 12_000,
                   last < duration - 1000, audio.map({ $0.frames >= 12 * $0.rate }) ?? true {
                    published = true
                    // Exclude incomplete frame buffers and close the last emitted picture
                    // at the estimated next presentation timestamp in this snapshot only.
                    let interval = last - video.chunks[video.chunks.count - 2].time
                    if try publish(url, output: output, headerSize: prefix.count, end: min(last + interval,duration)) {
                        try Task.checkCancellation()
                        await onPreview()
                    }
                }
            }
            try finish(output, headerSize: prefix.count, end: duration, partial: false)
        }

        private func publish(_ url: URL, output: FileHandle, headerSize: Int, end: Int) throws -> Bool {
            guard fclonefileat(output.fileDescriptor, AT_FDCWD, url.path, 0) == 0 else { return false }
            do {
                let snapshot = try FileHandle(forWritingTo: url)
                defer { try? snapshot.close() }
                try snapshot.seek(toOffset: UInt64(bytesWritten))
                try finish(snapshot, headerSize: headerSize, end: end, partial: true)
                return true
            } catch {
                try? FileManager.default.removeItem(at: url)
                try Task.checkCancellation()
                return false
            }
        }

        func metadata(end: Int, partial: Bool) throws -> Data {
            guard let video else { throw Failure.invalid }
            let audioDuration = audio.map { ($0.frames * 1000 + $0.rate / 2) / $0.rate } ?? 0
            var movie = atom("mvhd", words(0,0,0,1000,max(end,audioDuration),65536,1 << 24,0,0) + matrix + Data(count: 24) + words(3))
            movie += try video.track(duration: end, partial: partial)
            if let audio { movie += try audio.track(duration: end, partial: partial) }
            return atom("moov", movie)
        }

        private func finish(_ output: FileHandle, headerSize: Int, end: Int, partial: Bool) throws {
            try output.write(contentsOf: metadata(end: end, partial: partial))
            try output.seek(toOffset: UInt64(headerSize + 8))
            try output.write(contentsOf: withUnsafeBytes(of: UInt64(bytesWritten - headerSize).bigEndian) { Data($0) })
        }
    }

    private final class Stream {
        let id: Int
        init(id: Int) { self.id = id }
        var width = 0, height = 0, rate = 1000, stride = 0
        var buffer = Data(), description = Data()
        var pending = 0
        var parts = [(Int,Int)]()
        var number = 0, time = 0, expected = 0
        var sync = false, avc = false, channels = 0
        private var avcParameters = [Data]()
        private(set) var mpegAudio: MPEG1AVI.Layer?
        var chunks = [(pos: Int, size: Int, time: Int)]()
        var keys = [Int]()
        var frames = 0

        func parseAudio(_ c: inout Cursor) throws {
            var code = try c.number(2)
            channels = try c.number(2)
            rate = try c.number(4)
            let bytes = try c.number(4)
            stride = try c.number(2)
            guard (1...2).contains(channels) else { throw Failure.unsupportedAudio }
            if code == 80 || code == 85, [32_000, 44_100, 48_000].contains(rate) {
                let layer: MPEG1AVI.Layer = code == 80 ? .mp2 : .mp3
                mpegAudio = layer
                stride = 0 // Validate each MPEG frame independently of WAVE block alignment.
                description = atom(layer.rawValue, words(0, 1, 1 << 16, 0, channels << 16 | 16,
                                                0xFFFE0000, rate << 16, 1152, 0, 0, 2))
                return
            }
            let bits = try c.number(2)
            if code == 0xFFFE {
                // WAVEFORMATEXTENSIBLE PCM only, with matching valid bits
                // and either the standard channel assignment or no mask.
                let pcm = Data([1,0,0,0,0,0,16,0,128,0,0,170,0,56,155,113])
                guard try c.number(2) == 22, try c.number(2) == bits,
                      [0, channels == 1 ? 4 : 3].contains(try c.number(4)),
                      try c.take(16) == pcm else { throw Failure.unsupportedAudio }
                code = 1
            }
            let codec: String
            switch (code, bits) {
            case (1, 24): codec = "in24"
            case (1, 16): codec = "sowt"
            case (1, 8): codec = "raw "
            case (6, 8): codec = "alaw"
            case (7, 8): codec = "ulaw"
            default: throw Failure.unsupportedAudio
            }
            guard (8000...48000).contains(rate), stride == bits / 8 * channels,
                  bytes == rate * stride else { throw Failure.unsupportedAudio }
            if codec == "in24" {
                // QuickTime's version 1 entry keeps the legacy 16-bit field.
                // Packet sizes and the endian extension describe packed S24LE.
                let format = atom("frma", Data(codec.utf8)) + atom("enda", short(1)) + words(8,0)
                let entry = words(0,1,1 << 16,0,channels << 16 | 16,0,rate << 16,1,3,stride,2)
                description = atom(codec, entry + atom("wave", format))
            } else {
                description = atom(codec, words(0,1,0,0,channels << 16 | bits,0,rate << 16))
            }
        }

        func parseVideo(_ c: inout Cursor) throws {
            width = try c.number(4)
            height = try c.number(4)
            c.i = 9
            let length = try c.number(2)
            guard (1...8192).contains(width), (1...8192).contains(height), length == c.remaining,
                  (40...8192).contains(length), try c.number(4) == length,
                  try c.number(4) == width, try c.number(4) == height else { throw Failure.invalid }
            c.i = 27
            let code = String(decoding: try c.take(4), as: UTF8.self)
            c.i = 51
            let extra = try c.take(c.remaining)
            var visual = words(0,1,0,0,0,0,width << 16 | height,72 << 16,72 << 16,0)
            visual += short(1) + Data(count: 32) + words(0x0018FFFF)
            switch code {
            case "MJPG": description = atom("jpeg", visual)
            case "H264":
                let sets = try Self.units(extra)
                // These MOV tables have presentation timestamps only. Baseline
                // excludes B pictures. For Main/High also require POC type 2
                // and verify slice types throughout the file.
                guard sets.count == 2, sets[0].count >= 4, sets[0][0] & 31 == 7,
                      sets[1][0] & 31 == 8 else { throw Failure.unsupportedLayout }
                if sets[0][1] != 66 {
                    try validateSequence(sets[0])
                    avcParameters = sets
                }
                avc = true
                var config = Data([1,sets[0][1],sets[0][2],sets[0][3],255,225])
                config += short(sets[0].count) + sets[0] + Data([1]) + short(sets[1].count) + sets[1]
                if sets[0][1] == 100 { config += Data([253,248,248,0]) } // 4:2:0, 8 bit
                description = atom("avc1", visual + atom("avcC", config))
            case "M4S2", "MP4V", "XVID", "DIVX", "DX50", "FMP4":
                guard extra.count >= 5, extra.starts(with: [0,0,1,0xB0]),
                      (1...6).contains(extra[4]) || extra[4] == 8 else { throw Failure.unsupportedLayout }
                description = atom("mp4v", visual + MPEG4SampleDescription.esds(extra))
            default:
                switch code {
                case "WMV1", "WMV2", "WMV3", "WVC1": throw Failure.unsupportedVideo(code == "WVC1" ? "VC-1" : code)
                default: throw Failure.unsupportedLayout
                }
            }
        }

        // Only bounded prefixes of NAL units are needed. Reject longer
        // variable-length codes instead of walking untrusted frame payloads.
        private struct Bits {
            var bytes = [UInt8]()
            var offset = 0

            init(_ unit: Data, skip: Int) {
                var zeros = 0
                for byte in unit.dropFirst(skip).prefix(32) {
                    if zeros >= 2 && byte == 3 { zeros = 0; continue }
                    bytes.append(byte)
                    zeros = byte == 0 ? zeros + 1 : 0
                }
            }

            mutating func bit() throws -> Int {
                guard offset < bytes.count * 8 else { throw Failure.unsupportedLayout }
                defer { offset += 1 }
                return Int(bytes[offset / 8] >> (7 - offset % 8) & 1)
            }

            mutating func unsignedExpGolomb() throws -> Int {
                var zeros = 0, value = 1
                while try bit() == 0 {
                    zeros += 1
                    guard zeros <= 18 else { throw Failure.unsupportedLayout }
                }
                for _ in 0..<zeros { value = try value * 2 + bit() }
                return value - 1
            }
        }

        private func validateSequence(_ sps: Data) throws {
            var bits = Bits(sps, skip: 4)
            let profile = sps[1]
            guard profile == 77 || profile == 100,
                  try bits.unsignedExpGolomb() <= 31 else { throw Failure.unsupportedLayout }
            if profile == 100 {
                // Only 8-bit 4:2:0 without scaling matrices.
                guard try bits.unsignedExpGolomb() == 1, try bits.unsignedExpGolomb() == 0,
                      try bits.unsignedExpGolomb() == 0, try bits.bit() == 0,
                      try bits.bit() == 0 else { throw Failure.unsupportedLayout }
            }
            guard try bits.unsignedExpGolomb() <= 12, try bits.unsignedExpGolomb() == 2,
                  try bits.unsignedExpGolomb() <= 16, try bits.bit() == 0,
                  try bits.unsignedExpGolomb() + 1 == (width + 15) / 16,
                  try bits.unsignedExpGolomb() + 1 == (height + 15) / 16,
                  try bits.bit() == 1 else { throw Failure.unsupportedLayout }
        }

        private func validatePicture(_ units: [Data]) throws {
            var hasFirstSlice = false
            for unit in units {
                guard unit[0] & 0x80 == 0 else { throw Failure.invalid }
                let type = Int(unit[0] & 31)
                switch type {
                case 7, 8:
                    guard unit == avcParameters[type - 7] else { throw Failure.unsupportedLayout }
                case 1, 5:
                    var bits = Bits(unit, skip: 1)
                    let first = try bits.unsignedExpGolomb()
                    let slice = try bits.unsignedExpGolomb()
                    guard [0,2,5,7].contains(slice), (first == 0) != hasFirstSlice,
                          !sync || type == 5 else { throw Failure.unsupportedLayout }
                    hasFirstSlice = true
                case 6, 9, 12: break
                default: throw Failure.unsupportedLayout
                }
            }
            guard hasFirstSlice else { throw Failure.invalid }
        }

        /// Convert Annex B framing to length-prefixed AVC samples without decoding.
        static func units(_ data: Data) throws -> [Data] {
            var list = [Data]()
            var p = 0
            while p < data.count {
                guard list.count < 1024, let start = data.range(of: Data([0,0,1]), in: p..<data.count),
                      start.lowerBound <= p + 1, start.lowerBound == p || data[p] == 0 else { throw Failure.invalid }
                let first = start.upperBound
                p = data.range(of: Data([0,0,1]), in: first..<data.count)?.lowerBound ?? data.count
                var end = p
                while end > first && data[end-1] == 0 { end -= 1 }
                guard end > first else { throw Failure.invalid }
                list.append(data.subdata(in: first..<end))
            }
            return list
        }

        func emit(to file: FileHandle?, position: inout Int) throws {
            guard chunks.count < 500_000 else { throw Failure.invalid }
            if let mpegAudio {
                guard abs(time * rate - frames * 1000) <= rate else { throw Failure.unsupportedAudio }
                do { try MPEG1AVI.audioFrame(buffer, channels: channels, rate: rate, layer: mpegAudio) }
                catch { throw Failure.unsupportedAudio }
                frames += 1152
            } else if stride > 0 {
                guard pending % stride == 0, abs(time * rate - frames * 1000) <= rate else { throw Failure.invalid }
                frames += pending / stride
            } else {
                guard chunks.last.map({ time > $0.time }) ?? (time <= 100 && sync) else { throw Failure.invalid }
                if sync { keys.append(chunks.count+1) }
                if avc {
                    let units = try Self.units(buffer)
                    if !avcParameters.isEmpty { try validatePicture(units) }
                    buffer.removeAll(keepingCapacity: true)
                    for unit in units {
                        buffer.append(words(unit.count))
                        buffer.append(unit)
                    }
                }
            }
            let size = file == nil ? pending : buffer.count
            guard size > 0, position + size < 137_438_953_472 else { throw Failure.invalid }
            chunks.append((position, size, time))
            try file?.write(contentsOf: buffer)
            position += size
            pending = 0
            buffer.removeAll(keepingCapacity: true)
        }

        func track(duration: Int, partial: Bool) throws -> Data {
            guard partial || pending == 0, !chunks.isEmpty else { throw Failure.invalid }
            let video = stride == 0 && mpegAudio == nil
            // MPEG audio encoder delay can shift the first video frame.
            // Keep the offset in the MOV timeline rather than shifting audio.
            let start = video ? chunks[0].time : 0
            let length = video ? duration - start : frames
            let ms = video ? duration : (frames * 1000 + rate/2) / rate
            guard abs(ms-duration) <= 1000 else { throw Failure.invalid }
            let header = words(3,0,0,video ? 1 : 2,0,ms,0,0,0,video ? 0 : 1 << 24)
            var tk = atom("tkhd", header + matrix + words(width << 16,height << 16))
            if start > 0 {
                tk += atom("edts", atom("elst", words(0,2,start,0xFFFFFFFF,65536,length,0,65536)))
            }
            var media = atom("mdhd", words(0,0,0,rate,length,0))
            media += atom("hdlr", words(0,0) + Data((video ? "vide" : "soun").utf8) + Data(count: 13))
            var info = video ? atom("vmhd", words(1,0,0)) : atom("smhd",words(0,0))
            info += atom("dinf",atom("dref",words(0,1) + atom("url ",words(1))))
            let count = chunks.count
            var times = video ? words(0,count) : mpegAudio != nil ? words(0,1,count,1152) : words(0,1,frames,1)
            var sizes = stride == 0 ? words(0,0,count) : words(0,stride,frames)
            let wide = (chunks.last?.pos ?? 0) > Int(UInt32.max)
            var positions = words(0,count)
            var map = stride == 0 ? words(0,1,1,1,1) : Data()
            for (i,chunk) in chunks.enumerated() {
                if i.isMultiple(of: 512) { try Task.checkCancellation() }
                if wide {
                    withUnsafeBytes(of: UInt64(chunk.pos).bigEndian) { positions.append(contentsOf: $0) }
                } else {
                    positions.append(words(chunk.pos))
                }
                if video {
                    let end = i+1 == count ? duration : chunks[i+1].time
                    times.append(words(1,end - chunk.time))
                }
                if stride == 0 {
                    sizes.append(words(chunk.size))
                } else if i == 0 || chunks[i-1].size != chunk.size {
                    map.append(words(i+1,chunk.size / stride,1))
                }
            }
            var table = atom("stsd", words(0,1) + description) + atom("stts", times)
            if video {
                var sync = words(0,keys.count)
                for key in keys { sync.append(words(key)) }
                table += atom("stss",sync)
            }
            if stride != 0 { map = words(0, map.count / 12) + map }
            table += atom("stsc", map) + atom("stsz", sizes) + atom(wide ? "co64" : "stco", positions)
            media += atom("minf",info + atom("stbl", table))
            return atom("trak",tk + atom("mdia",media))
        }
    }

    private static let matrix = words(65536,0,0,0,65536,0,0,0,1 << 30)
    private static func short(_ x: Int) -> Data { withUnsafeBytes(of: UInt16(x).bigEndian) { Data($0) } }
    private static func words(_ values: Int...) -> Data {
        var result = Data()
        for value in values { withUnsafeBytes(of: UInt32(value).bigEndian) { result.append(contentsOf: $0) } }
        return result
    }
    private static func atom(_ type: String, _ body: Data) -> Data { words(body.count+8) + Data(type.utf8) + body }
}
