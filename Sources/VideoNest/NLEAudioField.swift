// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension MicRoute {
    /// Equal power between the two adjacent full-range speakers. The extra
    /// speakers at either end of the unwrapped ring keep ±180° continuous.
    func surroundWeights(_ degrees: Double, channels: Int) -> SIMD8<Float>? {
        guard (channels == 6 || channels == 8), (-180...180).contains(degrees) else { return nil }
        let ring: [(Double, Int)] = channels == 6
            ? [(-250,5), (-110,4), (-30,0), (0,2), (30,1), (110,5), (250,4)]
            : [(-210,7), (-150,6), (-90,4), (-30,0), (0,2), (30,1), (90,5), (150,7), (210,6)]
        for ((lo, a), (hi, b)) in zip(ring, ring.dropFirst()) where degrees <= hi {
            let phase = (degrees-lo) / (hi-lo) * (.pi / 2)
            var gain = SIMD8<Float>.zero
            gain[a] = degrees == hi ? 0 : Float(cos(phase))
            gain[b] = Float(sin(phase))
            return gain
        }
        return nil
    }
}
