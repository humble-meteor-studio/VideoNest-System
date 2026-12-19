// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SequenceInspectorChecks {
    struct Failure: Error { let why: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(why: why) }
    }
    static func rejects(_ action: () throws -> Void) throws {
        do { try action() } catch is NLEProject.Failure { return }
        throw Failure(why: "invalid change accepted")
    }

    static func main() throws {
        try check(SequenceInspectorModel.number(" −12,375 ") == -12.375 &&
                  SequenceInspectorModel.number("-12.375") == -12.375 &&
                  SequenceInspectorModel.number("1,2.3") == nil &&
                  SequenceInspectorModel.number("inf") == nil, "locale parsing")
        let scale = NLETime.scale
        let src = NLESource(url: URL(fileURLWithPath: "/synthetic.mov"), duration: 12 * scale)
        var one = NLEClip(sourceID: src.id, start: 0, sourceIn: 0, sourceOut: 2 * scale, linkID: UUID(), x: 34)
        one.inspectorTransform.left = 0.1
        one.inspectorTransform.flipY = true
        var sound = one
        sound.id = UUID()
        sound.audioIndex = 1
        var two = NLEClip(sourceID: src.id, start: 2 * scale, sourceIn: scale, sourceOut: 3 * scale, x: -40)
        two.inspectorTransform.right = 0.25
        two.inspectorTransform.rotation = 90
        let other = NLEClip(sourceID: src.id, start: 0, sourceIn: scale, sourceOut: 3 * scale)
        let seq = NLESequence(name: "Assembly", tracks: [
            .init(name: "V1", kind: .video, clips: [one, two]),
            .init(name: "A1", kind: .audio, clips: [sound]),
            .init(name: "V2", kind: .video, clips: [other])
        ], marks: [.init(anchor: .clip(one.id), start: 0, end: scale, text: "One")])
        let project = NLEProject(sources: [src], sequences: [seq, .init(name: "Other", tracks: [])])
        let ids: Set<UUID> = [one.id, two.id]
        let target = SequenceInspectorModel(seq, selection: ids, scope: .selected)
        let chosen = target.clips(.video)
        try check(InspectorValue(chosen, read: { $0.x }) == .mixed &&
                  InspectorValue(chosen, read: { $0.opacity }) == .single(1) &&
                  InspectorValue([NLEClip](), read: { $0.opacity }) == .empty, "mixed selection")
        try check(target.clips(.audio) == [sound], "linked audio")
        var copy = project
        copy.sequences[0] = try target.changing(.video) { $0.inspectorTransform.rotation = 27.125 }
        var expected = project
        expected.sequences[0].tracks[0].clips[0].inspectorTransform.rotation = 27.125
        expected.sequences[0].tracks[0].clips[1].inspectorTransform.rotation = 27.125
        try check(expected == copy, "unrelated property changed")
        var history = try NLEHistory(project: project)
        try history.replace(copy)
        history.undo()
        try check(history.project == project && !history.canUndo, "one-step undo")
        history.redo()
        try check(history.project == copy, "redo")
        let all = SequenceInspectorModel(seq, selection: [], scope: .all)
        let transparent = try all.changing(.video) { $0.opacity = 0.4 }
        try check(transparent.tracks[2].clips[0].opacity == 0.4 && transparent.tracks[1] == seq.tracks[1], "apply to all")
        let reset = try SequenceInspectorModel(transparent, selection: [], scope: .all).changing(.video) { $0.opacity = 1 }
        try check(reset == seq, "property reset")
        print("PASS mixed values, individual property, linked audio, selected/all, reset, undo and redo")
        var locked = seq
        locked.tracks[1].locked = true
        try rejects {
            _ = try SequenceInspectorModel(locked, selection: ids, scope: .selected).changing(.video) { $0.x = 0 }
        }
        try rejects {
            var next = project
            next.sequences[0] = try target.changing(.video) { $0.inspectorTransform.left = 0.8 }
            try history.replace(next)
        }
        try check(history.project == copy, "partial crop change")
        let quicker = try target.retimed(.percent(200))
        try check(quicker.tracks[0].clips[0].duration == scale && quicker.tracks[1].clips[0].duration == scale &&
                  quicker.marks[0].end == scale / 2 && quicker.tracks[2] == seq.tracks[2], "linked speed or marks")
        let precise = try target.retimed(.seconds(0.5))
        try check(precise.tracks[0].clips[1].duration == scale / 2, "duration")
        try rejects { _ = try target.retimed(.percent(.nan)) }
        try rejects {
            var next = project
            next.sequences[0] = try target.retimed(.seconds(3))
            try history.replace(next)
        }
        print("PASS locked counterpart, invalid crop, linked speed, marks, exact duration and collision")
    }
}
