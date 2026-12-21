// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main enum Catalog71 {
    struct Issue: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }
    static func reject(_ reason: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw Issue(message: "Accepted " + reason)
    }

    static func main() throws {
        let catalog = ProjectPreset.standard
        let formats = catalog.filter { $0.production == nil }
        let templates = catalog.filter { $0.production != nil }
        try check(formats.count == 18 && templates.count == 14 && Set(catalog.map(\.name)).count == 32, "catalog")
        try check(catalog.allSatisfy { $0.builtIn && $0.valid }, "invalid built-in preset")
        let sizes = Set(["1920x1080", "3840x2160", "1080x1920", "2160x3840", "1080x1080", "3840x1600",
                         "1080x1350", "1280x720", "2560x1440", "2048x1080", "4096x2160", "4096x1716",
                         "1440x1080", "3440x1440", "1440x2560", "2160x2160", "5120x2880", "7680x4320"])
        try check(Set(formats.map { "\($0.settings.width)x\($0.settings.height)" }) == sizes, "format sizes")
        for format in formats {
            try check(ProjectPreset.recommended(for: format.settings) == format, "recommendation " + format.name)
        }
        try check(ProjectPreset.recommended(for: .init(width: 720, height: 1280))?.name == "Vertical HD", "portrait")
        try check(ProjectPreset.recommended(for: .init(width: 3000, height: 1688))?.name == "QHD 1440p", "downscale")
        try check(ProjectPreset.recommended(for: .init(width: 8192, height: 500)) == nil, "bad match")
        try check(ProjectPreset.recommended(for: .init(width: 0, height: 0)) == nil, "zero dimensions")
        print("PASS 18 format sizes, source recommendations, portrait, scaling and outliers")

        let expected = [
            "YouTube": [3840, 2160, 30, 3, 4], "Shorts & Reels": [1080, 1920, 30, 3, 3],
            "Social Media": [1080, 1350, 30, 2, 3], "Documentary": [3840, 2160, 25, 4, 6],
            "Short Film": [4096, 2160, 24, 4, 6], "Interview": [3840, 2160, 25, 3, 5],
            "Video Podcast": [1920, 1080, 30, 4, 6], "Multicam": [3840, 2160, 25, 4, 6],
            "Gaming": [2560, 1440, 60, 3, 4], "Sports & Action": [3840, 2160, 60, 3, 4],
            "Music Video": [3840, 2160, 25, 3, 3], "Freeform": [1920, 1080, 30, 2, 2],
            "Family & Travel": [3840, 2160, 25, 2, 3], "Screen Recording": [2560, 1440, 30, 3, 3]
        ]
        for item in templates {
            let s = item.settings
            try check(expected[item.name] == [s.width, s.height, s.fpsNumerator, item.videoTracks, item.audioTracks],
                      "template " + item.name)
            try check(s.fpsDenominator == 1 && s.sampleRate == 48_000 && s.channels == 2 && item.autoSave, "defaults")
            guard let plan = item.production else { throw Issue(message: "missing plan") }
            let edited = plan.resized(videoTracks: 8, audioTracks: 1)
            try check(edited.videoNames.starts(with: plan.videoNames) && edited.videoNames.last == "V8" &&
                      edited.audioNames == Array(plan.audioNames.prefix(1)), "changing track count")
        }
        print("PASS 14 production templates, named tracks and resizing")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let good = root.appending(path: "preset.json")
        for item in catalog {
            try item.write(to: good)
            var wanted = item
            wanted.builtIn = false
            let loaded = try ProjectPreset.read(from: good)
            try check(loaded == wanted && loaded.category == "My Presets", "round trip " + item.name)
            try reject("overwrite") { try item.write(to: good) }
            try check(try ProjectPreset.read(from: good) == wanted, "changed after conflict")
            try fm.removeItem(at: good)
        }
        for channels in [3, 6, 8] {
            var sound = templates[0]
            sound.builtIn = false
            sound.settings.sampleRate = 96_000
            sound.settings.channels = channels
            sound.settings.surround = channels == 3 ? nil : true
            try sound.write(to: good)
            try check(try ProjectPreset.read(from: good) == sound, "multichannel preset round trip")
            try fm.removeItem(at: good)
        }
        var copy = templates[0]
        copy.name = "Skärgård 🎬"
        copy.settings.background = NLEBackground(red: 0.1, green: 0.5185726470172786, blue: 1, blur: true)
        copy.builtIn = false
        try copy.write(to: good)
        try check(try ProjectPreset.read(from: good) == copy, "custom background and UTF-8")
        let link = root.appending(path: "link.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: good)
        try reject("symbolic link") { _ = try ProjectPreset.read(from: link) }
        try reject("directory") { _ = try ProjectPreset.read(from: root) }
        let bad = root.appending(path: "bad.json")
        let bytes = try Data(contentsOf: good)
        func invalid(_ reason: String, _ data: Data) throws {
            try data.write(to: bad)
            try reject(reason) { _ = try ProjectPreset.read(from: bad) }
        }
        try invalid("oversize", bytes + Data(repeating: 32, count: 32_768))
        try invalid("truncated", bytes.prefix(bytes.count / 2))
        guard var packet = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              var payload = packet["preset"] as? [String: Any] else { throw Issue(message: "schema") }
        packet["version"] = 2
        try invalid("unknown version", JSONSerialization.data(withJSONObject: packet))
        packet["version"] = 1
        payload["media"] = ["/private/tmp/file.mov"]
        packet["preset"] = payload
        try invalid("media injection", JSONSerialization.data(withJSONObject: packet))
        for change: (inout ProjectPreset) -> Void in [
            { $0.settings.width = 15 }, { $0.settings.surround = true }, { $0.settings.channelNames = ["Only one"] },
            { $0.settings.channels = 9 }, { $0.audioTracks = 0 },
            { $0.videoTracks += 1 }, { $0.production?.workspace = "unknown" }, { $0.production?.delivery = "copy" },
            { $0.production?.videoNames[0] = "" }, { $0.name = "a\nb" }
        ] {
            var invalidItem = copy
            change(&invalidItem)
            try check(!invalidItem.valid, "invalid field")
            packet["preset"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(invalidItem))
            try invalid("invalid preset data", JSONSerialization.data(withJSONObject: packet))
        }
        print("PASS JSON round trips, conflicts, UTF-8, strict schema, file and input validation")
    }
}
