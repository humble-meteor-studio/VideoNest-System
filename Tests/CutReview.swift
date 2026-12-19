// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum CutReviewTests {
    static func main() {
        func part(_ start: Int64, _ duration: Int64) -> NLEClip {
            NLEClip(sourceID: UUID(), start: start, sourceIn: 0, sourceOut: duration)
        }
        let overlay = part(8, 4)
        let first = NLETrack(name: "Main", kind: .video, clips: [part(0, 10), part(10, 5), part(19, 11)])
        let second = NLETrack(name: "Cutaway", kind: .video, clips: [overlay], locked: true)
        let audio = NLETrack(name: "Sound", kind: .audio, clips: [part(0, 17), part(17, 13)])
        let sequence = NLESequence(name: "Cuts", tracks: [first, audio, second])
        let auto = NLECutIndex(sequence, selection: [overlay.id], trackID: nil)
        precondition(auto.times == [8,12] && auto.layer == 2)
        let map = NLECutIndex(sequence, selection: [overlay.id], trackID: first.id)
        precondition(map.times == [10,15,19] && map.layer == 1)
        precondition(auto.incoming.isEmpty && auto.outgoing.isEmpty)
        precondition(map.incoming[10] == first.clips[1].id && map.outgoing[10] == first.clips[0].id)
        precondition(map.incoming[15] == nil && map.outgoing[19] == nil)
        precondition(NLECutIndex(sequence, selection: [], trackID: UUID()).times == map.times)
        for t in Int64(0)...30 {
            let c = map.cursor(at: t)
            precondition(c.previous == map.times.last { $0 < t })
            precondition(c.next == map.times.first { $0 > t })
            precondition(c.passed == map.times.filter { $0 <= t }.count)
        }
        let empty = NLECutIndex(.init(name: "Sound", tracks: [audio]), selection: [], trackID: nil)
        precondition(empty.times.isEmpty && empty.layer == nil && empty.cursor(at: 3).next == nil)
        let long = NLETrack(name: "Reel", kind: .video, clips: (0..<2000).map { part(Int64($0), 1) })
        let large = NLECutIndex(.init(name: "Long", tracks: [long]), selection: [], trackID: nil)
        precondition(large.times.count == 1999 && large.cursor(at: 1999).next == nil)
        print("PASS Cut Review · adjacency, gaps, track selection, endpoints, audio exclusion, 2,000 clips")
    }
}
