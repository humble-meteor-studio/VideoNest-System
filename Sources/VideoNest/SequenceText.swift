// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

/// Edited cues live in the sequence itself. A sidecar is an explicit UTF-8
/// interchange copy, without the project's font, position or animation.
enum SequenceText {
    enum Format: String, Sendable, CaseIterable {
        case srt, vtt
        var separator: String { self == .srt ? "," : "." }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct Issues {
        var overlaps = Set<UUID>()
        var empty = Set<UUID>()
        var invalidTime = Set<UUID>()
        var outside = Set<UUID>()
    }

    private static let ms = NLETime.scale / 1000
    private static let limit = 8_000_000

    static func diagnose(_ marks: [NLEMark], duration: Int64) -> Issues {
        var issues = Issues()
        var longest: NLEMark?
        for cue in marks.filter({ $0.isTitle || $0.subtitle == true }).sorted(by: { $0.start < $1.start }) {
            if cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.empty.insert(cue.id) }
            guard cue.start >= 0, cue.end > cue.start else { issues.invalidTime.insert(cue.id); continue }
            if cue.anchor == .sequence && cue.end > duration { issues.outside.insert(cue.id) }
            guard cue.subtitle == true else { continue }
            if milliseconds(cue.start) == milliseconds(cue.end) { issues.invalidTime.insert(cue.id) }
            if let prior = longest, cue.start < prior.end {
                issues.overlaps.insert(prior.id)
                issues.overlaps.insert(cue.id)
            }
            if longest == nil || cue.end > longest!.end { longest = cue }
        }
        return issues
    }

    private static func milliseconds(_ ticks: Int64) -> Int64 {
        Int64((Int128(ticks) + Int128(ms / 2)) / Int128(ms))
    }

    static func timestamp(_ ticks: Int64, format: Format = .vtt) -> String {
        guard ticks >= 0 else { return "—" }
        let value = milliseconds(ticks)
        return String(format: "%02lld:%02lld:%02lld", value / 3600000, value / 60000 % 60, value / 1000 % 60)
            + format.separator + String(format: "%03lld", value % 1000)
    }

    static func ticks(_ raw: String, short: Bool = false) -> Int64? {
        var parts = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        if short && parts.count == 2 { parts.insert("00", at: 0) }
        guard parts.count == 3 else { return nil }
        let time = parts[2].split(separator: ".", omittingEmptySubsequences: false)
        guard time.count == 2, (2...5).contains(parts[0].count), parts[1].count == 2,
              time[0].count == 2, time[1].count == 3,
              [parts[0],parts[1],time[0],time[1]].allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let h = Int64(parts[0]), let m = Int64(parts[1]), let s = Int64(time[0]), let fraction = Int64(time[1]),
              m < 60, s < 60 else { return nil }
        return Int64(exactly: Int128(((h * 60 + m) * 60 + s) * 1000 + fraction) * Int128(ms))
    }

    static func input(_ url: URL) throws -> [NLEMark] {
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, let format = Format(rawValue: ext == "webvtt" ? "vtt" : ext),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true, !url.path.utf8.contains(0)
        else { throw Failure("Choose a local SRT or WebVTT file.") }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...limit).contains(Int(info.st_size)),
              let data = try handle.read(upToCount: limit + 1), data.count == info.st_size
        else { throw Failure("Choose a non-empty subtitle file up to 8 MB.") }
        let encoding: String.Encoding = data.starts(with: [255,254]) || data.starts(with: [254,255]) ? .utf16 : .utf8
        guard let text = String(data: data, encoding: encoding), !text.contains("\0") else {
            throw Failure("Use UTF-8 or UTF-16 with a byte order mark.")
        }
        return try parse(text, format: format)
    }

    static func parse(_ text: String, format: Format) throws -> [NLEMark] {
        var body = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if body.first == "\u{feff}" { body.removeFirst() }
        let blocks = body.split(separator: "\n", omittingEmptySubsequences: false)
            .split { $0.trimmingCharacters(in: .whitespaces).isEmpty }
        var cues = [NLEMark]()
        for (i, block) in blocks.enumerated() {
            try Task.checkCancellation()
            let lines = Array(block)
            let first = lines[0].split(whereSeparator: \.isWhitespace).first
            if format == .vtt {
                if i == 0 {
                    guard first == "WEBVTT", !lines.contains(where: { $0.contains("-->") }) else {
                        throw Failure("WebVTT needs a WEBVTT header and a blank line before the first cue.")
                    }
                    continue
                }
                if ["NOTE", "REGION", "STYLE"].contains(first) { continue }
            }
            let row = lines[0].contains("-->") ? 0 : 1
            let invalid = Failure("Invalid timecode in block \(i+1). Use HH:MM:SS.mmm and an end after the start.")
            guard row < lines.count, !lines.dropFirst(row + 1).contains(where: { $0.contains("-->") }) else { throw invalid }
            let times = lines[row].components(separatedBy: "-->")
            guard times.count == 2, let endCode = times[1].split(whereSeparator: \.isWhitespace).first,
                  let start = ticks(times[0], short: format == .vtt),
                  let end = ticks(String(endCode), short: format == .vtt), end > start else { throw invalid }
            let plain = lines.dropFirst(row + 1).joined(separator: "\n")
                .replacingOccurrences(of: #"(?i)</?(?:b|i|u|c|v|lang|ruby|rt|font)(?:[. ][^<>]*)?>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: "\u{a0}").replacingOccurrences(of: "&amp;", with: "&")
            cues.append(.init(anchor: .sequence, start: start, end: end, text: plain, subtitle: true))
            guard cues.count <= 10_000 else { throw Failure("The file contains over 10,000 cues.") }
        }
        guard !cues.isEmpty else { throw Failure("No timed cues were found.") }
        return cues
    }

    static func encode(_ marks: [NLEMark], format: Format) throws -> Data {
        let cues = marks.enumerated().filter { $0.element.subtitle == true }
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        guard !cues.isEmpty else { throw Failure("Add subtitles before exporting a sidecar.") }
        var result = format == .vtt ? "WEBVTT\n\n" : ""
        for (i, cue) in cues.enumerated() {
            try Task.checkCancellation()
            let text = cue.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            guard cue.anchor == .sequence, cue.start >= 0, milliseconds(cue.start) < milliseconds(cue.end),
                  !text.contains("\0"), !text.components(separatedBy: "\n").contains(where: {
                      $0.trimmingCharacters(in: .whitespaces).isEmpty
                  }) else { throw Failure("Check cue \(i+1). Each cue needs valid sequence times and non-empty lines.") }
            if format == .srt { result += "\(i+1)\n" }
            result += timestamp(cue.start, format: format) + " --> " + timestamp(cue.end, format: format) + "\n"
            result += text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;") + "\n\n"
            guard result.utf8.count <= limit else { throw Failure("Subtitle output would exceed 8 MB.") }
        }
        return Data(result.utf8)
    }

    static func export(_ cues: [NLEMark], format: Format, to url: URL) throws {
        let data = try encode(cues, format: format)
        let output = try MovieDestination(url, extension: format.rawValue)
        try data.write(to: output.temporary, options: .withoutOverwriting)
        guard try Data(contentsOf: output.temporary) == data else { throw MovieDestination.Failure.changed }
        _ = try input(output.temporary)
        try output.seal()
        try output.publish()
    }
}

/// Templates produce ordinary editable layers. No template reference is needed
/// to open a project or render it on another Mac.
extension SequenceText {
    enum Template: String, CaseIterable {
        case title = "Title", intro = "Intro", opening = "Opening Credits"
        case lower = "Lower Third", right = "Lower Third · Right"
        case chapter = "Chapter", location = "Location", quote = "Quotation"
        case slate = "Documentary · Slate", interview = "Documentary · Speaker"
        case bulletin = "News · Banner", live = "News · Live Bug"
        case headline = "Social · Headline", callout = "Social · Callout"
        case closing = "Closing Card", credits = "Rolling Credits", subtitle = "Subtitle"

        private var sample: String {
            switch self {
            case .title, .subtitle: rawValue
            case .slate: "PART ONE\nThe crossing"
            case .interview: "Name\nOccupation"
            case .bulletin: "BREAKING NEWS"
            case .live: "● LIVE"
            case .headline: "THE BEST\nMOMENTS"
            case .callout: "Watch next  →"
            case .intro: "FILM TITLE"
            case .opening: "A film by\nName"
            case .lower, .right: "Full Name\nRole"
            case .chapter: "CHAPTER 01\nThe beginning"
            case .location: "City, Country"
            case .quote: "“Quotation”\n— Author"
            case .closing: "Thank you for watching"
            case .credits: "Credits\n\nDirected by\nName\n\nCast\nName\n\nCrew\nName"
            }
        }

        func style(_ settings: NLESettings) -> NLETitle {
            let w = Double(settings.width), h = Double(settings.height)
            let unit = min(h, w * 0.8)
            var style = NLETitle(size: max(12, min(512, h * 0.06)))
            switch self {
            case .slate, .interview, .bulletin, .live, .headline, .callout:
                style.wrap = true
                style.transitionFraction = 0.13
                style.font = "AvenirNext-Bold"
                style.entrance = .lift
                style.exit = .fade
                switch self {
                case .slate:
                    style.font = "Georgia"
                    style.size = unit * 0.092
                    style.color = "#FFE1A8"
                    style.shadow = true
                    style.entrance = .wipe
                case .interview:
                    style.align = "left"
                    style.size = unit * 0.052
                    style.background = "#142938"
                    style.backgroundOpacity = 0.90
                    style.x = -w * 0.16
                    style.y = h * 0.27
                case .bulletin, .live:
                    style.size = unit * (self == .live ? 0.042 : 0.06)
                    style.background = self == .live ? "#BB1832" : "#143988"
                    style.backgroundOpacity = 0.98
                    style.x = self == .live ? w * 0.32 : 0
                    style.y = h * (self == .live ? -0.37 : 0.34)
                    style.entrance = self == .live ? .fade : .slide
                case .headline:
                    style.size = unit * 0.11
                    style.color = "#FFE866"
                    style.stroke = 2
                    style.shadow = true
                    style.entrance = .iris
                default:
                    style.size = unit * 0.058
                    style.color = "#142424"
                    style.background = "#82F2C2"
                    style.backgroundOpacity = 1
                    style.y = h * 0.28
                    style.entrance = .slide
                }
            case .title: break
            case .subtitle:
                style.y = h * 0.32
                style.backgroundOpacity = 0.75
            case .intro:
                style.font = "AvenirNext-Bold"
                style.size = unit * 0.115
                style.shadow = true
                style.animation = "fade"
            case .opening:
                style.font = "Georgia"
                style.size = unit * 0.065
                style.shadow = true
                style.animation = "fade"
            case .lower, .right:
                style.align = self == .lower ? "left" : "right"
                style.size = min(h * 0.053, w * 0.047)
                style.x = w * (self == .lower ? -0.22 : 0.22)
                style.y = h * 0.29
                style.backgroundOpacity = 0.76
                style.animation = "rise"
            case .chapter:
                style.font = "AvenirNext-Bold"
                style.size = unit * 0.072
                style.backgroundOpacity = 0.8
                style.animation = "rise"
            case .location:
                style.font = "Menlo"
                style.size = min(h * 0.042, w * 0.04)
                style.x = -w * 0.22
                style.y = -h * 0.35
                style.backgroundOpacity = 0.75
                style.animation = "fade"
            case .quote:
                style.font = "Georgia-Italic"
                style.size = unit * 0.065
                style.backgroundOpacity = 0.65
                style.animation = "fade"
            case .closing:
                style.font = "Georgia"
                style.size = unit * 0.055
                style.shadow = true
                style.animation = "fade"
            case .credits:
                style.size = unit * 0.048
                style.shadow = true
                style.animation = "roll"
            }
            // The Cinema set shares a graphite background, warm titles and
            // paired transitions. Basic Title and Subtitle keep legacy defaults.
            if self != .subtitle && self != .title && style.entrance == nil {
                style.wrap = true
                style.color = "#FFF8EA"
                style.background = "#10151C"
                style.transitionFraction = 0.18
                if self != .credits { style.animation = "none" }
                switch self {
                case .lower, .right, .location:
                    style.x = (self == .right ? 1 : -1) * w * 0.14
                    style.y = (self == .location ? -1 : 1) * h * 0.255
                    style.entrance = .slide
                    style.exit = .slide
                case .chapter:
                    style.color = "#F8BB3F"
                    style.entrance = .wipe
                    style.exit = .wipe
                case .quote, .closing:
                    style.entrance = .lift
                    style.exit = .fade
                case .intro:
                    style.entrance = .iris
                    style.exit = .fade
                default:
                    style.entrance = .fade
                    style.exit = .fade
                }
            }
            style.size = max(6, min(512, style.size))
            return style
        }

        func cue(at playhead: Int64, duration: Int64, settings: NLESettings) -> NLEMark? {
            guard duration > 0 else { return nil }
            let start = min(max(0, playhead), duration - 1)
            let seconds: Int64 = self == .credits ? 10 : self == .intro || self == .quote ? 5 : 3
            let end = start + min(seconds * NLETime.scale, duration - start)
            guard self != .subtitle || milliseconds(start) != milliseconds(end) else { return nil }
            return NLEMark(anchor: .sequence, start: start, end: end, text: sample,
                           isTitle: self != .subtitle, subtitle: self == .subtitle, title: style(settings))
        }

        func restyle(_ mark: NLEMark, settings: NLESettings) -> NLEMark {
            var updated = mark
            var next = style(settings)
            next.graphic = mark.title?.graphic
            next.keys = mark.title?.keys
            next.scale = mark.title?.scale
            next.opacity = mark.title?.opacity
            updated.title = next
            return updated
        }
    }
}
