// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main enum NLEModelChecks {
    static func rejects(_ expected: NLEProject.Failure, _ perform: () throws -> Void) throws {
        do {
            try perform()
            preconditionFailure("Accepted invalid edit or project: \(expected)")
        } catch let reason as NLEProject.Failure {
            precondition(reason == expected, "Expected \(expected), got \(reason)")
        }
    }

    static func main() throws {
        let scale = NLETime.scale
        let rate = NLESettings(fpsNumerator: 30_000, fpsDenominator: 1001)
        precondition(rate.frameDuration == 1_177_176)
        precondition(NLESettings(fpsNumerator: 25).frameDuration == 1_411_200)
        precondition(NLESettings(fpsNumerator: 60).frameDuration == 588_000)
        for hz in [44_100, 48_000] {
            let tick = scale / Int64(hz)
            let n = Int64(hz) * 3600
            precondition(NLETime.sampleTime(at: n, rate: hz) == scale * 3600)
            precondition(NLETime.sampleIndex(atOrAfter: n * tick - 1, rate: hz) == n)
            precondition(NLETime.sampleIndex(atOrAfter: n * tick, rate: hz) == n)
            precondition(NLETime.sampleIndex(atOrAfter: n * tick + 1, rate: hz) == n + 1)
        }
        precondition(NLETime.sampleTime(at: .max, rate: 44_100) == nil)
        precondition(NLETime.sampleIndex(atOrAfter: -1, rate: 48_000) == nil)
        let source = NLESource(url: URL(fileURLWithPath: "/offline/source.mov"), duration: 100,
                               presentationTimes: [1, 4, 17, 18, 30, 43, 82, 98])
        precondition(source.presentationTime(at: 0) == nil && source.presentationTime(at: 17) == 17)
        precondition(source.presentationTime(at: 16) == 4 && source.presentationTime(at: 99) == 98)
        precondition(source.presentationTime(at: 100) == nil)
        let long = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: .max, duration: .max - 1)
        precondition(long.sourceTime(at: .max - 2) == .max - 2)
        precondition(long.sourceTime(at: .max - 1) == nil)
        print("PASS exact NTSC, 25/60 fps, one-hour sample boundaries, VFR PTS, exclusive Out and full-width arithmetic")

        func clip(_ start: Int64) -> NLEClip {
            .init(sourceID: source.id, start: start, sourceIn: 10, sourceOut: 30, linkID: UUID())
        }
        let occurrences = [clip(0), clip(20), clip(40)]
        let middle = occurrences[1]
        let audio = occurrences.map { var item = $0; item.id = UUID(); return item }
        let overlay = NLEClip(sourceID: source.id, start: 2, sourceIn: 0, sourceOut: 50,
                              linkID: UUID(), opacity: 0.75, scale: 0.5, x: -40, y: 30)
        var music = overlay
        music.id = UUID()
        music.gain = 0.6
        let title = NLEMark(anchor: .clip(middle.id), start: 3, end: 15, text: "Title")
        let scene = NLEMark(anchor: .source(source.id), start: 11, end: 13, text: "Source")
        let fixed = NLEMark(anchor: .sequence, start: 26, end: 35, text: "Fixed")
        let audioText = NLEMark(anchor: .clip(audio[1].id), start: 10, end: 17, text: "Audio")
        let first = NLESequence(name: "Assembly", settings: rate, tracks: [
            .init(name: "V1", kind: .video, clips: occurrences), .init(name: "V2", kind: .video, clips: [overlay]),
            .init(name: "A1", kind: .audio, clips: audio), .init(name: "A2", kind: .audio, clips: [music])
        ], marks: [title, scene, fixed, audioText])
        let second = NLESequence(name: "Other", settings: .init(width: 720, height: 1280, bitDepth: 10,
                                                               sampleRate: 44_100, channels: 1), tracks: [])
        let original = NLEProject(sources: [source], sequences: [first, second])
        var history = try NLEHistory(project: original)
        try history.apply(.move(occurrences[2].id, to: 70))
        let moved = history.project.sequences[0]
        precondition(moved.tracks[0].clips[2].start == 70 && moved.tracks[2].clips[2].start == 70)
        precondition(moved.duration == 90 && moved.tracks[1] == first.tracks[1] && moved.tracks[3] == first.tracks[3])
        precondition([1, 21, 71].allSatisfy { moved.marks(at: $0).contains(scene) })
        precondition(!moved.marks(at: 3).contains(title) && moved.marks(at: 23).contains(title))
        try history.apply(.split(middle.id, at: 30))
        let split = history.project.sequences[0]
        let left = split.tracks[0].clips[1], right = split.tracks[0].clips[2]
        precondition(left.id == middle.id && right.id != middle.id && left.linkID != right.linkID)
        precondition(right.linkID == split.tracks[2].clips[2].linkID && left.end == right.start)
        precondition(left.sourceTime(at: 30) == nil && right.sourceTime(at: 30) == 20)
        for t in 0..<90 {
            let time = Int64(t)
            precondition(split.marks(at: time).map(\.text) == moved.marks(at: time).map(\.text))
            precondition((left.sourceTime(at: time) ?? right.sourceTime(at: time)) == middle.sourceTime(at: time))
        }
        precondition(split.marks.filter { $0.text == "Title" }.count == 2)
        precondition(split.marks.filter { $0.text == "Audio" }.count == 1)
        precondition(split.marks.contains(fixed))
        try history.apply(.retime(right.id, duration: 20))
        let retimed = history.project
        let sequence = retimed.sequences[0]
        precondition(sequence.tracks[2].clips[2].duration == 20 && sequence.tracks[0].clips[2].duration == 20)
        precondition(sequence.tracks[0].clips[2].sourceTime(at: 49) == 29)
        precondition(sequence.marks(at: 39).contains { $0.text == "Title" })
        precondition(!sequence.marks(at: 40).contains { $0.text == "Title" })
        precondition(sequence.settings == rate && retimed.sequences[1] == second)
        print("PASS V1/V2 and A1/A2, linked move, split, speed, repeated source, fixed and clip-local annotations")
        let preview = try history.preview(.trim(right.id, from: 36, to: 46))
        precondition(preview.changedMarks.count == 2 && preview.affectedClips.count == 2 && history.project == retimed)
        try history.apply(.trim(right.id, from: 36, to: 46))
        precondition(history.project == preview.project)
        let remove = try history.preview(.remove(right.id))
        precondition(remove.removedMarks.count == 2 && remove.changedMarks.isEmpty)
        try history.apply(.remove(right.id))
        precondition(history.project == remove.project && history.project.sequences[0].marks.contains(fixed))
        for _ in 0..<5 { history.undo() }
        precondition(history.project == original && !history.canUndo && history.canRedo)
        for _ in 0..<5 { history.redo() }
        precondition(history.project == remove.project && !history.canRedo)
        history.undo()
        history.undo()
        precondition(history.project == retimed)
        try rejects(.collision(first.tracks[0].id)) { try history.apply(.move(right.id, to: 19)) }
        try rejects(.inexactCut(right.id)) { try history.apply(.split(right.id, at: 31)) }
        try rejects(.invalidEdit) { try history.apply(.split(right.id, at: 30)) }
        try rejects(.invalidClip(right.id)) { try history.apply(.move(right.id, to: .max)) }
        precondition(history.project == retimed && history.canRedo)
        try history.apply(.move(right.id, to: 44))
        precondition(!history.canRedo)
        let data = try JSONEncoder().encode(history.project)
        let decoded = try JSONDecoder().decode(NLEProject.self, from: data)
        try decoded.validate()
        precondition(decoded == history.project)
        print("PASS trim and removal preview, undo, redo, branch, collision, sub-tick rejection and offline round trip")
        var invalid = original
        invalid.sequences[0].tracks[2].locked = true
        var locked = try NLEHistory(project: invalid)
        try rejects(.locked(first.tracks[2].id)) { try locked.apply(.remove(middle.id)) }
        precondition(locked.project == invalid && !locked.canUndo)
        invalid = original
        invalid.sequences[0].tracks[0].clips[1].id = occurrences[0].id
        try rejects(.duplicateID(occurrences[0].id)) { try invalid.validate() }
        invalid = original
        invalid.sources[0].presentationTimes = [1, 2, 2]
        try rejects(.invalidSource(source.id)) { try invalid.validate() }
        invalid = original
        invalid.sequences[0].tracks[2].clips[1].duration = 19
        try rejects(.invalidLink(middle.linkID!)) { try invalid.validate() }
        invalid = original
        invalid.sequences[0].marks[0].end = 21
        try rejects(.invalidMark(title.id)) { try invalid.validate() }
        invalid = original
        invalid.sequences[0].settings.fpsNumerator = 0
        try rejects(.invalidSettings(first.id)) { try invalid.validate() }
        print("PASS locked group, duplicate occurrence, invalid PTS, link, local range and frame rate rejected")
    }
}
