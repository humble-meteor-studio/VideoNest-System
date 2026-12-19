// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum TimelineChecks {
    static func main() throws {
        let heights: [CGFloat] = [128, 26, 64, 42]
        func row(_ index: Int, _ y: CGFloat) -> Int? {
            TimelineLayout.destination(from: index, pointerY: y, heights: heights)
        }
        // Grab at y=120 on a tall row and drag 26 points onto a compact row.
        precondition(row(0, 120 + 26) == 1)
        precondition(row(0, 129) == 0 && row(0, 130) == 1)
        precondition(row(0, 158) == 2 && row(0, 224) == 3)
        precondition(row(3, -120) == 0 && row(3, -70) == 1)
        precondition(row(0, -1) == nil && row(3, 44) == nil)
        precondition(row(4, 0) == nil && row(0, .nan) == nil)
        let excursion = [CGSize(width: 80, height: 0), CGSize(width: 40, height: 0), CGSize(width: 0, height: 0)]
        precondition(excursion.map(TimelineLayout.moved) == [true, true, false])
        precondition(!TimelineLayout.moved(CGSize(width: -3, height: 20)))
        precondition(TimelineLayout.moved(CGSize(width: 0, height: -21)))
        print("PASS mixed row heights, off-center drag, edge destinations and returning inside the drag threshold")
        for count in 1...8 {
            let height = TimelineLayout.height(nil, available: 600, tracks: count, marks: true)
            let row = TimelineLayout.fitRows(count, in: height - 88)
            precondition(row >= 26 && (row + 2) * CGFloat(count) - 2 <= height - 88)
        }
        precondition(TimelineLayout.height(900, available: 600, tracks: 8, marks: false) == 456)
        precondition(TimelineLayout.height(0, available: 600, tracks: 8, marks: false) == 145)
        print("PASS five-track fit, resize bounds and compact rows")
        let source = NLESource(url: URL(fileURLWithPath: "/synthetic.mov"), duration: 100)
        let a = NLEClip(sourceID: source.id, start: 20, sourceIn: 10, sourceOut: 40)
        let b = NLEClip(sourceID: source.id, start: 52, sourceIn: 12, sourceOut: 24)
        let c = NLEClip(sourceID: source.id, start: 70, sourceIn: 0, sourceOut: 10)
        let ids: Set<UUID> = [a.id, b.id]
        let clips = [a,b,c]
        precondition(TimelineLayout.bounds(a, from: 10, to: 55, source: source) == 0..<45)
        precondition(TimelineLayout.bounds(a, from: 9, to: 50, source: source) == nil)
        precondition(TimelineLayout.bounds(a, from: 20, to: 111, source: source) == nil)
        precondition(TimelineLayout.canMove(clips, ids: ids, by: 6, into: clips))
        precondition(!TimelineLayout.canMove(clips, ids: ids, by: 7, into: clips))
        precondition(!TimelineLayout.canMove(clips, ids: ids, by: -21, into: clips))
        precondition(!TimelineLayout.canMove(clips, ids: ids, by: .max, into: clips))
        print("PASS handles and selection sweep including a collision outside the grabbed clip")
        let axis = TimelineAxis(.gain, keys: [], base: 1)
        for gain in [0.0, 0.1, 0.5, 1, 2, 15, 16] {
            precondition(abs(axis.value(axis.fraction(gain)) - gain) < 0.000001)
        }
        let k1 = NLEKeyframe(property: .gain, source: 10, value: 1)
        let k2 = NLEKeyframe(property: .gain, source: 30, value: 0.5)
        var audio = try TimelineKeys.replacing(nil, with: k1, on: a)
        audio = try TimelineKeys.replacing(nil, with: k2, on: audio)
        precondition(audio.animatedValue(.gain, at: 30) == 0.75)
        do {
            _ = try TimelineKeys.replacing(k1, with: k2, on: audio)
            preconditionFailure("overwrote a key")
        } catch TimelineKeys.Issue.collision {}
        let moved = NLEKeyframe(property: .gain, source: 20, value: 0.25)
        let updated = try TimelineKeys.replacing(k1, with: moved, on: audio)
        var seq = NLESequence(name: "Timeline", tracks: [.init(name: "A1", kind: .audio, clips: [audio])])
        try TimelineKeys.apply(audio, edited: updated, to: &seq)
        precondition(seq.tracks[0].clips[0].animatedValue(.gain, at: 30) == 0.25)
        do {
            try TimelineKeys.apply(audio, edited: updated, to: &seq)
            preconditionFailure("stale edit")
        } catch TimelineKeys.Issue.stale {}
        seq.tracks[0].locked = true
        do {
            try TimelineKeys.apply(updated, edited: audio, to: &seq)
            preconditionFailure("modified a locked track")
        } catch NLEProject.Failure.locked {}
        print("PASS gain curve, silence, collision, stale drag and locked audio")
        let plateau = try TimelineKeys.volumeInterval(a, from: 40, to: 25, gain: 0.125, shoulder: 1)
        precondition(plateau.keyframes?.count == 4)
        for t in Int64(20)..<50 {
            precondition(plateau.animatedValue(.gain, at: t) == ((25...40).contains(t) ? 0.125 : 1))
        }
        var reverse = audio
        reverse.reverse = true
        let reversed = try TimelineKeys.volumeInterval(reverse, from: 20, to: 49, gain: 0, shoulder: 1)
        precondition(reversed.keyframes?.count == 2 && reversed.animatedValue(.gain, at: 30) == 0)
        do {
            _ = try TimelineKeys.volumeInterval(a, from: 21, to: 50, gain: 1, shoulder: 1)
            preconditionFailure("Accepted an exclusive end as an included frame")
        } catch TimelineKeys.Issue.outOfRange {}
        print("PASS gain range with shoulders, reverse playback and exclusive end")
        var image = a
        image.keyframes = [.init(property: .x, source: 10, value: 0), .init(property: .x, source: 30, value: 40)]
        try TimelineKeys.translate(&image, dx: 10, dy: 0, at: 30, whole: false)
        precondition(image.animated(at: 30).x == 30 && image.animated(at: 20).x == 0)
        try TimelineKeys.translate(&image, dx: -10, dy: 15, at: 30, whole: true)
        precondition(image.animated(at: 30).x == 20 && image.animated(at: 20).x == -10 && image.y == 15)
        print("PASS composition updates at the playhead and across the path")
    }
}
