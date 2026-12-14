// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Synthetic container records only. Verify offsets, timing and error handling
/// independently of the decoders available on this particular machine.
@main
struct MatroskaTests {
    static func main() async throws {
        func bytes(_ n: Int) -> Data {
            var value = UInt32(n).bigEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func field(_ id: Int, _ data: Data) -> Data {
            let tag = Data(bytes(id).drop(while: { $0 == 0 }))
            return tag + Data([0x40 | UInt8(data.count >> 8), UInt8(data.count & 255)]) + data
        }
        func number(_ id: Int, _ n: Int) -> Data { field(id, bytes(n)) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let source = temp.appendingPathComponent("audio.mkv")
        let header = field(0x1A45DFA3, field(0x4282, Data("matroska".utf8)))
        let info = field(0x1549A966, number(0x2AD7B1, 1_000_000))
        var video = number(0xD7, 1) + number(0x83, 1) + field(0x86, Data("V_MPEG4/ISO/AVC".utf8))
        video += field(0x63A2, Data([1, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0])) + number(0x23E383, 40_000_000)
        let pixels = number(0xB0, 320) + number(0xBA, 240)
        let display = number(0x54B0, 320) + number(0x54BA, 240)
        var audio = number(0xD7, 2) + number(0x83, 2) + field(0x86, Data("A_AAC".utf8))
        audio += field(0x63A2, Data([0x11, 0x90])) + field(0xE1, number(0x9F, 2) + number(0xB5, 0x473B8000))

        func index(_ flags: UInt8, _ payload: [UInt8], allowed: Bool = true, layout: Data? = nil) async throws -> Data {
            let picture = video + field(0xE0, (layout ?? display) + pixels)
            let sound = audio + number(0x9C, allowed ? 1 : 0)
            let tracks = field(0x1654AE6B, field(0xAE, picture) + field(0xAE, sound))
            var cluster = number(0xE7, 0) + field(0xA3, Data([129, 0, 0, 128, 1]))
            cluster += field(0xA3, Data([130, 0, 0, flags] + payload))
            cluster += field(0xA3, Data([130, 0, 64, 128, 9]))
            let segment = Data([0x18, 0x53, 0x80, 0x67, 0xFF]) + info + tracks
            let input = header + segment + field(0x1F43B675, cluster)
            try input.write(to: source)
            let file = try FileHandle(forReadingFrom: source)
            defer { try? file.close() }
            let (_, movie) = try await SystemRemux.virtualMovie(input: file.fileDescriptor, size: input.count, videoOnly: false)
            return movie
        }
        // Exercise both playback paths, including video-only review. Do not rely on a filename.
        let hevc = number(0xD7, 1) + number(0x83, 1) + field(0x86, Data("V_MPEGH/ISO/HEVC".utf8))
        let picture = hevc + number(0x23E383, 40_000_000) + field(0xE0, pixels)
        let tracks = field(0x1654AE6B, field(0xAE, audio) + field(0xAE, picture))
        let input = header + field(0x18538067, info + tracks)
        try input.write(to: source)
        for silent in [false, true] {
            let file = try FileHandle(forReadingFrom: source)
            defer { try? file.close() }
            do {
                _ = try await SystemRemux.virtualMovie(input: file.fileDescriptor, size: input.count, videoOnly: silent)
                preconditionFailure("Accepted HEVC for virtual playback")
            } catch SystemRemux.UnsupportedTrack.hevc {}
            let output = temp.appendingPathComponent("rejected-\(silent).mp4")
            let preview = temp.appendingPathComponent("preview.mp4")
            do {
                try await SystemRemux.copy(source, to: output, videoOnly: silent, previewURL: preview) {
                    preconditionFailure("Preview offered for unsupported video")
                }
                preconditionFailure("Accepted HEVC for copying")
            } catch SystemRemux.UnsupportedTrack.hevc {}
            precondition(!FileManager.default.fileExists(atPath: preview.path))
            let partial = try Data(contentsOf: output)
            precondition(partial.range(of: Data("moov".utf8)) == nil)
        }
        let unchanged = try Data(contentsOf: source)
        precondition(unchanged == input)
        print("PASS direct-only HEVC policy for virtual, temporary, preview and silent playback")
        // Audio can precede video. Never suggest silent review for unsupported video.
        for (codec, name) in [("A_DTS", "DTS"), ("A_TRUEHD", "Dolby TrueHD"),
                              ("A_VORBIS", "Vorbis"), ("A_FLAC", "FLAC")] {
            let sound = number(0xD7, 2) + number(0x83, 2) + field(0x86, Data(codec.utf8))
            let audioEntry = field(0xAE, sound + field(0xE1, number(0x9F, 2)))
            for vp8 in [true, false] {
                let picture = vp8 ? number(0xD7, 1) + number(0x83, 1) + field(0x86, Data("V_VP8".utf8)) : video
                let tracks = field(0x1654AE6B, audioEntry + field(0xAE, picture + field(0xE0, pixels)))
                let input = header + field(0x18538067, info + tracks)
                try input.write(to: source)
                let file = try FileHandle(forReadingFrom: source)
                defer { try? file.close() }
                do {
                    _ = try await SystemRemux.virtualMovie(input: file.fileDescriptor, size: input.count, videoOnly: false)
                    preconditionFailure("Accepted an unsupported track")
                } catch let reason as SystemRemux.UnsupportedTrack {
                    precondition(reason.localizedDescription.contains(vp8 ? "VP8" : name))
                    precondition(reason.localizedDescription.contains("without sound") == !vp8)
                }
            }
        }
        print("PASS Matroska track-specific errors in audio-first files")
        let packets: [UInt8] = [10, 11, 12, 13, 14, 15]
        for (flags, sizes) in [(2, [2, 1, 2]), (4, [2]), (6, [2, 131, 189])] {
            let movie = try await index(UInt8(flags), sizes.map(UInt8.init) + packets)
            let timing = Data("stts".utf8) + bytes(0) + bytes(1) + bytes(4) + bytes(1024)
            precondition(movie.range(of: timing) != nil)
            let destination = temp.appendingPathComponent("\(flags).mp4")
            try await SystemRemux.copy(source, to: destination)
            let copied = try Data(contentsOf: destination)
            precondition(copied.range(of: Data(packets + [9])) != nil)
            let expected = flags == 2 ? [1, 2, 3] : flags == 4 ? [2, 2, 2] : [3, 1, 2]
            let sizesBox = (expected + [1]).reduce(Data("stsz".utf8) + bytes(0) + bytes(0) + bytes(4)) {
                $0 + bytes($1)
            }
            precondition(movie.range(of: sizesBox) != nil && copied.range(of: sizesBox) != nil)
        }
        for (flags, invalid, allowed) in [(2, [1, 255], true), (4, [1, 0], true), (6, [1, 0], true),
                                           (6, [2, 129, 188, 1, 2, 3], true), (2, [0, 1], true),
                                           (4, [2, 1, 2, 3], false)] {
            do {
                _ = try await index(UInt8(flags), invalid.map(UInt8.init), allowed: allowed)
                preconditionFailure("Accepted invalid lacing")
            } catch {
                precondition(!(error is CocoaError))
            }
        }
        for layout in [number(0x54B0, 640), number(0x54BA, 480), display + display] {
            do {
                _ = try await index(4, [2] + packets, layout: layout)
                preconditionFailure("Accepted conflicting display metadata")
            } catch {
                precondition(!(error is CocoaError))
            }
        }
        print("PASS Matroska pipe segment, Xiph, fixed and EBML audio, invalid laces")
    }
}
