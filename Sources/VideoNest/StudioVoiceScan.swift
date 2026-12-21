// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Draft-only evidence for a two-person interview. A 40 ms block contributes at
/// most one fundamental, never PCM, a name or an identity saved in the project.
actor StudioVoiceScan {
    private var window = [Float]()
    private var pitches = [Float]()
    private var levels = [Float]()
    private var accumulator: Float = 0
    private var samples = 0
    private var phase = 0
    private var weakWords = Set<UUID>()
    private let blockMS = 40

    func flag(_ ids: Set<UUID>) { weakWords.formUnion(ids) }

    func read(_ mono: [Float], rate: Int) {
        let size = 8000 * blockMS / 1000
        for sample in mono {
            samples += 1
            accumulator += sample
            phase += 8000
            if phase >= rate {
                phase -= rate
                window.append(accumulator / Float(samples))
                samples = 0
                accumulator = 0
                if window.count == size {
                    levels.append(window.reduce(0) { $0 + $1*$1 } / Float(size))
                    pitches.append(Self.pitch(window, rate: 8000))
                    window.removeAll(keepingCapacity: true)
                }
            }
        }
    }

    /// Normalized autocorrelation. Reject silence, aperiodic noise and weak
    /// matches. Prefer the shortest competitive period over an octave below.
    private static func pitch(_ signal: [Float], rate: Float) -> Float {
        let mean = signal.reduce(0,+) / Float(signal.count)
        let x = signal.map { $0 - mean }
        let lo = Int(rate / 360), hi = Int(rate / 72)
        let count = x.count - hi
        guard count > 0 else { return 0 }
        var a: Float = 0
        for i in 0..<count { a += x[i] * x[i] }
        guard a > 0.000003 * Float(count) else { return 0 }
        var correlations = [Float](repeating: 0, count: hi + 1)
        for lag in lo...hi {
            var b: Float = 0, cross: Float = 0
            for i in 0..<count {
                let v = x[i+lag]
                b += v * v
                cross += x[i] * v
            }
            if b > 0 { correlations[lag] = cross / sqrt(a * b) }
        }
        let threshold = max(0.65, (correlations.max() ?? 0) * 0.90)
        for lag in (lo+1)..<hi where correlations[lag] >= threshold &&
            correlations[lag] >= correlations[lag-1] && correlations[lag] > correlations[lag+1] {
            return rate / Float(lag)
        }
        return 0
    }

    /// Combine adjacent words before clustering to avoid treating every change
    /// in intonation as a new speaker. Keep exact source timestamps for cuts.
    func draft(_ cues: [NLEMark]) throws -> StudioInterview {
        var result = StudioInterview(cues)
        guard !cues.isEmpty else { return result }
        result.analysis = .uncertain
        let tick = Int64(blockMS) * StudioInterview.ms
        // Flag uncaptioned voiced runs, including the end of the recording.
        // Leave the transcript untouched until a person listens and types text.
        var cursor = 0
        for edge in 0...cues.count {
            try Task.checkCancellation()
            let stop = edge == cues.count ? pitches.count : min(pitches.count, max(0,Int(cues[edge].start / tick)))
            if stop - cursor >= 9 {
                var begin = cursor
                while begin < stop {
                    let end = min(begin + 125,stop)
                    // Unpitched or time-stretched speech can also rise above
                    // the local noise floor. These are review hints only.
                    let floor = max(0.00001, (levels[begin..<end].min() ?? 0) * 20)
                    let hits = (begin..<end).filter { pitches[$0] > 0 || levels[$0] > floor }
                    if hits.count >= 4, let first = hits.first, let last = hits.last {
                        let lo = Int64(max(begin,first-2)) * tick
                        let hi = Int64(min(end,last+3)) * tick
                        result.uncovered.append(lo..<hi)
                    }
                    begin = end
                }
            }
            if edge < cues.count {
                cursor = min(pitches.count, Int((cues[edge].end + tick - 1) / tick))
            }
        }
        var phrases = [(rows: Range<Int>, pitch: Float?, count: Int)]()
        var start = 0
        for i in cues.indices {
            try Task.checkCancellation()
            result.units[i].weakText = weakWords.contains(cues[i].id)
            result.units[i].weakVoice = true
            result.units[i].speaker = 0
            if i + 1 < cues.count {
                let gap = cues[i+1].start - cues[i].end
                if gap < 320 * StudioInterview.ms && cues[i].end - cues[start].start < 4 * NLETime.scale &&
                    !"!?。！？.".contains(cues[i].text.last ?? " ") { continue }
            }
            let lo = max(0, min(pitches.count, Int(cues[start].start / tick)))
            let hi = max(lo, min(pitches.count, Int(cues[i].end / tick)))
            let voiced = pitches[lo..<hi].filter { $0 > 0 }.sorted()
            phrases.append((start..<(i+1), voiced.count >= 3 ? voiced[voiced.count/2] : nil, voiced.count))
            start = i+1
        }
        let values = phrases.compactMap(\.pitch)
        guard var low = values.min(), var high = values.max(), high > low else { return result }
        for _ in 0..<8 {
            let split = sqrt(low * high)
            let a = values.filter { $0 < split }.sorted(), b = values.filter { $0 >= split }.sorted()
            guard !a.isEmpty, !b.isEmpty else { return result }
            low = a[a.count/2]
            high = b[b.count/2]
        }
        guard high > low * 1.32 else { return result }
        result.analysis = .twoGroups
        let split = sqrt(low * high)
        let firstHigh = values[0] >= split
        var speaker = 0
        for phrase in phrases {
            var uncertain = true
            if let pitch = phrase.pitch {
                speaker = (pitch >= split) == firstHigh ? 0 : 1
                uncertain = phrase.count < 5 || abs(log(pitch / split)) < 0.10 ||
                    abs(log(pitch / (pitch >= split ? high : low))) > 0.20
            }
            for i in phrase.rows {
                result.units[i].speaker = speaker
                result.units[i].weakVoice = uncertain
            }
        }
        return result
    }
}
