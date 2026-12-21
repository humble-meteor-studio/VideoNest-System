// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// OpenTimelineIO cut list. No effect approximations or flattened video.
enum SequenceOTIO {
    private typealias Object = [String: Any]
    enum Issue: LocalizedError {
        case timing, source, empty
        var errorDescription: String? {
            switch self {
            case .timing: "OTIO needs normal speed cuts without freezes, audio offsets or alternate channels. Duplicate the sequence and simplify those clips first."
            case .source: "Check source references before exporting the timeline."
            case .empty: "Add clips before exporting the timeline."
            }
        }
    }

    static func data(_ project: NLEProject, sequenceID: UUID) throws -> Data {
        try project.validate()
        guard let seq = project.sequences.first(where: { $0.id == sequenceID }),
              let frame = seq.settings.frameDuration, seq.duration > 0 else { throw Issue.empty }
        let sources = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        let fps = Double(NLETime.scale) / Double(frame)
        func time(_ ticks: Int64) -> Object {
            ["OTIO_SCHEMA": "RationalTime.1", "rate": fps, "value": Double(ticks) / Double(frame)]
        }
        func range(_ start: Int64, _ length: Int64) -> Object {
            ["OTIO_SCHEMA": "TimeRange.1", "start_time": time(start), "duration": time(length)]
        }
        func item(_ schema: String, _ name: String, _ span: Object? = nil) -> Object {
            ["OTIO_SCHEMA": schema, "name": name, "metadata": Object(),
             "source_range": span as Any? ?? NSNull(), "effects": [Object](), "markers": [Object](), "enabled": true]
        }
        var tracks = [Object]()
        let solo = seq.tracks.contains { $0.kind == .audio && $0.solo == true }
        for track in seq.tracks {
            var children = [Object]()
            var cursor: Int64 = 0
            for clip in track.clips.sorted(by: { $0.start < $1.start }) {
                try Task.checkCancellation()
                guard let source = sources[clip.sourceID], source.url.isFileURL else { throw Issue.source }
                guard clip.sourceOut - clip.sourceIn == clip.duration, clip.start >= cursor,
                      clip.frozenAt == nil, clip.reverse != true, (clip.ramp ?? 0) == 0,
                      (clip.audioIndex ?? 0) == 0, (clip.audio?.offset ?? 0) == 0 else { throw Issue.timing }
                if clip.start > cursor { children.append(item("Gap.1", "", range(0, clip.start - cursor))) }
                let filename = source.url.lastPathComponent
                let media: Object = ["OTIO_SCHEMA": "ExternalReference.1", "name": filename,
                     "available_range": range(0,source.duration), "target_url": source.url.absoluteString,
                     "metadata": Object()]
                var entry = item("Clip.2", clip.name.isEmpty ? filename : clip.name, range(clip.sourceIn, clip.duration))
                entry["active_media_reference_key"] = "DEFAULT_MEDIA"
                entry["media_references"] = ["DEFAULT_MEDIA": media]
                var fields = ["clipID": clip.id.uuidString]
                if clip.name.isEmpty { fields["unnamed"] = "1" }
                fields["linkID"] = clip.linkID?.uuidString
                fields["role"] = clip.audio?.role.rawValue
                if clip.splitLink == true { fields["split"] = "1" }
                entry["metadata"] = ["VideoNest": fields]
                children.append(entry)
                cursor = clip.end
            }
            if cursor < seq.duration { children.append(item("Gap.1", "", range(0,seq.duration - cursor))) }
            var row = item("Track.1", track.name)
            row["kind"] = track.kind == .video ? "Video" : "Audio"
            row["enabled"] = track.kind == .video ? track.hidden != true :
                (track.muted != true && (!solo || track.solo == true))
            row["children"] = children
            tracks.append(row)
        }
        var stack = item("Stack.1", "tracks")
        stack["children"] = tracks
        let timeline: Object = ["OTIO_SCHEMA": "Timeline.1", "name": seq.name,
            "metadata": ["VideoNest": ["width": seq.settings.width, "height": seq.settings.height]], "global_start_time": time(0), "tracks": stack]
        return try JSONSerialization.data(withJSONObject: timeline, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
