// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A virtual, self-contained QuickTime movie. Only the sample tables are resident.
/// Each chunk of pictures is followed by the corresponding PCM samples.
struct AVIMovieLayout: Sendable {
    struct Block: Sendable {
        let offset: Int64
        let length: Int
        let videoBytes: Int
        let startFrame: Int
        let count: Int
    }

    static let cacheBudget = 64 << 20
    // Keep the full decode interval for sequential reads and long GOPs, but
    // recycle the large slot rather than shortening the helper request.
    let slotCount: Int
    var maximumBlockBytes: Int { layout.maximumBlockBytes }
    var maximumVideoBytes: Int { layout.step * layout.pixels }
    // PCM read-ahead may run several seconds ahead of the visible frame.
    // Use only the space remaining after reserving every picture slot.
    var audioBudget: Int { min(2 << 20, Self.cacheBudget - slotCount * maximumVideoBytes) }
    let header: Data
    let length: Int64
    private let layout: Layout

    init(probe: Data) throws {
        let layout = try Layout(probe)
        // Keep adjacent audio and video reads together within the cache budget.
        slotCount = max(1, min(4, Self.cacheBudget / layout.maximumBlockBytes))
        self.layout = layout
        header = try layout.header()
        length = Int64(header.count + layout.byteOffset(layout.frames))
    }

    func block(at offset: Int64) -> Block? {
        guard offset >= header.count, offset < length else { return nil }
        let relative = Int(offset) - header.count
        var low = 0, high = layout.chunks
        while high - low > 1 {
            let mid = low + (high - low) / 2
            if layout.byteOffset(mid * layout.step) <= relative { low = mid }
            else { high = mid }
        }
        return block(startingAt: low * layout.step)
    }

    func block(atSeconds time: Double) -> Block? {
        let frame = time * Double(layout.fpsNum) / Double(layout.fpsDen)
        guard frame >= 0, frame < Double(layout.frames) else { return nil }
        // A rational timestamp round-tripped through seconds may fall a
        // fraction of an ulp below an exact frame boundary.
        let nearest = frame.rounded()
        let index = abs(frame - nearest) <= 2 * frame.ulp ? Int(nearest) : Int(frame)
        return block(startingAt: min(index, layout.frames - 1) / layout.step * layout.step)
    }

    private func block(startingAt start: Int) -> Block {
        let end = min(start + layout.step, layout.frames)
        let base = layout.byteOffset(start)
        return Block(offset: Int64(header.count + base), length: layout.byteOffset(end) - base,
                     videoBytes: (end - start) * layout.pixels, startFrame: start, count: end - start)
    }

    private struct Layout: Sendable {
        let width, height, fpsNum, fpsDen, frames, rate, channels, step: Int
        let maximumBlockBytes: Int
        var pixels: Int { width * height * 2 }
        var chunks: Int { (frames + step - 1) / step }

        init(_ probe: Data) throws {
            guard probe.count <= 256, let text = String(data: probe, encoding: .ascii) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let values = try text.split(whereSeparator: { $0.isWhitespace }).map { token -> Int in
                guard let value = Int(token), value >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                return value
            }
            guard values.count == 8 else { throw CocoaError(.fileReadCorruptFile) }
            width = values[0]; height = values[1]; fpsNum = values[2]; fpsDen = values[3]
            frames = values[4]; rate = values[5]; channels = values[6]
            // Bound arithmetic before calculating frame, byte or sample counts.
            guard (2...4096).contains(width), width.isMultiple(of: 2), (1...2160).contains(height),
                  (1...100_000).contains(fpsDen), fpsNum <= 1_000_000, (fpsDen...120 * fpsDen).contains(fpsNum),
                  (1...2_000_000).contains(frames), frames * fpsDen <= UInt32.max,
                  frames * fpsDen <= 21_600 * fpsNum,
                  (rate == 0 && channels == 0) || ((8_000...48_000).contains(rate) && (1...2).contains(channels))
            else { throw CocoaError(.fileReadUnsupportedScheme) }
            // Upper bound includes a rounded-up PCM frame count for each picture.
            let perFrame = width * height * 2 + ((rate * fpsDen + fpsNum - 1) / fpsNum) * channels * 2
            // Bound ordinary requests to 32 MiB without shortening playback chunks.
            // Cap each sample table at 500,000 chunks.
            let minimum = (frames + 499_999) / 500_000
            let blockLimit = min(max(1, fpsNum * 3 / (4 * fpsDen)), AVIMovieLayout.cacheBudget / perFrame)
            guard minimum <= blockLimit else { throw CocoaError(.fileReadTooLarge) }
            step = max(minimum, min(blockLimit, AVIMovieLayout.cacheBudget / 2 / perFrame))
            maximumBlockBytes = step * perFrame
        }

        // Match the helper's floor convention at both ends, including fractional frame rates.
        func samples(_ frame: Int) -> Int { frame * fpsDen * rate / fpsNum }
        func byteOffset(_ frame: Int) -> Int { frame * pixels + samples(frame) * channels * 2 }

        func header() throws -> Data {
            var result = atom("ftyp", Data("qt  ".utf8) + words(0) + Data("qt  ".utf8))
            let moov = result.count
            result += words(0) + Data("moov".utf8)
            result += atom("mvhd", words(0,0,0,fpsNum,frames * fpsDen,65536,1 << 24,0,0)
                           + matrix + Data(count: 24) + words(3))
            // co64 is the last atom of each track. Reserve it once, then fill
            // both tables in place once the mdat offset is known.
            result += try track(video: true)
            let videoOffsets = result.count - chunks * 8
            if channels > 0 { result += try track(video: false) }
            let audioOffsets = result.count - chunks * 8
            result.replaceSubrange(moov..<(moov + 4), with: words(result.count - moov))
            result += words(1) + Data("mdat".utf8) + wide(16 + byteOffset(frames))
            let base = result.count
            try result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for i in 0..<chunks {
                    if i.isMultiple(of: 512) { try Task.checkCancellation() }
                    let start = i * step
                    let video = base + byteOffset(start)
                    bytes.storeBytes(of: UInt64(video).bigEndian, toByteOffset: videoOffsets + i * 8, as: UInt64.self)
                    if channels > 0 {
                        let audio = video + min(step, frames - start) * pixels
                        bytes.storeBytes(of: UInt64(audio).bigEndian, toByteOffset: audioOffsets + i * 8, as: UInt64.self)
                    }
                }
            }
            return result
        }

        private func track(video: Bool) throws -> Data {
            let scale = video ? fpsNum : rate
            let count = video ? frames : samples(frames)
            let delta = video ? fpsDen : 1
            let stride = video ? pixels : channels * 2
            let track = words(3,0,0,video ? 1 : 2,0,frames * fpsDen,0,0,0,video ? 0 : 1 << 24)
            let dimensions = video ? words(width << 16,height << 16) : words(0,0)
            let tkhd = atom("tkhd", track + matrix + dimensions)
            var media = atom("mdhd", words(0,0,0,scale,count * delta,0))
            media += atom("hdlr", words(0,0) + Data((video ? "vide" : "soun").utf8) + Data(count: 13))
            var info = video ? atom("vmhd", words(1,0,0)) : atom("smhd", words(0,0))
            info += atom("dinf",atom("dref",words(0,1) + atom("url ",words(1))))
            let description: Data
            if video {
                var visual = words(0,1,0,0,0,0,width << 16 | height,72 << 16,72 << 16,0)
                visual += Data([0,1]) + Data(count: 32) + words(0x0018FFFF)
                description = atom("2vuy", visual)
            } else {
                description = atom("sowt", words(0,1,0,0,channels << 16 | 16,0,rate << 16))
            }
            var map = Data(), previous = 0
            for i in 0..<chunks {
                if i.isMultiple(of: 512) { try Task.checkCancellation() }
                let start = i * step, end = min(start + step, frames)
                let n = video ? end - start : samples(end) - samples(start)
                if n != previous {
                    map += words(i + 1,n,1)
                    previous = n
                }
            }
            var table = atom("stsd", words(0,1) + description) + atom("stts", words(0,1,count,delta))
            table += atom("stsc", words(0,map.count / 12) + map)
            table += atom("stsz", words(0,stride,count)) + atom("co64", words(0,chunks) + Data(count: chunks * 8))
            media += atom("minf",info + atom("stbl", table))
            return atom("trak",tkhd + atom("mdia",media))
        }

        private var matrix: Data { words(65536,0,0,0,65536,0,0,0,1 << 30) }
        private func wide(_ value: Int) -> Data { withUnsafeBytes(of: UInt64(value).bigEndian) { Data($0) } }
        private func words(_ values: Int...) -> Data {
            var data = Data()
            for value in values {
                withUnsafeBytes(of: UInt32(value).bigEndian) { data.append(contentsOf: $0) }
            }
            return data
        }
        private func atom(_ type: String, _ body: Data) -> Data { words(body.count + 8) + Data(type.utf8) + body }
    }
}
