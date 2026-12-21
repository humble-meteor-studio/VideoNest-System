// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum NLETool: Sendable {
    case ripple(delta: Int64), roll(delta: Int64), slip(delta: Int64), slide(delta: Int64)
    case rippleDelete, group, ungroup, link, unlink, restoreSync
    case transfer(to: UUID, at: Int64)
}

private func checkedTime(_ value: Int128) throws -> Int64 {
    guard let time = Int64(exactly: value), time >= 0 else { throw NLEProject.Failure.invalidEdit }
    return time
}

extension NLEClip {
    fileprivate func shifted(_ delta: Int64) throws -> Self {
        var copy = self
        copy.start = try checkedTime(Int128(start) + Int128(delta))
        return copy
    }

    /// The caller can extend either edge. A source handle must exist and
    /// retimed cuts must land on a representable source tick.
    func ranged(_ from: Int64, _ to: Int64) throws -> Self {
        if reverse == true || (ramp ?? 0) != 0 { return try speedSlice(from, to) }
        guard from >= 0, to > from else { throw NLEProject.Failure.invalidEdit }
        func map(_ time: Int64) throws -> Int64 {
            let ticks = Int128(time - start) * Int128(sourceOut - sourceIn)
            guard ticks.isMultiple(of: Int128(duration)) else { throw NLEProject.Failure.inexactCut(id) }
            return try checkedTime(Int128(sourceIn) + ticks / Int128(duration))
        }
        var copy = self
        copy.start = from
        try copy.rebaseAutomation(from: start)
        copy.duration = to - from
        copy.sourceIn = try map(from)
        if from > start { copy.transition = nil; copy.audioCrossfade = nil }
        copy.sourceOut = try map(to)
        return copy
    }

    var sourceOrigin: Int128 {
        Int128(start) - Int128(sourceIn) * Int128(duration) / Int128(sourceOut - sourceIn)
    }
}

extension NLESequence {
    func syncDelta(_ clip: NLEClip) -> Int64? {
        guard let id = clip.syncID, let offset = clip.syncOffset,
              let peer = tracks.lazy.flatMap(\.clips).first(where: { $0.syncID == id && $0.id != clip.id }),
              let peerOffset = peer.syncOffset else { return nil }
        return Int64(exactly: (clip.sourceOrigin - Int128(offset)) - (peer.sourceOrigin - Int128(peerOffset)))
    }
}

/// A plan is evaluated against one immutable sequence. Every occurrence has
/// one final destination. This avoids transient collisions during a roll or a
/// ripple and lets us validate links and locks before any project is committed.
private struct SequencePlan {
    struct Piece {
        var clip: NLEClip
        var offset: Int64 = 0 // Original local time represented by new local zero.
        var track: UUID? = nil
    }
    let input: NLESequence
    var replacement = [UUID: [Piece]]()
    var added = [UUID: NLEClip]()
    var overwritten = [UUID]()
    var moved = [UUID]()
    var rightLinks = [UUID: UUID]()

    mutating func shift(_ clip: NLEClip, by delta: Int64, track: UUID? = nil) throws {
        replacement[clip.id] = [Piece(clip: try clip.shifted(delta), track: track)]
        moved.append(clip.id)
    }

    mutating func trim(_ clip: NLEClip, _ from: Int64, _ to: Int64) throws {
        replacement[clip.id] = [Piece(clip: try clip.ranged(from, to), offset: from - clip.start)]
    }

    mutating func place(_ part: NLEClip, track: NLETrack, overwrite: Bool) throws {
        let start = part.start, end = part.end
        for clip in track.clips where clip.end > start {
            if overwrite && clip.start >= end { continue }
            if !overwrite && clip.start >= start {
                try shift(clip, by: part.duration)
                continue
            }
            var pieces = [Piece]()
            if clip.start < start { pieces.append(Piece(clip: try clip.ranged(clip.start, start))) }
            let boundary = overwrite ? end : start
            if clip.end > boundary {
                var right = try clip.ranged(boundary, clip.end)
                right.start = end
                if !pieces.isEmpty {
                    right.id = UUID()
                    if let id = clip.linkID {
                        let group = rightLinks[id] ?? UUID()
                        rightLinks[id] = group
                        right.linkID = group
                    }
                    right.syncID = nil
                    right.syncOffset = nil
                }
                pieces.append(Piece(clip: right, offset: boundary - clip.start))
            }
            replacement[clip.id] = pieces
            if overwrite { overwritten.append(clip.id) }
            else { moved.append(clip.id) }
        }
        added[track.id] = part
    }

    /// A silent insert still has to split or move an existing linked sound
    /// occurrence. Leave a gap there instead of silently losing synchronization.
    mutating func extendInsertion() throws {
        guard let part = added.values.first else { return }
        // Include non-target sync tracks in the same insertion plan. A
        // straddling clip is split around the new gap, never overwritten.
        for track in input.tracks where track.syncLocked == true && added[track.id] == nil {
            try place(part, track: track, overwrite: false)
            added[track.id] = nil
        }
        let missing = input.related(Set(replacement.keys)).subtracting(replacement.keys)
        guard !missing.isEmpty else { return }
        for var track in input.tracks where added[track.id] == nil {
            track.clips = track.clips.filter { missing.contains($0.id) }
            if track.clips.isEmpty { continue }
            try place(part, track: track, overwrite: false)
            added[track.id] = nil
        }
    }

    mutating func extendRipple(by delta: Int64, after cut: Int64) throws {
        // Never discard an independent recording under a ripple delete.
        // If the affected range is occupied, require an explicit cut first.
        let protectedStart = try checkedTime(Int128(cut) + Int128(min(0, delta)))
        for track in input.tracks where track.syncLocked == true {
            for clip in track.clips where replacement[clip.id] == nil {
                if clip.start >= cut { try shift(clip, by: delta) }
                else if clip.end > protectedStart { throw NLEProject.Failure.collision(track.id) }
            }
        }
        let missing = input.related(Set(moved)).subtracting(replacement.keys)
        for clip in input.tracks.flatMap(\.clips) where missing.contains(clip.id) {
            try shift(clip, by: delta)
        }
    }

    func finish(_ project: NLEProject, _ index: Int) throws -> NLEPreview {
        var output = input
        let changedIDs = Set(replacement.keys)
        let related = input.related(changedIDs)
        var incoming = [UUID: [NLEClip]]()
        for (i, track) in input.tracks.enumerated() {
            if track.locked && (added[track.id] != nil || track.clips.contains(where: { related.contains($0.id) })) {
                throw NLEProject.Failure.locked(track.id)
            }
            var clips = [NLEClip]()
            for clip in track.clips {
                guard let pieces = replacement[clip.id] else { clips.append(clip); continue }
                for part in pieces {
                    if let id = part.track {
                        guard let dest = input.tracks.first(where: { $0.id == id }), dest.kind == track.kind
                        else { throw NLEProject.Failure.invalidEdit }
                        guard !dest.locked else { throw NLEProject.Failure.locked(id) }
                        incoming[id, default: []].append(part.clip)
                    } else { clips.append(part.clip) }
                }
            }
            if let clip = added[track.id] { clips.append(clip) }
            output.tracks[i].clips = clips
        }
        // Never silently split a group or change just one side of a link.
        guard changedIDs == related else { throw NLEProject.Failure.invalidEdit }
        for i in output.tracks.indices {
            let id = output.tracks[i].id
            output.tracks[i].clips += incoming[id] ?? []
            output.tracks[i].clips.sort { $0.start < $1.start }
        }
        var marks = [NLEMark](), lost = [NLEMark](), changed = [NLEMark]()
        for mark in input.marks {
            guard case .clip(let key) = mark.anchor, let pieces = replacement[key] else {
                marks.append(mark)
                continue
            }
            var fragments = [NLEMark]()
            for part in pieces {
                let lo = max(mark.start, part.offset)
                let hi = min(mark.end, Int64(clamping: Int128(part.offset) + Int128(part.clip.duration)))
                guard lo < hi else { continue }
                var fragment = mark
                if !fragments.isEmpty { fragment.id = UUID() }
                fragment.anchor = .clip(part.clip.id)
                fragment.start = lo - part.offset
                fragment.end = hi - part.offset
                fragments.append(fragment)
            }
            if fragments.isEmpty { lost.append(mark) }
            else if fragments != [mark] { changed.append(mark) }
            marks += fragments
        }
        output.marks = marks
        var result = project
        result.sequences[index] = output
        try result.validate()
        return NLEPreview(project: result, affectedClips: Array(changedIDs), changedMarks: changed,
                          removedMarks: lost, overwrittenClips: overwritten, movedClips: moved)
    }
}

extension NLEHistory {
    func previewPlacement(sequence: UUID, source: NLESource, sourceIn: Int64, sourceOut: Int64, at: Int64,
                          videoTrack: UUID?, audioTrack: UUID?, hasAudio: Bool, overwrite: Bool) throws -> NLEPreview {
        guard let index = project.sequences.firstIndex(where: { $0.id == sequence }),
              sourceIn >= 0, sourceIn < sourceOut, sourceOut <= source.duration,
              at >= 0, at <= Int64.max - (sourceOut - sourceIn),
              videoTrack == nil || source.audioOnly != true,
              audioTrack == nil || hasAudio && source.isStill != true,
              videoTrack != nil || audioTrack != nil else { throw NLEProject.Failure.invalidEdit }
        var copy = project
        if let prior = copy.sources.first(where: { $0.id == source.id }) {
            guard prior == source else { throw NLEProject.Failure.invalidEdit }
        } else { copy.sources.append(source) }
        let current = project.sequences[index]
        var plan = SequencePlan(input: current)
        let link = videoTrack != nil && audioTrack != nil ? UUID() : nil
        for (id, kind) in [(videoTrack, NLETrack.Kind.video), (audioTrack, .audio)] {
            guard let id else { continue }
            guard let track = current.tracks.first(where: { $0.id == id && $0.kind == kind })
            else { throw NLEProject.Failure.invalidEdit }
            guard !track.locked else { throw NLEProject.Failure.locked(id) }
            let part = NLEClip(sourceID: source.id, start: at, sourceIn: sourceIn, sourceOut: sourceOut, linkID: link)
            try plan.place(part, track: track, overwrite: overwrite)
        }
        if !overwrite { try plan.extendInsertion() }
        return try plan.finish(copy, index)
    }

    func previewTool(sequence: UUID, selection: Set<UUID>, _ tool: NLETool) throws -> NLEPreview {
        guard let index = project.sequences.firstIndex(where: { $0.id == sequence }),
              !selection.isEmpty else { throw NLEProject.Failure.invalidEdit }
        let seq = project.sequences[index]
        var plan = SequencePlan(input: seq)
        let chosen = seq.related(selection)
        let parts = seq.tracks.flatMap(\.clips).filter { chosen.contains($0.id) }
        guard parts.count == chosen.count, let first = parts.first else { throw NLEProject.Failure.invalidEdit }
        let linked = seq.related([first.id], includingGroups: false)
        switch tool {
        case .group, .ungroup, .link, .unlink:
            let group = UUID()
            guard parts.count > 1 else { throw NLEProject.Failure.invalidEdit }
            for var part in parts {
                switch tool {
                case .group: part.groupID = group
                case .ungroup: part.groupID = nil
                case .link:
                    guard parts.count == 2, part.linkID == nil, part.start == first.start,
                          part.duration == first.duration else { throw NLEProject.Failure.invalidEdit }
                    part.linkID = group
                    part.splitLink = nil
                    part.syncID = nil
                    part.syncOffset = nil
                case .unlink:
                    guard let prior = part.linkID, let bias = Int64(exactly: part.sourceOrigin)
                    else { throw NLEProject.Failure.invalidEdit }
                    part.syncID = prior
                    part.syncOffset = bias
                    part.linkID = nil
                    part.splitLink = nil
                default: break
                }
                plan.replacement[part.id] = [.init(clip: part)]
            }
        case .restoreSync:
            guard parts.count == 1, let delta = seq.syncDelta(first), delta != .min else { throw NLEProject.Failure.invalidEdit }
            try plan.shift(first, by: -delta)
        case .transfer(let track, let at):
            guard selection.count == 1, let id = selection.first, let target = parts.first(where: { $0.id == id }),
                  at >= 0 else { throw NLEProject.Failure.invalidEdit }
            for clip in parts {
                try plan.shift(clip, by: at - target.start, track: clip.id == id ? track : nil)
            }
        default:
            guard linked == chosen else { throw NLEProject.Failure.invalidEdit }
            for track in seq.tracks {
                guard let part = track.clips.first(where: { chosen.contains($0.id) }) else { continue }
                switch tool {
                case .ripple(let delta):
                    let end = try checkedTime(Int128(part.end) + Int128(delta))
                    try plan.trim(part, part.start, end)
                    for other in track.clips where other.start >= part.end { try plan.shift(other, by: delta) }
                case .rippleDelete:
                    plan.replacement[part.id] = []
                    plan.overwritten.append(part.id)
                    for other in track.clips where other.start >= part.end { try plan.shift(other, by: -first.duration) }
                case .roll(let delta):
                    guard let right = track.clips.first(where: { $0.start == part.end }) else { throw NLEProject.Failure.invalidEdit }
                    let cut = try checkedTime(Int128(part.end) + Int128(delta))
                    try plan.trim(part, part.start, cut)
                    try plan.trim(right, cut, right.end)
                case .slip(let delta):
                    let span = Int128(delta) * Int128(part.sourceOut - part.sourceIn)
                    guard span.isMultiple(of: Int128(part.duration)) else { throw NLEProject.Failure.inexactCut(part.id) }
                    let distance = span / Int128(part.duration)
                    var copy = part
                    copy.sourceIn = try checkedTime(Int128(part.sourceIn) + distance)
                    copy.sourceOut = try checkedTime(Int128(part.sourceOut) + distance)
                    plan.replacement[part.id] = [.init(clip: copy)]
                case .slide(let delta):
                    guard let left = track.clips.first(where: { $0.end == part.start }),
                          let right = track.clips.first(where: { $0.start == part.end })
                    else { throw NLEProject.Failure.invalidEdit }
                    let lo = try checkedTime(Int128(part.start) + Int128(delta))
                    let hi = try checkedTime(Int128(part.end) + Int128(delta))
                    try plan.trim(left, left.start, lo)
                    try plan.shift(part, by: delta)
                    try plan.trim(right, hi, right.end)
                default: throw NLEProject.Failure.invalidEdit
                }
            }
        }
        switch tool {
        case .ripple(let delta):
            try plan.extendRipple(by: delta, after: first.end)
        case .rippleDelete:
            // Ripple all rows by the picture interval for a staggered pair.
            try plan.extendRipple(by: -first.duration, after: first.end)
        default: break
        }
        do {
            return try plan.finish(project, index)
        } catch NLEProject.Failure.invalidClip(let id) {
            // Refine a rejected edit only after the plan checked links and locks.
            if case .ripple(let delta) = tool, delta > 0, chosen.contains(id),
               let proposed = plan.replacement[id]?.first?.clip,
               let source = project.sources.first(where: { $0.id == proposed.sourceID }),
               proposed.sourceOut > source.duration {
                throw NLEProject.Failure.insufficientOutHandle(id)
            }
            throw NLEProject.Failure.invalidClip(id)
        }
    }
}
