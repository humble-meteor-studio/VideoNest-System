// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A positive offset places the first external sample later on the timeline.
/// Analyze a bounded excerpt of each selected input. No background scanning.
enum SequenceSyncSignal {
    static let rate = 48_000
    static let step = NLETime.scale / Int64(rate)
    static let window = 240 // 5 ms
    static let seconds = 32
    static let maxShift = 15 * rate / window

    struct Estimate: Sendable {
        let offset: Int64
        let correlation: Double
        let refined: Bool
        var offsets: [Int64?] = []
    }

    @concurrent static func estimate(reference: NLEClip, original: NLESource,
                                     external: NLEClip, recording: NLESource) async throws -> Estimate? {
        let x = try await samples(reference, original)
        let y = try await samples(external, recording)
        guard var result = try align(x,y) else { return nil }
        let remaining = min(reference.duration,external.duration) - Int64(seconds)*NLETime.scale
        if remaining > Int64(seconds)*NLETime.scale {
            result.offsets = [result.offset]
            for t in [remaining/2,remaining] {
                try Task.checkCancellation()
                let a = try await samples(reference,original,start:t)
                let b = try await samples(external,recording,start:t)
                result.offsets.append(try align(a,b)?.offset)
            }
        }
        return result
    }

    private static func samples(_ clip: NLEClip, _ source: NLESource, start: Int64 = 0) async throws -> [Float] {
        // Preserve the chosen stream and speed, independent of track effects,
        // mixer levels and monitoring state.
        var raw = NLEClip(sourceID: source.id, start: 0, sourceIn: clip.sourceIn,
                          sourceOut: clip.sourceOut, duration: clip.duration)
        raw.audioIndex = clip.audioIndex
        let sequence = NLESequence(name: "Sync", settings: .init(sampleRate: rate, channels: 1),
                                   tracks: [.init(name: "Probe", kind: .audio, clips: [raw])])
        let project = NLEProject(sources: [source], sequences: [sequence])
        let end = min(raw.duration, start + Int64(seconds) * NLETime.scale)
        let mixer = try NLEAudioMixer(project: project, sequence: sequence, range: start..<end)
        var samples = [Float]()
        while let block = try await mixer.nextSamples() {
            try Task.checkCancellation()
            samples.append(contentsOf: block)
        }
        return samples
    }

    private static func envelope(_ data: [Float]) throws -> [Float] {
        var result = [Float]()
        for bin in 0..<(min(data.count, rate * seconds) / window) {
            try Task.checkCancellation()
            var sum = 0.0
            let start = bin * window
            for i in start..<(start + window) { sum += Double(data[i]) * Double(data[i]) }
            result.append(Float(sqrt(sum / Double(window))))
        }
        return result
    }

    private static func score(_ x: [Float], _ y: [Float], shift: Int, stride: Int = 1) -> Double {
        var a = max(0, shift), b = max(0, -shift)
        let end = min(x.count, y.count + shift)
        var n = 0.0, sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        while a < end {
            let u = Double(x[a]), v = Double(y[b])
            n += 1
            sx += u
            sy += v
            xx += u * u
            yy += v * v
            xy += u * v
            a += stride
            b += stride
        }
        guard n > 1 else { return 0 }
        let vx = xx - sx * sx / n, vy = yy - sy * sy / n
        guard vx > n * 1e-10, vy > n * 1e-10 else { return 0 }
        return min(1, (xy - sx * sy / n) / sqrt(vx * vy))
    }

    static func align(_ reference: [Float], _ external: [Float]) throws -> Estimate? {
        let x = try envelope(reference), y = try envelope(external)
        let required = max(rate / window / 2, min(x.count, y.count) / 2)
        guard min(x.count, y.count) >= required else { return nil }
        var values = [(shift: Int, score: Double)]()
        for shift in (-min(maxShift, y.count - required))...min(maxShift, x.count - required) {
            try Task.checkCancellation()
            values.append((shift, score(x, y, shift: shift)))
        }
        guard let best = values.max(by: { $0.score < $1.score }), best.score > 0.45 else { return nil }
        // Reject repetitive/ambiguous material rather than confidently aligning
        // another beat of the same pattern.
        let alternate = values.filter { abs($0.shift - best.shift) > 10 }.map(\.score).max() ?? 0
        guard best.score - alternate > 0.06 else { return nil }
        let center = best.shift * window
        let limit = maxShift * window
        var sampleBest = (shift: center, score: 0.0)
        // Refine on the original samples, spaced to bound CPU and retain broad
        // coverage of the excerpt. A phase-inverted recording is still in sync.
        let stride = max(1, min(reference.count, external.count) / 8192)
        for shift in max(-limit, center - window)...min(limit, center + window) {
            try Task.checkCancellation()
            let strength = abs(score(reference, external, shift: shift, stride: stride))
            if strength > sampleBest.score { sampleBest = (shift, strength) }
        }
        let refined = sampleBest.score > 0.65
        return Estimate(offset: Int64(refined ? sampleBest.shift : center) * step,
                        correlation: best.score, refined: refined)
    }
}
