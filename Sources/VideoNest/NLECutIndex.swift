// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A snapshot for one picture track. A cut shared by two clips is one stop.
/// Audio can extend a sequence, but its own edit points never enter this index.
struct NLECutIndex {
    let trackID: UUID?
    let layer: Int?
    let times: [Int64]
    private(set) var incoming: [Int64: UUID] = [:]
    private(set) var outgoing: [Int64: UUID] = [:]

    init(_ sequence: NLESequence, selection: Set<UUID>, trackID requested: UUID?) {
        let video = sequence.tracks.filter { $0.kind == .video }
        let match = requested.flatMap { id in video.firstIndex { $0.id == id } }
        let index = match ?? video.firstIndex { track in
            !selection.isEmpty && track.clips.contains { selection.contains($0.id) }
        } ?? video.firstIndex { !$0.clips.isEmpty && $0.hidden != true } ?? video.indices.first
        trackID = index.map { video[$0].id }
        layer = index.map { $0 + 1 }
        guard let index else { times = []; return }
        let duration = sequence.duration
        var points = Set<Int64>()
        for clip in video[index].clips {
            if clip.start > 0 && clip.start < duration {
                points.insert(clip.start)
                if !video[index].locked { incoming[clip.start] = clip.id }
            }
            if clip.end > 0 && clip.end < duration {
                points.insert(clip.end)
                if !video[index].locked { outgoing[clip.end] = clip.id }
            }
        }
        times = points.sorted()
    }

    struct Cursor {
        let previous: Int64?
        let next: Int64?
        let passed: Int
    }

    /// The player publishes frequently. Never scan media or re-sort the timeline here.
    func cursor(at playhead: Int64) -> Cursor {
        var lower = 0, upper = times.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if times[middle] < playhead { lower = middle + 1 } else { upper = middle }
        }
        let passed = lower < times.count && times[lower] == playhead ? lower + 1 : lower
        return Cursor(previous: lower > 0 ? times[lower - 1] : nil,
                      next: passed < times.count ? times[passed] : nil, passed: passed)
    }
}
