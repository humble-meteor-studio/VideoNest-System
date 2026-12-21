// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum NLEEdit: Sendable {
    // Positions use absolute sequence ticks. Extending an edge requires source handles.
    case move(UUID, to: Int64)
    case moveSelection(UUID, to: Int64, selection: Set<UUID>)
    case splitTrim(UUID, from: Int64, to: Int64)
    case split(UUID, at: Int64)
    case retime(UUID, duration: Int64)
    case trim(UUID, from: Int64, to: Int64)
    case remove(UUID)

    var target: UUID {
        switch self {
        case .move(let id, _), .moveSelection(let id, _, _), .splitTrim(let id, _, _), .split(let id, _), .retime(let id, _),
             .trim(let id, _, _), .remove(let id): return id
        }
    }
}

struct NLEPreview: Sendable {
    let project: NLEProject
    let affectedClips: [UUID]
    let changedMarks: [NLEMark] // Originals that would be shortened, split or retimed.
    let removedMarks: [NLEMark]
    var overwrittenClips: [UUID] = []
    var movedClips: [UUID] = []
}

extension NLESequence {
    func related(_ ids: Set<UUID>, includingGroups: Bool = true) -> Set<UUID> {
        var result = ids
        let all = tracks.flatMap(\.clips)
        var links = [UUID: [UUID]](), groups = [UUID: [UUID]]()
        var clips = [UUID: NLEClip]()
        for item in all {
            clips[item.id] = item
            if let id = item.linkID { links[id, default: []].append(item.id) }
            if includingGroups, let id = item.groupID { groups[id, default: []].append(item.id) }
        }
        var pending = Array(ids)
        while let id = pending.popLast() {
            guard let clip = clips[id] else { continue }
            let linked = clip.linkID.flatMap { links.removeValue(forKey: $0) } ?? []
            let grouped = clip.groupID.flatMap { groups.removeValue(forKey: $0) } ?? []
            for other in linked + grouped where result.insert(other).inserted { pending.append(other) }
        }
        return result
    }
}

struct NLEHistory: Sendable {
    private(set) var project: NLEProject
    private var past: [NLEProject] = []
    private var future: [NLEProject] = []
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    init(project: NLEProject) throws {
        try project.validate()
        self.project = project
    }

    func preview(_ edit: NLEEdit) throws -> NLEPreview {
        var result = project
        for index in result.sequences.indices {
            let sequence = result.sequences[index]
            guard let target = sequence.tracks.lazy.flatMap(\.clips).first(where: { $0.id == edit.target }) else {
                continue
            }
            let transaction = try sequence.editing(target, edit)
            result.sequences[index] = transaction.sequence
            try result.validate()
            return NLEPreview(project: result, affectedClips: transaction.clips,
                              changedMarks: transaction.changed, removedMarks: transaction.removed)
        }
        throw NLEProject.Failure.missingClip(edit.target)
    }

    mutating func apply(_ edit: NLEEdit) throws {
        try replace(preview(edit).project)
    }

    mutating func replace(_ next: NLEProject) throws {
        try next.validate()
        guard next != project else { return }
        past.append(project)
        if past.count > 80 { past.removeFirst() }
        future.removeAll()
        project = next
    }

    // A copy must keep its own identity even when undo crosses the save point.
    mutating func reidentify(_ id: UUID) {
        project.id = id
        for i in past.indices { past[i].id = id }
        for i in future.indices { future[i].id = id }
    }

    mutating func undo() {
        guard let prior = past.popLast() else { return }
        future.append(project)
        project = prior
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(project)
        project = next
    }
}

private extension NLESequence {
    struct Transaction {
        var sequence: NLESequence
        var clips: [UUID] = []
        var changed: [NLEMark] = []
        var removed: [NLEMark] = []
    }

    func editing(_ target: NLEClip, _ edit: NLEEdit) throws -> Transaction {
        var result = Transaction(sequence: self)
        let rightLink = target.linkID.map { _ in UUID() }
        var replacements: [UUID: [NLEClip]] = [:]
        let linked = related([target.id], includingGroups: false)
        var ids = related([target.id])
        var trims = [UUID: (Int64, Int64)]()
        switch edit {
        case .moveSelection(_, _, let selection):
            guard selection.contains(target.id),
                  selection.isSubset(of: Set(tracks.flatMap(\.clips).map(\.id))) else {
                throw NLEProject.Failure.invalidEdit
            }
            ids = related(selection)
        case .splitTrim(_, let lo, let hi):
            // Roll just the chosen component of an adjacent cut or trim
            // against a gap. Keep both links so moving the pair still works.
            guard ids == linked, linked.count == 2, lo >= 0, hi > lo,
                  (lo == target.start) != (hi == target.end),
                  let row = tracks.first(where: { $0.clips.contains(where: { $0.id == target.id }) })
            else { throw NLEProject.Failure.invalidEdit }
            trims[target.id] = (lo, hi)
            if let neighbor = row.clips.first(where: {
                lo != target.start ? $0.end == target.start : $0.start == target.end
            }) {
                let peers = related([neighbor.id], includingGroups: false)
                guard peers == related([neighbor.id]), peers.count <= 2, peers.isDisjoint(with: ids)
                else { throw NLEProject.Failure.invalidEdit }
                ids.formUnion(peers)
                trims[neighbor.id] = lo != target.start ? (neighbor.start, lo) : (hi, neighbor.end)
            }
        case .trim(_, let lo, let hi):
            guard lo >= 0, hi > lo, ids == linked else { throw NLEProject.Failure.invalidEdit }
        case .retime where target.splitLink == true:
            throw NLEProject.Failure.invalidEdit
        default: break
        }
        for (index, track) in tracks.enumerated() {
            guard track.clips.contains(where: { ids.contains($0.id) }) else { continue }
            guard !track.locked else { throw NLEProject.Failure.locked(track.id) }
            var clips = [NLEClip]()
            for original in track.clips {
                guard ids.contains(original.id) else { clips.append(original); continue }
                let operation: NLEEdit
                switch edit {
                case .move(_, let at), .moveSelection(_, let at, _):
                    guard let time = Int64(exactly: Int128(at) + Int128(original.start) - Int128(target.start))
                    else { throw NLEProject.Failure.invalidEdit }
                    operation = .move(original.id, to: time)
                case .trim(_, let lo, let hi):
                    guard let from = Int64(exactly: Int128(original.start) + Int128(lo) - Int128(target.start)),
                          let to = Int64(exactly: Int128(original.end) + Int128(hi) - Int128(target.end))
                    else { throw NLEProject.Failure.invalidEdit }
                    operation = .trim(original.id, from: from, to: to)
                case .splitTrim:
                    if let (lo, hi) = trims[original.id] {
                        operation = .trim(original.id, from: lo, to: hi)
                    } else {
                        var peer = original
                        peer.splitLink = true
                        clips.append(peer)
                        result.clips.append(peer.id)
                        continue
                    }
                case .remove: operation = edit
                default:
                    guard linked.contains(original.id) else { throw NLEProject.Failure.invalidEdit }
                    operation = edit
                }
                var pieces = try original.editing(operation, rightLink: rightLink)
                if case .splitTrim = edit, original.linkID != nil { pieces[0].splitLink = true }
                result.clips.append(original.id)
                replacements[original.id] = pieces
                clips += pieces
            }
            clips.sort { $0.start < $1.start }
            result.sequence.tracks[index].clips = clips
        }
        let originals = Dictionary(uniqueKeysWithValues: tracks.flatMap(\.clips).map { ($0.id, $0) })
        var output: [NLEMark] = []
        for mark in marks {
            guard case .clip(let id) = mark.anchor, let pieces = replacements[id], let original = originals[id] else {
                output.append(mark)
                continue
            }
            let fragments = try mark.editing(edit, target: original, pieces: pieces)
            if fragments.isEmpty { result.removed.append(mark) }
            else if fragments != [mark] { result.changed.append(mark) }
            output += fragments
        }
        result.sequence.marks = output
        return result
    }
}

private extension NLEClip {
    func editing(_ edit: NLEEdit, rightLink: UUID?) throws -> [NLEClip] {
        var left = self
        switch edit {
        case .moveSelection, .splitTrim: throw NLEProject.Failure.invalidEdit
        case .move(_, let time):
            left.start = time
        case .retime(_, let value):
            guard value > 0 else { throw NLEProject.Failure.invalidEdit }
            left.duration = value
        case .split(_, let time):
            guard time > start, time < end else { throw NLEProject.Failure.invalidEdit }
            if reverse == true || (ramp ?? 0) != 0 {
                var right = try speedSlice(time, end)
                right.id = UUID()
                right.linkID = rightLink
                right.syncID = nil
                right.syncOffset = nil
                return [try speedSlice(start, time), right]
            }
            let cut = try boundary(time)
            left.duration = time - start
            left.sourceOut = cut
            var right = self
            right.id = UUID()
            right.linkID = rightLink
            right.syncID = nil
            right.syncOffset = nil
            right.start = time
            try right.rebaseAutomation(from: start)
            right.duration = end - time
            right.sourceIn = cut
            right.transition = nil
            right.audioCrossfade = nil
            return [left, right]
        case .trim(_, let from, let to):
            guard from >= 0, from < to else { throw NLEProject.Failure.invalidEdit }
            if reverse == true || (ramp ?? 0) != 0 { return [try speedSlice(from, to)] }
            if from != start { left.transition = nil; left.audioCrossfade = nil }
            left.sourceIn = try boundary(from)
            left.sourceOut = try boundary(to)
            left.start = from
            try left.rebaseAutomation(from: start)
            left.duration = to - from
        case .remove: return []
        }
        return [left]
    }

    // An interpolated boundary between two source ticks would change the
    // speed of both pieces if rounded independently. Refuse that edit.
    func boundary(_ tick: Int64) throws -> Int64 {
        let scaled = Int128(tick - start) * Int128(sourceOut - sourceIn)
        guard scaled.isMultiple(of: Int128(duration)) else { throw NLEProject.Failure.inexactCut(id) }
        guard let value = Int64(exactly: Int128(sourceIn) + scaled / Int128(duration)), value >= 0
        else { throw NLEProject.Failure.invalidEdit }
        return value
    }
}

private extension NLEMark {
    func editing(_ edit: NLEEdit, target: NLEClip, pieces: [NLEClip]) throws -> [NLEMark] {
        switch edit {
        case .move, .moveSelection: return [self]
        case .remove: return []
        case .retime(_, let duration):
            // First local tick whose original time reaches this boundary.
            func mapped(_ tick: Int64) -> Int64 {
                let numerator = Int128(tick) * Int128(duration) + Int128(target.duration - 1)
                return Int64(numerator / Int128(target.duration))
            }
            var copy = self
            copy.start = mapped(start)
            copy.end = mapped(end)
            guard copy.start < copy.end else { throw NLEProject.Failure.invalidEdit }
            return [copy]
        case .split, .trim, .splitTrim:
            var fragments: [NLEMark] = []
            for piece in pieces {
                let offset = piece.start - target.start
                let lower = max(start, offset), upper = min(end, offset + piece.duration)
                guard lower < upper else { continue }
                var part = self
                if !fragments.isEmpty { part.id = UUID() }
                part.anchor = .clip(piece.id)
                part.start = lower - offset
                part.end = upper - offset
                fragments.append(part)
            }
            return fragments
        }
    }
}
