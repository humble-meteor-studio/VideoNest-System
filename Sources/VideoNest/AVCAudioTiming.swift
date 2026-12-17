// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Some recorders store a dropout as one AAC packet with a very long duration.
/// Decoding that packet still produces only one AAC frame. Give the media its
/// actual cadence and express missing time as empty edits on the movie timeline.
enum AVCAudioTiming {
    struct Plan: Equatable, Sendable {
        let priming: Double
        let tick: Double
        let sourceEnd: Double
        let end: Double
        let gaps: [ClosedRange<Double>]
    }

    static func repair(_ moov: Data, plans: inout [Int32: Plan]) throws -> Data {
        guard moov.startIndex == 0, (8...(16 << 20)).contains(moov.count),
              moov.word(0) == moov.count, moov.word(4) == 0x6d6f6f76 else { return moov }
        let boxes = try moov.children()
        guard let movie = boxes.first(where: { $0.name == "mvhd" }),
              movie.range.count >= 28, moov[movie.range.lowerBound + 8] == 0 else { return moov }
        let scale = moov.word(movie.range.lowerBound + 20)
        let tracks = boxes.filter { $0.name == "trak" }
        guard (100...1_000_000).contains(scale), tracks.count <= 64 else { return moov }

        var result = moov
        // Replace from the end so earlier offsets stay valid.
        for track in tracks.reversed() {
            try Task.checkCancellation()
            let media = try moov.child("mdia", in: track)
            let handler = try moov.child("hdlr", in: media)
            guard handler.range.count >= 20, moov.word(handler.range.lowerBound + 16) == 0x736f756e,
                  let header = try? moov.child("tkhd", in: track),
                  header.range.count >= 32 else { continue }
            let start = header.range.lowerBound
            let id = Int32(truncatingIfNeeded: moov.word(start + (moov[start + 8] == 1 ? 28 : 20)))
            guard let (fixed, plan) = try repairTrack(Data(moov[track.range]), scale: scale) else { continue }
            plans[id] = plan
            result.replaceSubrange(track.range, with: fixed)
        }
        if result.count != moov.count { result.replaceSubrange(0..<4, with: word(result.count)) }
        return result
    }

    private static func repairTrack(_ track: Data, scale: Int) throws -> (Data, Plan)? {
        let sections = try track.children()
        guard !sections.contains(where: { $0.name == "edts" }),
              let media = sections.first(where: { $0.name == "mdia" }) else { return nil }
        let header = try track.child("mdhd", in: media)
        let h = header.range.lowerBound
        guard header.range.count >= 32, track[h + 8] == 0 else { return nil }
        let rate = track.word(h + 20)
        let info = try track.child("minf", in: media)
        let table = try track.child("stbl", in: info)
        let tables = try track.children(from: table.range.lowerBound + 8, to: table.range.upperBound)
        guard !tables.contains(where: { ["ctts", "senc", "saiz", "saio"].contains($0.name) }),
              let formats = tables.first(where: { $0.name == "stsd" }),
              let sizes = tables.first(where: { $0.name == "stsz" }),
              let timing = tables.first(where: { $0.name == "stts" }) else { return nil }
        let f = formats.range.lowerBound
        guard (8000...65535).contains(rate), formats.range.count >= 52,
              track.word(f + 12) == 1, track.word(f + 16) == formats.range.count - 16,
              track.word(f + 20) == 0x6d703461, track.word(f + 32) == 0, // mp4a, version 0
              track.word(f + 48) == rate << 16 else { return nil }

        let t = timing.range.lowerBound
        guard sizes.range.count >= 20, timing.range.count >= 24,
              track.word(t + 8) == 0, track.word(t + 12) * 8 == timing.range.count - 16 else { return nil }
        let count = track.word(sizes.range.lowerBound + 16)
        let variable = track.word(sizes.range.lowerBound + 12) == 0
        guard (2...1_000_000).contains(count),
              sizes.range.count == 20 + (variable ? count * 4 : 0) else { return nil }

        // Both LC and HE-AAC describe 1024 ticks per packet at the core rate.
        // On unedited AAC, Apple trims 2112 core samples at the decoder input.
        // Delay presentation by that amount and account for the trim at every
        // subsequent boundary, so audio following a gap stays after the gap.
        let packet = 1024, priming = 2112
        let empty = Int(UInt32.max)
        var position = 0, elapsed = 0, nominal = 0
        var sourceStart = priming, movieStart = 0, edits = Data()
        var hasDropout = false
        var inserted: [ClosedRange<Double>] = []
        // Round absolute boundaries, never the individual spans, so edit
        // rounding does not accumulate over a long recording.
        func ticks(_ samples: Int) -> Int { (samples * scale + rate / 2) / rate }
        func edit(_ duration: Int, _ start: Int) {
            edits += word(duration) + word(start) + word(0x00010000)
        }
        movieStart = ticks(priming)
        edit(movieStart, empty)
        for i in stride(from: t + 16, to: timing.range.upperBound, by: 8) {
            let run = track.word(i), delta = track.word(i + 4)
            guard run > 0, run <= count - position, delta > 0 else { return nil }
            if (i - t - 16) % 8192 == 0 { try Task.checkCancellation() }
            if delta == packet {
                nominal += run
                position += run
                elapsed += run * packet
                continue
            }
            if delta >= packet + rate / 10 { hasDropout = true }
            for _ in 0..<run {
                if position % 1024 == 0 { try Task.checkCancellation() }
                position += 1
                elapsed += delta
                guard elapsed <= Int(UInt32.max) else { return nil }
                let mediaEnd = position * packet
                let expected = mediaEnd < priming ? ticks(mediaEnd) : movieStart + ticks(mediaEnd - sourceStart)
                let actual = ticks(elapsed)
                // Tolerate timestamp jitter. Never trim away AAC to catch up.
                guard (expected - actual) * 1000 <= scale * 40 else { return nil }
                if (actual - expected) * 1000 >= scale * 30 && position < count {
                    guard edits.count < 24 * 512, expected > movieStart,
                          actual <= Int(UInt32.max) else { return nil }
                    edit(expected - movieStart, sourceStart - priming)
                    edit(actual - expected, empty)
                    inserted.append(Double(expected) / Double(scale)...Double(actual) / Double(scale))
                    movieStart = actual
                    sourceStart = mediaEnd
                }
            }
        }
        guard position == count, nominal > count / 2, elapsed == track.word(h + 24),
              hasDropout, sourceStart > priming else { return nil }
        let tail = ticks(count * packet - sourceStart)
        guard movieStart + tail <= Int(UInt32.max) else { return nil }
        edit(tail, sourceStart - priming)
        let list = avcAtom("edts", avcAtom("elst", word(0) + word(edits.count / 12) + edits))
        let stts = avcAtom("stts", word(0) + word(1) + word(count) + word(packet))
        var result = track
        result.replaceSubrange((h + 24)..<(h + 28), with: word(count * packet))
        for box in [media, info, table] {
            let offset = box.range.lowerBound
            result.replaceSubrange(offset..<(offset + 4), with: word(box.range.count + stts.count - timing.range.count))
        }
        result.replaceSubrange(timing.range, with: stts)
        result.insert(contentsOf: list, at: media.range.lowerBound)
        result.replaceSubrange(0..<4, with: word(result.count))
        // Report only committed timing edits, never priming or a rejected track.
        let plan = Plan(priming: Double(priming) / Double(rate), tick: 1 / Double(scale) + 1 / Double(rate),
                        sourceEnd: Double(elapsed) / Double(rate), end: Double(movieStart + tail) / Double(scale), gaps: inserted)
        return (result, plan)
    }
}
