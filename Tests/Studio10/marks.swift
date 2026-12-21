// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore
@main enum Marks77 {
    static func main() {
        var count = 0
        for reverse in [false,true] {
            for ramp: NLESpeedCurve? in [nil, .multi(Ramp77()), .multi(Ramp77()).slice(0.13,0.87)] {
                for duration: Int64 in [573,1543] {
                    var c = NLEClip(sourceID:UUID(), start:97, sourceIn:51, sourceOut:1053, duration:duration)
                    c.ramp = ramp
                    c.reverse = reverse
                    let times = (c.start..<c.end).map { c.sourceTime(at:$0)! }
                    for t: Int64 in stride(from:0,through:1100,by:7) {
                        let found = times.firstIndex { reverse ? $0 < t : $0 >= t } ?? times.count
                        precondition(c.markerBoundary77(t) == c.start + Int64(found))
                        count += 1
                    }
                    let shift = c.markerDelta77(from:c.start+7,to:c.start+duration/2)
                    precondition(reverse ? shift < 0 : shift > 0)
                    precondition(c.markerDelta77(from:c.start+duration/2,to:c.start+7) == -shift)
                }
            }
        }
        print("PASS",count,"mark boundaries versus rendered source ticks, forward and reverse, split curves, variable durations and drag direction")
    }
}
