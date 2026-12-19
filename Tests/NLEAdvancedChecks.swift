// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum NLEAdvancedChecks {
    struct Failure: Error { let why: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(why: why) }
    }
    static func rejects(_ body: () throws -> NLEPreview) throws {
        do { _ = try body() } catch is NLEProject.Failure { return }
        throw Failure(why: "invalid transaction accepted")
    }
    static func main() throws {
        let src = NLESource(url: URL(fileURLWithPath: "/synthetic.mov"), duration: 120)
        let video = [0,20,40].map { NLEClip(sourceID: src.id, start: Int64($0), sourceIn: 20, sourceOut: 40, linkID: UUID()) }
        let audio = video.map { var clip = $0; clip.id = UUID(); return clip }
        let mid = video[1].id
        let seq = NLESequence(name: "Assembly", tracks: [
            .init(name: "Pictures", kind: .video, clips: video),
            .init(name: "Stereo", kind: .audio, clips: audio),
            .init(name: "Titles", kind: .video)
        ], marks: [.init(anchor: .clip(mid), start: 5, end: 15, text: "Beat")])
        let original = NLEProject(sources: [src], sequences: [seq, .init(name: "Other", tracks: [])])
        let base = try NLEHistory(project: original)
        var locked = original
        locked.sequences[0].tracks[1].locked = true
        let frozen = try NLEHistory(project: locked)
        func cycle(_ plan: NLEPreview, from history: NLEHistory = base) throws -> NLEHistory {
            var next = history
            try next.replace(plan.project)
            try check(next.project.sequences[1] == original.sequences[1], "cross-sequence write")
            next.undo()
            try check(next.project == history.project, "undo")
            next.redo()
            try check(next.project == plan.project, "redo")
            return next
        }
        // Exactly enough trailing media is valid. One more tick identifies
        // the failing edge without changing the project or hiding a lock.
        _ = try cycle(base.previewTool(sequence: seq.id, selection: [mid], .ripple(delta: 80)))
        do {
            _ = try base.previewTool(sequence: seq.id, selection: [mid], .ripple(delta: 81))
            throw Failure(why: "ripple beyond end")
        } catch NLEProject.Failure.insufficientOutHandle(let id) {
            try check(id == mid && base.project == original && !base.canUndo, "ripple out diagnostic")
        }
        do {
            _ = try frozen.previewTool(sequence: seq.id, selection: [mid], .ripple(delta: 81))
            throw Failure(why: "locked ripple accepted")
        } catch NLEProject.Failure.locked { }
        print("PASS ripple out at limit, beyond limit, lock priority")
        let tools: [NLETool] = [.ripple(delta: 3), .roll(delta: 3), .slip(delta: -3), .slide(delta: 3), .rippleDelete]
        for (i, tool) in tools.enumerated() {
            let plan = try base.previewTool(sequence: seq.id, selection: [mid], tool)
            let edited = try cycle(plan).project.sequences[0]
            let clips = edited.tracks[0].clips
            try check(edited.tracks[1].clips.map(\.start) == clips.map(\.start), "sync")
            switch i {
            case 0: try check(edited.duration == 63 && clips[1].duration == 23 && clips[2].start == 43, "ripple")
            case 1: try check(edited.duration == 60 && clips[2].sourceIn == 23 && clips[1].end == 43, "roll")
            case 2: try check(clips[1].start == 20 && clips[1].sourceIn == 17 && clips[1].sourceOut == 37, "slip")
            case 3: try check(edited.duration == 60 && clips[1].start == 23 && clips[1].sourceIn == 20, "slide")
            default: try check(edited.duration == 40 && clips.count == 2 && plan.removedMarks.count == 1, "ripple delete")
            }
            try rejects { try frozen.previewTool(sequence: seq.id, selection: [mid], tool) }
        }
        for tool in [NLETool.ripple(delta: .max), .roll(delta: 20), .slip(delta: -21), .slide(delta: .min)] {
            try rejects { try base.previewTool(sequence: seq.id, selection: [mid], tool) }
        }
        print("PASS ripple, roll, slip, slide, ripple delete, linked sync, invalid handles, locks, undo and redo")
        func place(_ h: NLEHistory, _ overwrite: Bool) throws -> NLEPreview {
            try h.previewPlacement(sequence: seq.id, source: src, sourceIn: 30, sourceOut: 34, at: 28,
                videoTrack: seq.tracks[0].id, audioTrack: seq.tracks[1].id, hasAudio: true, overwrite: overwrite)
        }
        for overwrite in [false, true] {
            let plan = try place(base, overwrite)
            let changed = try cycle(plan).project.sequences[0]
            try check(changed.duration == (overwrite ? 60 : 64) && changed.tracks[0].clips[2].start == 28 &&
                      changed.tracks[0].clips[3].sourceIn == (overwrite ? 32 : 28) &&
                      changed.marks.count == 2 && plan.changedMarks.count == 1, "placement")
            try rejects { try place(frozen, overwrite) }
        }
        func silent(_ history: NLEHistory) throws -> NLEPreview {
            try history.previewPlacement(sequence: seq.id, source: src, sourceIn: 30, sourceOut: 34, at: 28,
                videoTrack: seq.tracks[0].id, audioTrack: nil, hasAudio: false, overwrite: false)
        }
        let gap = try cycle(silent(base)).project.sequences[0]
        try check(gap.tracks[1].clips[1].end == 28 && gap.tracks[1].clips[2].start == 32, "silent insert split")
        try rejects { try silent(frozen) }
        let grouped = try cycle(base.previewTool(sequence: seq.id, selection: [video[2].id,mid], .group))
        var lockedGroup = grouped.project
        lockedGroup.sequences[0].tracks[1].locked = true
        try rejects { try NLEHistory(project: lockedGroup).preview(.move(mid, to: 25)) }
        let moved = try cycle(grouped.preview(.move(mid, to: 25)), from: grouped)
        try check(moved.project.sequences[0].tracks[1].clips[2].start == 45, "group displacement")
        _ = try cycle(moved.previewTool(sequence: seq.id, selection: [mid], .ungroup), from: moved)
        let upwards = NLETool.transfer(to: seq.tracks[2].id, at: 20)
        let higher = try cycle(base.previewTool(sequence: seq.id, selection: [mid], upwards))
        try check(higher.project.sequences[0].tracks[2].clips.first?.id == mid, "track transfer")
        try rejects { try frozen.previewTool(sequence: seq.id, selection: [mid], upwards) }
        let parted = try cycle(base.previewTool(sequence: seq.id, selection: [mid], .unlink))
        let mixed = try cycle(parted.previewTool(sequence: seq.id, selection: [mid], .ripple(delta: 3)), from: parted)
        try check(mixed.project.sequences[0].tracks[1].clips[2].start == 43, "link lost during ripple")
        let late = try cycle(parted.preview(.move(mid, to: 70)), from: parted)
        let edited = late.project.sequences[0]
        try check(edited.syncDelta(edited.tracks[0].clips.last!) == 50, "sync offset")
        let synced = try cycle(late.previewTool(sequence: seq.id, selection: [mid], .restoreSync), from: late)
        try check(synced.project == parted.project, "restore sync")
        _ = try cycle(synced.previewTool(sequence: seq.id, selection: [mid, audio[1].id], .link), from: synced)
        print("PASS Insert, Overwrite, marker fragments, group move, tracks, unlink, restore and link")
    }
}
