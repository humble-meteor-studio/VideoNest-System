// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// Timeline boundaries are half-open. Walk *presentation* samples on the
/// appropriate side of each join, respecting each source's edit list.
@MainActor struct EditSampleClock {
    let tracks: [URL: AVAssetTrack]
    let mappings: [URL: [CMTimeMapping]]
    private let epsilon = 0.000001 // half a 600 kHz seek tick, rounded up

    func adjacent(_ t: EditTimeline, to position: Double, forward: Bool) -> Double? {
        var offset = 0.0
        for clip in t.clips {
            let end = offset + (clip.endSeconds - clip.startSeconds)
            defer { offset = end }
            guard forward ? position < end - epsilon : position > offset + epsilon && position <= end + epsilon
            else { continue }
            guard let track = tracks[clip.url] else { return nil }
            let source = min(clip.endSeconds, max(clip.startSeconds, position - offset + clip.startSeconds))
            guard let point = try? ClipExport.presentationTime(source) else { return nil }
            let mapping = mappings[clip.url]?.first {
                forward ? point >= $0.target.start && point < $0.target.end
                        : point > $0.target.start && point <= $0.target.end
            }
            let time = mapping.map { CMTimeMapTimeFromRangeToRange(point, fromRange: $0.target, toRange: $0.source) } ?? point
            guard let cursor = track.makeSampleCursor(presentationTimeStamp: time) else { return nil }
            let endpoint = forward ? end : offset
            let edge = mapping.map { forward ? $0.target.end.seconds : $0.target.start.seconds }
            let segmentEdge = edge.map { min(end, max(offset, offset + ($0 - clip.startSeconds))) } ?? endpoint
            // A cursor at a non-integral cut may initially indicate the preceding
            // sample. Avoid returning the current sample again after rounding.
            for _ in 0..<4 {
                let sample = cursor.presentationTimeStamp
                let mapped = mapping.map { CMTimeMapTimeFromRangeToRange(sample, fromRange: $0.source, toRange: $0.target) } ?? sample
                let target = offset + (mapped.seconds - clip.startSeconds)
                guard target.isFinite else { return nil }
                if forward && target > position + epsilon { return min(segmentEdge, target) }
                if !forward && target < position - epsilon { return max(segmentEdge, target) }
                let step: Int64 = forward ? 1 : -1
                if cursor.stepInPresentationOrder(byCount: step) != step { return segmentEdge }
            }
            return nil
        }
        return forward ? t.duration : 0
    }

    /// The start of the displayed sample. Preserve a clip boundary even when
    /// its source was cut mid-frame by explicit time entry.
    func frameStart(_ t: EditTimeline, at seconds: Double) -> Double? {
        if seconds <= 0 { return 0 }
        if seconds >= t.duration { return t.duration }
        guard let next = adjacent(t, to: seconds, forward: true) else { return nil }
        return adjacent(t, to: next, forward: false)
    }
}
