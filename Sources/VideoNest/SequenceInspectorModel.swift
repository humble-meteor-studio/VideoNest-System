// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum SequenceInspectorScope: String, CaseIterable, Sendable {
    case selected = "Apply to Selected Clips"
    case all = "Apply to All Clips"
}

enum InspectorValue<Value: Equatable>: Equatable {
    case empty, mixed, single(Value)

    init(_ clips: [NLEClip], read: (NLEClip) -> Value) {
        guard let first = clips.first else { self = .empty; return }
        let value = read(first)
        self = clips.dropFirst().allSatisfy { read($0) == value } ? .single(value) : .mixed
    }
}

/// A snapshot of exactly one active sequence. A change runs on a private
/// copy and is committed once, including any affected linked occurrences.
struct SequenceInspectorModel: Sendable {
    let sequence: NLESequence
    let ids: Set<UUID>

    static func number(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    init(_ sequence: NLESequence, selection: Set<UUID>, scope: SequenceInspectorScope) {
        self.sequence = sequence
        let valid = Set(sequence.tracks.flatMap(\.clips).map(\.id))
        ids = scope == .all ? valid : sequence.related(selection.intersection(valid))
    }

    func clips(_ kind: NLETrack.Kind? = nil) -> [NLEClip] {
        sequence.tracks.filter { kind == nil || kind == $0.kind }.flatMap(\.clips).filter { ids.contains($0.id) }
    }

    func changing(_ kind: NLETrack.Kind?, _ change: (inout NLEClip) throws -> Void) throws -> NLESequence {
        let target = Set(clips(kind).map(\.id))
        guard !target.isEmpty else { throw NLEProject.Failure.invalidEdit }
        let protected = sequence.related(target)
        if let track = sequence.tracks.first(where: { row in row.locked && row.clips.contains { protected.contains($0.id) } }) {
            throw NLEProject.Failure.locked(track.id)
        }
        var result = sequence
        for row in result.tracks.indices where kind == nil || sequence.tracks[row].kind == kind {
            for i in sequence.tracks[row].clips.indices where target.contains(sequence.tracks[row].clips[i].id) {
                try change(&result.tracks[row].clips[i])
            }
        }
        return result
    }

    enum Timing { case percent(Double), seconds(Double) }

    var hasSplitLink: Bool { clips().contains { $0.splitLink == true } }

    func timed(curve: NLESpeedCurve?, reverse: Bool, pitch: Bool) throws -> NLESequence {
        guard !hasSplitLink else { throw NLESpeedIssue.splitLink }
        guard curve?.valid != false else { throw NLEProject.Failure.invalidEdit }
        let audio = Set(clips(.audio).map(\.id))
        return try changing(nil) { part in
            guard part.frozenAt == nil else { throw NLESpeedIssue.still }
            part.reverse = reverse ? true : nil
            part.ramp = curve == 0 ? nil : curve
            part.preservePitch = pitch && !reverse && part.ramp == nil && audio.contains(part.id) ? true : nil
        }
    }

    func retimed(_ timing: Timing) throws -> NLESequence {
        guard !hasSplitLink else { throw NLESpeedIssue.splitLink }
        var lengths = [UUID: (old: Int64, new: Int64)]()
        var copy = try changing(nil) { part in
            let raw: Double
            switch timing {
            case .percent(let value):
                guard value.isFinite && value > 0 else { throw NLEProject.Failure.invalidEdit }
                raw = Double(part.sourceOut - part.sourceIn) * 100 / value
            case .seconds(let value): raw = value * Double(NLETime.scale)
            }
            guard let ticks = Int64(exactly: raw.rounded()), ticks > 0, part.start <= Int64.max - ticks
            else { throw NLEProject.Failure.invalidEdit }
            lengths[part.id] = (part.duration, ticks)
            part.duration = ticks
        }
        for i in copy.marks.indices {
            guard case .clip(let id) = copy.marks[i].anchor, let length = lengths[id] else { continue }
            func map(_ time: Int64) -> Int64 {
                Int64((Int128(time) * Int128(length.new) + Int128(length.old - 1)) / Int128(length.old))
            }
            let start = map(copy.marks[i].start), end = map(copy.marks[i].end)
            guard start < end else { throw NLEProject.Failure.invalidEdit }
            copy.marks[i].start = start
            copy.marks[i].end = end
        }
        return copy
    }
}

extension NLEClip {
    var inspectorTransform: NLETransform {
        get { transform ?? NLETransform() }
        set { transform = newValue == NLETransform() ? nil : newValue }
    }
}
