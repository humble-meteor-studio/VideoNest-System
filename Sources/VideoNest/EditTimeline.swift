// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// All edits refer to the original files. The out boundary is exclusive.
struct EditRange: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let start: Double
    let end: Double
}

struct EditTimeline: Equatable, Sendable, Codable {
    var ranges: [EditRange] = []
    var canMark: Bool {
        ranges.count < 100 && !ranges.contains { $0.start == start && $0.end == end }
    }
    var sequence: [Clip] { ranges.flatMap { range($0.start, $0.end) } }

    // Splitting or appending leaves every marked frame at its old position.
    func retainsPositions(of old: EditTimeline) -> Bool {
        var offset = 0.0
        for clip in old.clips {
            let limit = offset + (clip.endSeconds - clip.startSeconds)
            var cursor = clip.startSeconds
            for part in range(offset, limit) {
                guard part.url == clip.url, part.stamp == clip.stamp,
                      abs(part.startSeconds - cursor) < 0.000001 else { return false }
                cursor = part.endSeconds
            }
            guard abs(cursor - clip.endSeconds) < 0.000001 else { return false }
            offset = limit
        }
        return true
    }

    typealias Clip = ClipExport.Segment
    // Merge only contiguous pieces of the very same source revision.
    // This is a preview comparison, never a rewrite of the saved/exported clips.
    var playbackSpans: [Clip] {
        var spans = [Clip]()
        for clip in clips {
            if let last = spans.last, last.url == clip.url, last.stamp == clip.stamp,
               last.endSeconds == clip.startSeconds {
                spans[spans.count - 1] = Clip(url: clip.url, stamp: clip.stamp,
                    startSeconds: last.startSeconds, endSeconds: clip.endSeconds)
            } else {
                spans.append(clip)
            }
        }
        return spans
    }
    var clips: [Clip]
    var settings = ClipExport.Settings()
    var start: Double = 0
    var end: Double
    var time: Double
    var duration: Double { clips.reduce(0) { $0 + ($1.endSeconds - $1.startSeconds) } }
    var selected: Bool { start > 0 || end < duration - 0.000001 }

    init(_ clip: Clip, at position: Double) {
        clips = [clip]
        end = clip.endSeconds - clip.startSeconds
        time = min(max(position, 0), end)
    }

    func range(_ lo: Double, _ hi: Double) -> [Clip] {
        var offset = 0.0
        return clips.compactMap { clip in
            let length = clip.endSeconds - clip.startSeconds
            defer { offset += length }
            let a = max(0, lo - offset)
            let b = min(length, hi - offset)
            guard b - a > 0.000001 else { return nil }
            return Clip(url: clip.url, stamp: clip.stamp, startSeconds: clip.startSeconds + a,
                        endSeconds: min(clip.endSeconds, clip.startSeconds + b))
        }
    }

    mutating func replace(_ value: [Clip], at position: Double) {
        guard !value.isEmpty else { return }
        clips = value
        start = 0
        end = duration
        time = min(max(position, 0), end)
    }
    mutating func trim() { replace(range(start, end), at: 0) }
    mutating func cut() { replace(range(0, start) + range(end, duration), at: start) }
    mutating func split() { replace(range(0, time) + range(time, duration), at: time) }

    @concurrent static func source(_ url: URL, preparedURL: URL? = nil) async throws -> Clip {
        let assetURL = preparedURL ?? url
        guard ["mov","mp4","m4v"].contains(assetURL.pathExtension.lowercased()),
              let stamp = CacheStamp(url) else { throw ClipExport.Failure.unsupported }
        let asset = ClipExport.localAsset(assetURL)
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0, CacheStamp(url) == stamp,
              try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw ClipExport.Failure.unsupported }
        return Clip(url: url, stamp: stamp, startSeconds: 0, endSeconds: seconds)
    }
}

struct EditHistory {
    private(set) var back: [EditTimeline] = []
    private(set) var forward: [EditTimeline] = []
    mutating func record(_ state: EditTimeline) {
        back.append(state)
        if back.count > 80 { back.removeFirst() }
        forward.removeAll()
    }
    mutating func restore(_ current: EditTimeline, redo: Bool) -> EditTimeline? {
        if redo {
            guard let next = forward.popLast() else { return nil }
            back.append(current)
            return next
        }
        guard let last = back.popLast() else { return nil }
        forward.append(current)
        return last
    }
}
