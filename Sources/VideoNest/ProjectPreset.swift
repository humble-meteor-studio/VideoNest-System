// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

struct ProductionPlan: Codable, Equatable, Sendable {
    var videoNames: [String]
    var audioNames: [String]
    var workspace: String
    var delivery: String

    var valid: Bool {
        ["Media", "Cut", "Edit", "Effects", "Color", "Audio", "Deliver"].contains(workspace) &&
        ["render", "mp4", "hevc", "proRes", "proResHQ"].contains(delivery) &&
        [videoNames, audioNames].allSatisfy { names in
            (1...8).contains(names.count) && names.allSatisfy(ProjectPreset.validLabel)
        }
    }

    /// Keep the names of retained tracks when adapting a template in Custom.
    func resized(videoTracks: Int, audioTracks: Int) -> Self {
        func fit(_ names: [String], _ count: Int, _ prefix: String) -> [String] {
            (0..<max(0, min(count, 8))).map { i in names.indices.contains(i) ? names[i] : "\(prefix)\(i + 1)" }
        }
        return Self(videoNames: fit(videoNames, videoTracks, "V"), audioNames: fit(audioNames, audioTracks, "A"),
                    workspace: workspace, delivery: delivery)
    }
}

/// Presets contain edit configuration only. No project paths, source URLs or file actions.
struct ProjectPreset: Identifiable, Codable, Equatable, Sendable {
    var name: String
    var settings: NLESettings
    var builtIn = false
    var videoTracks = 2
    var audioTracks = 2
    var autoSave = true
    var proxies = false
    var production: ProductionPlan? = nil
    var id: String { name }

    fileprivate static func validLabel(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 60 && s.utf8.count <= 240 &&
        s == s.trimmingCharacters(in: .whitespacesAndNewlines) &&
        s.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    var valid: Bool {
        guard Self.validLabel(name),
              ProjectCreation.validation(name: "Project", settings: settings,
                videoTracks: videoTracks, audioTracks: audioTracks) == nil else { return false }
        guard let production else { return true }
        return production.valid && production.videoNames.count == videoTracks && production.audioNames.count == audioTracks
    }

    var category: String {
        guard builtIn else { return "My Presets" }
        switch name {
        case "Cinematic", "DCI 2K", "DCI 4K", "Cinematic Scope", "Short Film": return "Cinema"
        case "Vertical HD", "Vertical 4K", "Square", "Social Portrait", "Vertical QHD", "Square 4K",
             "YouTube", "Shorts & Reels", "Social Media": return "Social Media"
        case "Gaming", "Screen Recording": return "Gaming"
        case "Classic 4:3": return "Legacy"
        default: return production == nil ? "Standard" : "Production"
        }
    }

    private static let formats: [Self] = [
        ("Full HD", 1920, 1080), ("4K UHD", 3840, 2160), ("Vertical HD", 1080, 1920),
        ("Vertical 4K", 2160, 3840), ("Square", 1080, 1080), ("Cinematic", 3840, 1600),
        ("Social Portrait", 1080, 1350), ("HD 720p", 1280, 720), ("QHD 1440p", 2560, 1440),
        ("DCI 2K", 2048, 1080), ("DCI 4K", 4096, 2160), ("Cinematic Scope", 4096, 1716),
        ("Classic 4:3", 1440, 1080), ("Ultrawide", 3440, 1440), ("Vertical QHD", 1440, 2560),
        ("Square 4K", 2160, 2160), ("5K", 5120, 2880), ("8K UHD", 7680, 4320)
    ].map { Self(name: $0.0, settings: NLESettings(width: $0.1, height: $0.2), builtIn: true) }

    private static func template(_ title: String, _ width: Int, _ height: Int, fps: Int, depth: Int = 8,
                                 proxies: Bool = false, workspace: String, delivery: String = "mp4",
                                 video: [String], audio: [String]) -> Self {
        let settings = NLESettings(width: width, height: height, fpsNumerator: fps, bitDepth: depth,
                                   sampleRate: 48_000, channels: 2)
        return Self(name: title, settings: settings, builtIn: true, videoTracks: video.count,
                    audioTracks: audio.count, autoSave: true, proxies: proxies,
                    production: ProductionPlan(videoNames: video, audioNames: audio,
                                               workspace: workspace, delivery: delivery))
    }

    static let standard: [Self] = formats + [
        template("YouTube", 3840, 2160, fps: 30, proxies: true, workspace: "Edit",
                 video: ["Main", "B-roll", "Graphics"], audio: ["Camera", "Voice-over", "Music", "Effects"]),
        template("Shorts & Reels", 1080, 1920, fps: 30, workspace: "Cut",
                 video: ["Main", "Overlay", "Captions"], audio: ["Original", "Voice-over", "Music"]),
        template("Social Media", 1080, 1350, fps: 30, workspace: "Cut",
                 video: ["Main", "Graphics"], audio: ["Original", "Music", "Effects"]),
        template("Documentary", 3840, 2160, fps: 25, depth: 10, proxies: true, workspace: "Media", delivery: "proRes",
                 video: ["Interview", "B-roll", "Archive", "Titles"],
                 audio: ["Dialogue", "Interview", "Narration", "Ambience", "Music", "Effects"]),
        template("Short Film", 4096, 2160, fps: 24, depth: 10, proxies: true, workspace: "Edit", delivery: "proResHQ",
                 video: ["Scene", "Inserts", "Composites", "Titles"],
                 audio: ["Production", "Dialogue", "ADR", "Foley", "Ambience", "Score"]),
        template("Interview", 3840, 2160, fps: 25, proxies: true, workspace: "Edit",
                 video: ["Camera A", "Camera B", "Cutaways"],
                 audio: ["Camera", "Interviewer", "Guest", "Room tone", "Music"]),
        template("Video Podcast", 1920, 1080, fps: 30, workspace: "Audio",
                 video: ["Wide", "Host", "Guest", "Graphics"],
                 audio: ["Reference", "Host", "Guest 1", "Guest 2", "Music", "Effects"]),
        template("Multicam", 3840, 2160, fps: 25, depth: 10, proxies: true, workspace: "Edit", delivery: "proRes",
                 video: ["Camera A", "Camera B", "Camera C", "Camera D"],
                 audio: ["Reference", "Camera B", "Camera C", "Camera D", "Recorder", "Music"]),
        template("Gaming", 2560, 1440, fps: 60, proxies: true, workspace: "Edit",
                 video: ["Gameplay", "Camera", "Overlay"], audio: ["Game", "Microphone", "Chat", "Music"]),
        template("Sports & Action", 3840, 2160, fps: 60, depth: 10, proxies: true, workspace: "Cut", delivery: "hevc",
                 video: ["Action", "Replay", "Scoreboard"], audio: ["Field", "Commentary", "Crowd", "Music"]),
        template("Family & Travel", 3840, 2160, fps: 25, proxies: true, workspace: "Cut",
                 video: ["Footage", "Titles"], audio: ["Original", "Narration", "Music"]),
        template("Music Video", 3840, 2160, fps: 25, proxies: true, workspace: "Edit",
                 video: ["Performance", "Details", "Titles"], audio: ["Guide", "Music", "Effects"]),
        template("Freeform", 1920, 1080, fps: 30, workspace: "Edit",
                 video: ["V1", "V2"], audio: ["A1", "A2"]),
        template("Screen Recording", 2560, 1440, fps: 30, workspace: "Edit",
                 video: ["Screen", "Presenter", "Callouts"], audio: ["System", "Microphone", "Voice-over"])
    ]

    /// Suggest framing only. Avoid inferring a production workflow from the file's dimensions.
    /// Rank by aspect first, then prefer keeping or reducing the source resolution.
    static func recommended(for settings: NLESettings) -> Self? {
        guard settings.width > 0, settings.height > 0 else { return nil }
        let aspect = Double(settings.width) / Double(settings.height)
        var best: (preset: Self, error: Double, scale: Double)?
        for preset in formats {
            let frame = preset.settings
            let error = abs(log(Double(frame.width) / Double(frame.height) / aspect))
            guard error <= log(1.05) else { continue }
            let scale = Double(frame.width) / Double(settings.width)
            let penalty = scale > 1 ? 1 + scale : 1 - scale
            if let best, (error, penalty) >= (best.error, best.scale) { continue }
            best = (preset, error, penalty)
        }
        return best?.preset
    }
}

extension ProjectPreset {
    private struct Exchange: Codable {
        let version: Int
        let preset: ProjectPreset
    }
    private static let limit = 32 * 1024
    private enum ExchangeError: LocalizedError {
        case unreadable, invalid, version
        var errorDescription: String? {
            switch self {
            case .unreadable: "Choose a readable, local preset JSON file up to 32 KB."
            case .invalid: "Check the preset name, timeline, tracks and output settings."
            case .version: "This preset uses an unsupported format version."
            }
        }
    }

    static func read(from url: URL) throws -> Self {
        guard url.isFileURL, !url.hasDirectoryPath, !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              url.query == nil, url.fragment == nil else { throw ExchangeError.unreadable }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw ExchangeError.unreadable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let data = try file.read(upToCount: limit + 1), data.count == info.st_size
        else { throw ExchangeError.unreadable }
        guard let exchange = try? JSONDecoder().decode(Exchange.self, from: data) else { throw ExchangeError.invalid }
        guard exchange.version == 1 else { throw ExchangeError.version }
        // Reject unrecognized fields anywhere in the envelope, including paths and actions.
        guard exchange.preset.valid, !exchange.preset.builtIn,
              let raw = try JSONSerialization.jsonObject(with: data) as? NSDictionary,
              let supported = try JSONSerialization.jsonObject(with: JSONEncoder().encode(exchange)) as? NSDictionary,
              raw == supported else { throw ExchangeError.invalid }
        return exchange.preset
    }

    func write(to url: URL) throws {
        guard valid else { throw ExchangeError.invalid }
        var userCopy = self
        userCopy.builtIn = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(Exchange(version: 1, preset: userCopy))
        guard bytes.count <= Self.limit else { throw ExchangeError.invalid }
        let output = try MovieDestination(url, extension: "json")
        try bytes.write(to: output.temporary, options: .withoutOverwriting)
        try output.seal()
        try output.publish()
    }
}
