// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// FCPXML 1.10. A single gap is the spine. Native tracks connect to it so a cut
/// on one row can cross any number of cuts on another without a timing split.
enum SequenceFCPXML {
    typealias Issue = SequenceExchange.Issue
    private static let layoutKey = "com.humblemeteor.videonest.layout"
    private struct Lane: Codable {
        var number: Int
        var name: String
        var hidden: Bool
    }

    private static func xml(_ value: String) throws -> String {
        guard value.unicodeScalars.allSatisfy({ $0.value >= 32 && ![65534,65535].contains($0.value) || [9,10,13].contains($0.value) })
        else { throw Issue("Remove control characters from clip, track and sequence names.") }
        return value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\n", with: "&#10;").replacingOccurrences(of: "\r", with: "&#13;")
            .replacingOccurrences(of: "\t", with: "&#9;")
    }

    static func data(_ project: NLEProject, sequence: NLESequence) throws -> Data {
        let settings = sequence.settings
        guard let frame = settings.frameDuration else { throw Issue("Invalid frame rate.") }
        func sec(_ time: Int64) -> String {
            var a = time, b = NLETime.scale
            while b > 0 { (a,b) = (b,a % b) }
            return a == NLETime.scale ? "\(time/a)s" : "\(time/a)/\(NLETime.scale/a)s"
        }
        let audio = Set(sequence.tracks.filter { $0.kind == .audio }.flatMap { $0.clips.map(\.sourceID) })
        let video = Set(sequence.tracks.filter { $0.kind == .video }.flatMap { $0.clips.map(\.sourceID) })
        var output = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE fcpxml>
        <fcpxml version="1.10"><resources>
        <format id="r1" frameDuration="\(sec(frame))" width="\(settings.width)" height="\(settings.height)"/>

        """
        var refs = [UUID:String]()
        for (index,source) in project.sources.enumerated() {
            let ref = "r\(index+2)"
            refs[source.id] = ref
            let picture = video.contains(source.id) ? " hasVideo=\"1\"" : ""
            let sound = audio.contains(source.id) ? " hasAudio=\"1\"" : ""
            output += """
            <asset id="\(ref)" name="\(try xml(source.url.lastPathComponent))" start="0s" duration="\(sec(source.duration))"\(picture)\(sound)>
            <media-rep kind="original-media" src="\(try xml(source.url.absoluteString))"/></asset>

            """
        }
        let span = sec(sequence.duration)
        output += """
        </resources><project name="\(try xml(sequence.name))">
        <sequence format="r1" duration="\(span)" tcStart="0s" tcFormat="NDF">
        <spine><gap name="VideoNest" offset="0s" start="0s" duration="\(span)">

        """
        var lanes = [Lane]()
        var v = 0, a = 0
        let solo = sequence.tracks.contains { $0.kind == .audio && $0.solo == true }
        for row in sequence.tracks {
            try Task.checkCancellation()
            let picture = row.kind == .video
            if picture { v += 1 } else { a -= 1 }
            let number = picture ? v : a
            let hidden = picture ? row.hidden == true : (row.muted == true || (solo && row.solo != true))
            lanes.append(Lane(number: number, name: row.name, hidden: hidden))
            for clip in row.clips.sorted(by: { $0.start < $1.start }) {
                guard let ref = refs[clip.sourceID] else { throw SequenceOTIO.Issue.source }
                let role = clip.audio?.role == .music ? "music" : clip.audio?.role == .voice ? "dialogue" : "effects"
                let stream = picture ? "srcEnable=\"video\"" : "srcEnable=\"audio\" audioRole=\"\(role)\""
                output += """
                <asset-clip ref="\(ref)" name="\(try xml(clip.name))" lane="\(number)" offset="\(sec(clip.start))" start="\(sec(clip.sourceIn))" duration="\(sec(clip.duration))" enabled="\(hidden ? 0 : 1)" \(stream)/>

                """
                guard output.utf8.count <= SequenceExchange.limit else { throw Issue("The exchange file exceeds 32 MiB.") }
            }
        }
        let layout = try JSONEncoder().encode(lanes).base64EncodedString()
        output += "</gap></spine><metadata><md key=\"\(layoutKey)\" value=\"\(layout)\"/></metadata></sequence></project></fcpxml>\n"
        return Data(output.utf8)
    }

    private final class Node {
        let tag: String
        let a: [String:String]
        var children = [Node]()
        init(_ tag: String, _ a: [String:String] = [:]) { self.tag = tag; self.a = a }
        func only(_ tag: String) throws -> Node {
            let list = children.filter { $0.tag == tag }
            guard list.count == 1 else { throw Issue("Choose an FCPXML file with one \(tag) element.") }
            return list[0]
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var stack = [Node("document")]
        var remaining = 55_000
        var failed = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes attrs: [String:String] = [:]) {
            guard stack.count < 24, remaining > 0, attrs.count <= 64 else {
                failed = true
                parser.abortParsing()
                return
            }
            remaining -= 1
            let child = Node(name, attrs)
            stack.last?.children.append(child)
            stack.append(child)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }

        func parse(_ data: Data) throws -> Node {
            // Accept only UTF-8. Strip the inert standard FCPXML doctype; reject all
            // remaining declarations, including internal entities, before parsing.
            guard var text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else { throw Issue("Use UTF-8 FCPXML.") }
            if text.first == "\u{FEFF}" { text.removeFirst() }
            if text.hasPrefix("<?xml "), let end = text.range(of: "?>") { text.removeSubrange(..<end.upperBound) }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let header = "<!DOCTYPE fcpxml>"
            if text.hasPrefix(header) { text.removeFirst(header.count) }
            guard !text.contains("<!"), !text.contains("<?") else { throw Issue("Remove XML declarations, entities and comments from the timeline.") }
            let parser = XMLParser(data: Data(text.utf8))
            parser.delegate = self
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse(), parser.parserError == nil, !failed, stack.count == 1 else { throw Issue("Invalid or oversized FCPXML structure.") }
            return try stack[0].only("fcpxml")
        }
    }

    private static func ticks(_ text: String?) throws -> Int64 {
        let bad = Issue("Use exact FCPXML seconds or fractions within 24 hours.")
        guard let text, text.count <= 40, text.hasSuffix("s") else { throw bad }
        let pair = text.dropLast().split(separator: "/", omittingEmptySubsequences: false)
        guard pair.count == 1 || pair.count == 2, let n = Int64(pair[0]), n >= 0,
              let d = Int32(pair.count == 1 ? "1" : pair[1]), d > 0 else { throw bad }
        let t = Int128(n) * Int128(NLETime.scale)
        guard t % Int128(d) == 0, let value = Int64(exactly: t / Int128(d)),
              value <= SequenceExchange.day else { throw bad }
        return value
    }

    private struct Key: Hashable {
        var video: Bool
        var lane: Int
    }
    private struct Asset {
        let url: URL
        let start: Int64
        let duration: Int64?
        let video: Bool
        let audio: Bool
    }

    static func read(_ bytes: Data) throws -> SequenceExchange.Draft {
        let root = try Reader().parse(bytes)
        let unsupported = Issue("Use FCPXML 1.9–1.10 with one project, a spine of gaps or asset clips and one level of connected asset clips. Flatten nested edits, retiming, transitions and split audio first.")
        guard ["1.9","1.10"].contains(root.a["version"]) else { throw unsupported }
        let resources = try root.only("resources")
        let folder = root.children.contains { $0.tag == "library" } ? try root.only("library") : root
        let event = folder.children.contains { $0.tag == "event" } ? try folder.only("event") : folder
        let project = try event.only("project")
        let sequence = try project.only("sequence")
        let spine = try sequence.only("spine")
        let base = try ticks(sequence.a["tcStart"] ?? "0s")
        guard let formatID = sequence.a["format"], let format = resources.children.first(where: { $0.tag == "format" && $0.a["id"] == formatID }),
              let width = Int(format.a["width"] ?? ""), let height = Int(format.a["height"] ?? "") else { throw unsupported }
        let frame = try ticks(format.a["frameDuration"])
        let settings = try SequenceExchange.settings(Double(NLETime.scale) / Double(frame), width: width, height: height)
        guard frame == settings.frameDuration else { throw unsupported }
        var result = SequenceExchange.Draft(sequence: .init(name: project.a["name"] ?? "Imported Timeline", settings: settings, tracks: []))
        if base != 0 { result.warnings.insert("Absolute timecode becomes a zero-based sequence.") }
        var assets = [String:Asset]()
        var ids = Set<String>()
        for item in resources.children {
            guard let id = item.a["id"], ids.insert(id).inserted else { throw unsupported }
            guard item.tag == "asset" else { continue }
            let originals = item.children.filter { $0.tag == "media-rep" && ($0.a["kind"] ?? "original-media") == "original-media" }
            guard originals.count == 1, let src = originals[0].a["src"] else { throw unsupported }
            assets[id] = try Asset(url: SequenceExchange.local(src), start: ticks(item.a["start"] ?? "0s"),
                                   duration: item.a["duration"].map { try ticks($0) },
                                   video: item.a["hasVideo"] == "1", audio: item.a["hasAudio"] == "1")
        }
        var rows = [Key:Int]()
        let layout = sequence.children.first(where: { $0.tag == "metadata" })?.children.first(where: { $0.a["key"] == layoutKey })?.a["value"]
        if let layout {
            guard layout.utf8.count <= 1_000_000, let json = Data(base64Encoded: layout),
                  let names = try? JSONDecoder().decode([Lane].self, from: json), names.count <= 128 else { throw unsupported }
            for name in names {
                guard (-128...128).contains(name.number), name.number != 0 else { throw unsupported }
                let key = Key(video: name.number > 0, lane: name.number)
                guard rows[key] == nil else { throw unsupported }
                rows[key] = result.sequence.tracks.count
                var track = NLETrack(name: name.name, kind: key.video ? .video : .audio)
                if name.hidden {
                    if key.video { track.hidden = true } else { track.muted = true }
                }
                result.sequence.tracks.append(track)
            }
        }

        func add(_ node: Node, at position: Int64, length: Int64, lane: Int, origin: Int64) throws {
            guard let ref = node.a["ref"], let asset = assets[ref], origin >= asset.start,
                  node.a["audioStart"] == nil, node.a["audioDuration"] == nil else { throw unsupported }
            let offset = origin - asset.start
            if let d = asset.duration, offset + length > d { throw unsupported }
            let use = node.a["srcEnable"] ?? "all"
            let picture = use == "video" || (use == "all" && asset.video)
            let sound = use == "audio" || (use == "all" && asset.audio)
            guard picture || sound else { throw unsupported }
            let link = picture && sound ? UUID() : nil
            let role = node.a["audioRole"]?.split(separator: ".").first
            if sound, let role, !["music","dialogue","effects"].contains(role) { result.warnings.insert("Unknown audio roles become normal sound.") }
            for video in [true,false] where video ? picture : sound {
                let key = Key(video: video, lane: lane)
                let hidden = node.a["enabled"] == "0"
                if rows[key] == nil {
                    guard rows.count < 128 else { throw unsupported }
                    rows[key] = result.sequence.tracks.count
                    var track = NLETrack(name: "\(video ? "Video" : "Audio") · lane \(lane)", kind: video ? .video : .audio)
                    if hidden {
                        if video { track.hidden = true } else { track.muted = true }
                    }
                    result.sequence.tracks.append(track)
                }
                guard let row = rows[key], (video ? result.sequence.tracks[row].hidden : result.sequence.tracks[row].muted) ?? false == hidden
                else { throw Issue("A lane mixes enabled and disabled clips. Separate them before importing.") }
                try result.add(asset.url, name: node.a["name"] ?? "", start: position, sourceIn: offset, duration: length,
                               row: row, role: !video && role == "dialogue" ? .voice : !video && role == "music" ? .music : .normal, link: link)
            }
        }

        var cursor: Int64 = 0
        func parse(_ node: Node, parentOffset: Int64? = nil, parentStart: Int64 = 0) throws {
            let lane = Int(node.a["lane"] ?? "0")
            guard let lane, (-128...128).contains(lane), parentOffset == nil ? lane == 0 : lane != 0,
                  node.tag == "asset-clip" || (node.tag == "gap" && parentOffset == nil && node.a["enabled"] != "0")
            else { throw unsupported }
            let start = try ticks(node.a["start"] ?? "0s"), length = try ticks(node.a["duration"])
            let position: Int64
            if let parentOffset {
                position = try parentOffset + ticks(node.a["offset"]) - parentStart
            } else {
                position = try node.a["offset"].map { try ticks($0) - base } ?? cursor
                guard position >= cursor else { throw unsupported }
                cursor = position + length
            }
            guard length > 0, position >= 0, position + length <= SequenceExchange.day else { throw unsupported }
            if node.tag == "asset-clip" { try add(node, at: position, length: length, lane: lane, origin: start) }
            for child in node.children {
                switch child.tag {
                case "asset-clip" where parentOffset == nil:
                    guard node.a["enabled"] != "0" else { throw unsupported }
                    try parse(child, parentOffset: position, parentStart: start)
                case "note","metadata","marker","keyword","rating","chapter-marker","filter-video","filter-audio","adjust-volume","adjust-transform","adjust-crop","adjust-blend","adjust-colorConform":
                    result.warnings.insert("Source notes, markers, effects and level adjustments are omitted.")
                default: throw unsupported
                }
            }
        }
        for node in spine.children { try Task.checkCancellation(); try parse(node) }
        let expected = try sequence.a["duration"].map { try ticks($0) } ?? cursor
        guard result.sequence.duration == expected, cursor <= expected else { throw Issue("Remove trailing blank space and check sequence duration.") }
        if layout == nil {
            let keys = rows.keys.sorted { $0.video != $1.video ? $0.video : ($0.video ? $0.lane < $1.lane : $0.lane > $1.lane) }
            result.sequence.tracks = keys.compactMap { rows[$0].map { result.sequence.tracks[$0] } }
        }
        return result
    }
}
