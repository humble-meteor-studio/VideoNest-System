// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SplitEditChecks {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func reject<T>(_ operation: () throws -> T) throws {
        do { _ = try operation() }
        catch is NLEProject.Failure { return }
        catch is NLETrackRouting.Failure { return }
        throw Failure(message: "Invalid operation accepted")
    }
    static func main() throws {
        let media = NLESource(url: URL(fileURLWithPath: "/synthetic.mov"), duration: 200)
        let v = [20, 40].map { NLEClip(sourceID: media.id, start: Int64($0), sourceIn: 20, sourceOut: 40, linkID: UUID()) }
        let a = v.map { var clip = $0; clip.id = UUID(); return clip }
        let music = NLEClip(sourceID: media.id, start: 0, sourceIn: 0, sourceOut: 80)
        let fx = NLEClip(sourceID: media.id, start: 70, sourceIn: 0, sourceOut: 10)
        var seq = NLESequence(name: "Test", tracks: [
            .init(name: "V1", kind: .video, clips: v),
            .init(name: "A1", kind: .audio, clips: a),
            .init(name: "V2", kind: .video),
            .init(name: "A2", kind: .audio, clips: [music], locked: true),
            .init(name: "A3", kind: .audio, clips: [fx])
        ], marks: [.init(anchor: .clip(a[1].id), start: 2, end: 9, text: "Beat")])
        let v2 = seq.tracks[2].id, a3 = seq.tracks[4].id
        try seq.changeTrack(a3, .syncLock(true))
        let base = NLEProject(sources: [media], sequences: [seq])
        let h = try NLEHistory(project: base)
        func cycle(_ plan: NLEPreview) throws -> NLESequence {
            var history = h
            try history.replace(plan.project)
            history.undo()
            try check(history.project == base, "undo")
            history.redo()
            try check(history.project == plan.project, "redo")
            let encoded = try JSONEncoder().encode(history.project)
            let decoded = try JSONDecoder().decode(NLEProject.self, from: encoded)
            try decoded.validate()
            try check(decoded == history.project, "round trip")
            return decoded.sequences[0]
        }
        var route = NLETrackRouting(video: .track(v2))
        try reject { try route.resolve(in: seq, video: true, audio: true) }
        func place(_ route: NLETrackRouting, insert: Bool = false) throws -> NLESequence {
            let (picture, sound) = try route.resolve(in: seq, video: true, audio: true)
            let plan = try h.previewPlacement(sequence: seq.id, source: media, sourceIn: 6, sourceOut: 10, at: 31,
                videoTrack: picture.map { seq.tracks[$0].id }, audioTrack: sound.map { seq.tracks[$0].id },
                hasAudio: true, overwrite: !insert)
            return try cycle(plan)
        }
        route.audio = .off
        let silent = try place(route)
        try check(silent.tracks[2].clips.first?.start == 31 && silent.tracks[3] == seq.tracks[3] &&
                  silent.tracks[4] == seq.tracks[4], "silent overlay")
        let insert = try place(route, insert: true)
        try check(insert.tracks[4].clips[0].start == 74 && insert.tracks[3] == seq.tracks[3], "sync insert")
        route.audio = .track(a3)
        let pair = try place(route)
        try check(pair.tracks[4].clips[0].start == 31 && pair.tracks[4].clips[0].linkID != nil &&
                  pair.tracks[4].clips[0].linkID == pair.tracks[2].clips[0].linkID, "split targets")
        var reordered = seq
        reordered.tracks.swapAt(1,4)
        let stable = try route.resolve(in: reordered, video: true, audio: true)
        try check(stable.video == 2 && stable.audio == 1, "stable destinations")
        route.video = .off
        let sound = try place(route)
        try check(sound.tracks[2].clips.isEmpty && sound.tracks[4].clips[0].linkID == nil, "audio only")
        try reject { try route.resolve(in: seq, video: true, audio: false) }
        route.audio = .off
        try reject { try route.resolve(in: seq, video: true, audio: true) }
        route.video = .track(UUID())
        try reject { try route.resolve(in: seq, video: true, audio: true) }
        print("PASS independent V2/A3, video-only, audio-only, locked, removed, reordered, empty targets")

        let j = try cycle(h.preview(.splitTrim(a[1].id, from: 36, to: 60)))
        let jAudio = j.tracks[1].clips
        try check(j.tracks[0].clips.map(\.start) == [20,40] && jAudio.map(\.start) == [20,36] &&
                  jAudio[0].sourceOut == 36 && jAudio[1].sourceIn == 16 && j.marks[0].start == 6 &&
                  jAudio[1].linkID == v[1].linkID, "J cut, source handles and local mark")
        let l = try cycle(h.preview(.splitTrim(a[0].id, from: 20, to: 44)))
        try check(l.tracks[1].clips[1].sourceIn == 24 && l.marks[0].start == 0 &&
                  l.tracks[0].clips[0].end == 40, "L cut")
        let jh = try NLEHistory(project: .init(sources: [media], sequences: [j]))
        let moved = try jh.preview(.move(v[1].id, to: 90)).project.sequences[0]
        try check(moved.tracks[1].clips[1].start == 86, "J cut link retained")
        let released = try jh.previewTool(sequence: j.id, selection: [v[1].id], .unlink).project.sequences[0]
        try check(released.syncDelta(released.tracks[1].clips[1]) == 0, "intentional split is in sync")
        try reject { try h.preview(.splitTrim(a[1].id, from: 0, to: 60)) }
        try reject { try h.preview(.splitTrim(a[0].id, from: 20, to: .max)) }
        let extended = try cycle(h.preview(.trim(v[0].id, from: 10, to: 40)))
        try check(extended.tracks[1].clips[0].sourceIn == 10, "linked head extension")
        let tail = try cycle(h.preview(.trim(v[1].id, from: 40, to: 80)))
        try check(tail.tracks[0].clips[1].sourceOut == 60, "tail extension")
        try reject { try h.preview(.trim(v[1].id, from: 40, to: .max)) }
        print("PASS J/L cuts, marks, synchronized relocation, source endpoints, project round-trip and undo")

        let all: Set<UUID> = [v[0].id, v[1].id, fx.id]
        let shift = try cycle(h.preview(.moveSelection(v[1].id, to: 50, selection: all)))
        try check(shift.tracks[1].clips.map(\.start) == [30,50] && shift.tracks[4].clips[0].start == 80, "multi")
        try reject { try h.preview(.moveSelection(v[0].id, to: 22, selection: [v[0].id,fx.id])) }
        try reject { try h.preview(.moveSelection(v[0].id, to: 22, selection: all.union([music.id]))) }
        try reject { try h.preview(.moveSelection(v[0].id, to: .max, selection: all)) }
        try reject { try h.preview(.moveSelection(v[0].id, to: 24, selection: all.union([UUID()]))) }
        for delta in [Int64(-4), 4] {
            let result = try cycle(h.previewTool(sequence: seq.id, selection: [v[0].id], .ripple(delta: delta)))
            try check(result.tracks[4].clips[0].start == 70 + delta && result.tracks[3] == seq.tracks[3], "ripple")
        }
        let deleted = try cycle(h.previewTool(sequence: seq.id, selection: [v[0].id], .rippleDelete))
        try check(deleted.tracks[4].clips[0].start == 50, "sync delete")
        var frozen = base
        frozen.sequences[0].tracks[4].locked = true
        let locked = try NLEHistory(project: frozen)
        try reject { try locked.previewTool(sequence: seq.id, selection: [v[0].id], .rippleDelete) }
        frozen.sequences[0].tracks[1].locked = true
        try reject { try NLEHistory(project: frozen).preview(.splitTrim(v[1].id, from: 35, to: 60)) }
        try check(h.project == base, "mutation on preview")
        print("PASS multi-selection, atomic rejection on collision and locks, sync lock on ripple and insert")
    }
}
