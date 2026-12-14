// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Small structural fixtures only. Playback tests use separate real media.
@main enum LegacyContainers {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sequence = Data([0,0,1,0xB3, 10,0,96,0x13, 0,0,0x20,0])
        let picture = Data([0,0,1,0, 0,8,0,0,0,0,1,1])
        let key = try MPEG1AVI.picture(sequence + picture, width: 160, height: 96)
        precondition(key)
        for invalid in [sequence + picture + picture, sequence + picture.prefix(6),
                        Data([0,0,1,0,0,24,0,0,0,0,1,1])] {
            do {
                _ = try MPEG1AVI.picture(invalid, width: 160, height: 96)
                fatalError("Invalid or reordered picture accepted")
            } catch AVIContainer.Failure.unsupported {}
        }
        let audio = Data([255, 253, 132, 0]) + Data(count: 380)
        try MPEG1AVI.audioFrame(audio, channels: 2, rate: 48000)
        do {
            try MPEG1AVI.audioFrame(audio.dropLast(), channels: 2, rate: 48000)
            fatalError("Truncated MP2 accepted")
        } catch AVIContainer.Failure.unsupported {}

        // Interleave a picture inside an MP3 frame, without relying on idx1.
        func le(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        func chunk(_ id: String, _ bytes: Data) -> Data {
            Data(id.utf8) + le(bytes.count) + bytes + Data(count: bytes.count % 2)
        }
        func track(_ id: String, _ format: Data) -> Data {
            var h = Data(id.utf8) + Data(count: 16)
            h += le(1) + le(25) + le(0) + le(1) + Data(count: 12)
            return chunk("LIST", Data("strl".utf8) + chunk("strh", h) + chunk("strf", format))
        }
        let header = chunk("avih", Data(count: 24) + le(2) + Data(count: 28))
        var video = le(40) + le(160) + le(96) + le(1)
        video += Data("MJPG".utf8) + Data(count: 20)
        let sound = Data([85,0,2,0]) + le(48000) + Data(count: 8)
        let list = Data("hdrl".utf8) + header + track("vids", video) + track("auds", sound)
        let mp3 = Data([255,251,148,0]) + Data(repeating: 97, count: 380)
        let source = directory.appendingPathComponent("source.avi")
        let destination = directory.appendingPathComponent("remux.mov")
        for truncated in [false, true] {
            var media = Data("movi".utf8) + chunk("01wb", mp3.prefix(3))
            media += chunk("00dc", Data([255,216,255,217]))
            media += chunk("01wb", mp3.dropFirst(3).dropLast(truncated ? 1 : 0))
            let bytes = chunk("RIFF", Data("AVI ".utf8) + chunk("LIST", list) + chunk("LIST", media))
            try bytes.write(to: source)
            do {
                try await AVIContainer.copy(source, to: destination)
                let result = try Data(contentsOf: destination)
                precondition(!truncated && result.range(of: mp3) != nil)
                try FileManager.default.removeItem(at: destination)
            } catch is AVIContainer.Failure {
                precondition(truncated && !FileManager.default.fileExists(atPath: destination.path))
            }
            let original = try Data(contentsOf: source)
            precondition(original == bytes)
        }
        try MPEG1AVI.audioFrame(mp3, channels: 2, rate: 48000, layer: .mp3)
        do {
            try MPEG1AVI.audioFrame(mp3, channels: 2, rate: 48000, layer: .mp2)
            fatalError("Mislabeled audio accepted")
        } catch AVIContainer.Failure.unsupported {}

        // Extended Xvid encoder metadata crosses the 7-bit descriptor length boundary.
        var xvid = video
        xvid.replaceSubrange(16..<20, with: "XVID".utf8)
        let config = Data([0,0,1,0x20,1,0,0,1,0xB2]) + Data(repeating: 65, count: 120)
        let encoded = Data([5,0x81,1]) + config
        for (tag, codec) in [(1,"raw "), (6,"alaw"), (7,"ulaw")] {
            let wave = Data([UInt8(tag),0,2,0]) + le(48000) + le(96000) + Data([2,0,8,0])
            let streams = Data("hdrl".utf8) + header + track("vids", xvid) + track("auds", wave)
            for (pictureType, byteCount) in [(0, 8), (0, 7), (128, 8)] {
                let vop = config + Data([0,0,1,0xB6,UInt8(pictureType)])
                let data = Data("movi".utf8) + chunk("00dc", vop) + chunk("01wb", Data(count: byteCount))
                let bytes = chunk("RIFF", Data("AVI ".utf8) + chunk("LIST", streams) + chunk("LIST", data))
                try bytes.write(to: source)
                let valid = byteCount == 8 && pictureType == 0
                do {
                    try await AVIContainer.copy(source, to: destination)
                    let result = try Data(contentsOf: destination)
                    precondition(valid && result.range(of: encoded) != nil)
                    precondition(result.range(of: Data(codec.utf8)) != nil)
                    try FileManager.default.removeItem(at: destination)
                } catch let failure as AVIContainer.Failure {
                    precondition(failure.localizedDescription.contains("B-frames") == (pictureType == 128))
                    precondition(!valid && !FileManager.default.fileExists(atPath: destination.path))
                }
            }
        }
        print("PASS MPEG-1, MP2/MP3, extended Xvid, 8-bit PCM, G.711, malformed frames and source preservation")
    }
}
