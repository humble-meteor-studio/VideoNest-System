// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension SequenceOTIO {
    private typealias Object77 = [String:Any]

    static func read(_ bytes: Data) throws -> SequenceExchange.Draft {
        typealias Problem = SequenceExchange.Issue
        let invalid = Problem("Use an OTIO timeline with a single stack of video and audio tracks, gaps and normal-speed external clips.")
        guard let root = try JSONSerialization.jsonObject(with: bytes) as? Object77,
              root["OTIO_SCHEMA"] as? String == "Timeline.1",
              let stack = root["tracks"] as? Object77, stack["OTIO_SCHEMA"] as? String == "Stack.1",
              let rows = stack["children"] as? [Object77], rows.count <= 128 else { throw invalid }
        func metadata(_ object: Object77) -> Object77 {
            (object["metadata"] as? Object77)?["VideoNest"] as? Object77 ?? [:]
        }
        let first = rows.lazy.compactMap { ($0["children"] as? [Object77])?.first?["source_range"] as? Object77 }.first
        guard let origin = (root["global_start_time"] as? Object77) ?? (first?["duration"] as? Object77),
              let rate = origin["rate"] as? Double else { throw Problem("Include an OTIO sequence rate or first cut duration.") }
        let fields = metadata(root)
        let settings = try SequenceExchange.settings(rate, width: fields["width"] as? Int ?? 1920, height: fields["height"] as? Int ?? 1080)
        var result = SequenceExchange.Draft(sequence: .init(name: root["name"] as? String ?? "Imported Timeline", settings: settings, tracks: []))
        func time(_ value: Any?) throws -> Int64 {
            guard let t = value as? Object77, t["OTIO_SCHEMA"] as? String == "RationalTime.1",
                  let count = t["value"] as? Double, count >= 0,
                  let rate = t["rate"] as? Double, rate > 0 else { throw invalid }
            let ticks = count * Double(NLETime.scale) / rate
            guard let n = Int64(exactly: ticks.rounded()), (0...SequenceExchange.day).contains(n),
                  abs(ticks - Double(n)) < 0.01 else { throw Problem("Time values must fit Studio's clock without rounding edits.") }
            return n
        }
        func span(_ value: Any?) throws -> (Int64,Int64) {
            guard let range = value as? Object77, range["OTIO_SCHEMA"] as? String == "TimeRange.1" else { throw invalid }
            let start = try time(range["start_time"]), length = try time(range["duration"])
            guard length > 0 else { throw invalid }
            return (start,length)
        }
        func check(_ item: Object77, track: Bool = false) throws {
            if item["source_range"] is Object77 && item["children"] != nil { throw invalid }
            if let effects = item["effects"] as? [Any], !effects.isEmpty { throw Problem("Render OTIO effects and time warps before import.") }
            if (item["markers"] as? [Any])?.isEmpty == false { result.warnings.insert("Markers are omitted.") }
            if !track && item["enabled"] as? Bool == false { throw Problem("Enable individual clips or replace disabled clips with gaps.") }
        }
        try check(stack)
        if let t = root["global_start_time"] as? Object77, try time(t) != 0 { result.warnings.insert("Timecode starts at zero in Studio.") }
        var longest: Int64 = 0
        var links = [UUID:UUID]()
        for (index,row) in rows.enumerated() {
            try Task.checkCancellation()
            try check(row, track: true)
            guard row["OTIO_SCHEMA"] as? String == "Track.1", let kind = row["kind"] as? String,
                  kind == "Audio" || kind == "Video", let list = row["children"] as? [Object77] else { throw invalid }
            var track = NLETrack(name: row["name"] as? String ?? "Track \(index+1)", kind: kind == "Audio" ? .audio : .video)
            if row["enabled"] as? Bool == false {
                if kind == "Audio" { track.muted = true } else { track.hidden = true }
            }
            result.sequence.tracks.append(track)
            var cursor: Int64 = 0
            for item in list {
                try check(item)
                let (start,length) = try span(item["source_range"])
                guard cursor <= SequenceExchange.day - length else { throw invalid }
                defer { cursor += length }
                if item["OTIO_SCHEMA"] as? String == "Gap.1" { continue }
                let media: Object77
                switch item["OTIO_SCHEMA"] as? String {
                case "Clip.1":
                    guard let ref = item["media_reference"] as? Object77 else { throw invalid }
                    media = ref
                case "Clip.2":
                    guard let key = item["active_media_reference_key"] as? String,
                          let refs = item["media_references"] as? [String:Object77], let ref = refs[key] else { throw invalid }
                    if refs.count > 1 { result.warnings.insert("Only active media references are imported.") }
                    media = ref
                default: throw invalid
                }
                guard media["OTIO_SCHEMA"] as? String == "ExternalReference.1", let path = media["target_url"] as? String else { throw invalid }
                var offset = start
                if let range = media["available_range"] as? Object77 {
                    let (origin,available) = try span(range)
                    guard start >= origin, start - origin <= available - length else { throw invalid }
                    offset -= origin
                }
                let data = metadata(item)
                var link: UUID?
                if let id = (data["linkID"] as? String).flatMap(UUID.init(uuidString:)) {
                    link = links[id] ?? UUID()
                    links[id] = link
                }
                let role = (data["role"] as? String).flatMap(NLEAudioSettings.Role.init(rawValue:)) ?? .normal
                try result.add(SequenceExchange.local(path), name: data["unnamed"] as? String == "1" ? "" : item["name"] as? String ?? "", start: cursor,
                               sourceIn: offset, duration: length, row: index, role: role, link: link, split: data["split"] as? String == "1")
            }
            longest = max(longest, cursor)
        }
        guard longest == result.sequence.duration else { throw Problem("Remove trailing empty space after the last clip before import.") }
        return result
    }
}
