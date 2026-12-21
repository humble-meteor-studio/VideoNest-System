// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main struct StudioAdviceTests {
    static func main() {
        typealias E = StudioEvidence
        func pair(_ hint: E.Hint, _ positive: E, _ negative: E) {
            precondition(positive.suggestions.contains(hint), hint.rawValue)
            precondition(!negative.suggestions.contains(hint), hint.rawValue)
        }
        let movie = E(timeline: true, count: 2)
        pair(.quick, E(singleVideo: true, count: 1), movie)
        pair(.review, E(library: true, unreviewed: 10, count: 10), E(library: true, count: 10))
        pair(.start, E(picked: true, count: 2), E(count: 2))
        pair(.rough, E(count: 2), E(picked: true, count: 2))
        pair(.cameras, E(timeline: true, cameras: true, count: 2), movie)
        pair(.stills, E(stillsOnly: true, count: 4), E(count: 4))
        pair(.channels, E(timeline: true, microphones: true, hasAudio: true, count: 2), movie)
        pair(.captions, E(timeline: true, speech: true, hasAudio: true, count: 2), movie)
        pair(.dialogue, E(timeline: true, speech: true, captions: true, hasAudio: true, count: 2),
             E(timeline: true, hasAudio: true, count: 2))
        pair(.vertical, E(timeline: true, portrait: true, count: 2), movie)
        pair(.gap, E(timeline: true, gap: true, count: 2), movie)
        pair(.check, E(timeline: true, finishing: true, count: 2), movie)
        precondition(E(unavailable: true,picked: true,count: 2).suggestions == [.relink])
        precondition(E(picked: true, count: 2, plan: "Music Video").suggestions == [.start])
        precondition(E(timeline: true, exporting: true, canExport: true, count: 2).suggestions == [.output])
        print("PASS 12 paired guidance rules and 3 priority assertions")
    }
}
