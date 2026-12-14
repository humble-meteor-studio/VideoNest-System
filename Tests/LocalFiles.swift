// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main enum LocalFiles {
    static func main() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }

        let original = dir.appendingPathComponent("film.en.srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: original)
        let captions = try SubtitleCues(original)
        precondition(captions.text(at: 1.5) == "Hello")
        let alias = dir.appendingPathComponent("linked.srt")
        try files.createSymbolicLink(at: alias, withDestinationURL: original)
        let large = dir.appendingPathComponent("large.srt")
        try files.copyItem(at: original, to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: 8_000_001)
        try handle.close()
        for rejected in [alias, large, dir, URL(string: "https://example.invalid/file.srt")!] {
            precondition((try? SubtitleCues(rejected)) == nil)
        }
        let remote = URL(string: "https://example.invalid/file.mp4")!
        precondition((try? SystemInspector.localAsset(remote)) == nil)

        for (stride, offset) in [(188, 0), (192, 4)] {
            var bytes = [UInt8](repeating: 0, count: stride * 5)
            for i in 0..<5 {
                bytes[offset + i * stride] = 0x47
                bytes[offset + i * stride + 3] = 0x10
            }
            precondition(SystemInspector.Header.identify(bytes) == .transport)
            bytes[offset] = 0
            precondition(SystemInspector.Header.identify(bytes) == .other)
        }
        print("PASS local subtitle boundaries, file references and transport signatures")
    }
}
