// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum AudioSpeedChecks {
    struct Failure: Error { let message: String }
    static let step = NLETime.scale / 48_000
    static let length = 4*NLETime.scale
    static let tone = NLESource(url: URL(fileURLWithPath: "tone.wav").absoluteURL, duration: length, audioOnly: true)
    static let pulse = NLESource(url: URL(fileURLWithPath: "pulse.wav").absoluteURL, duration: length, audioOnly: true)

    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func clip(_ speed: Double, _ preserve: Bool, _ source: NLESource = tone) -> NLEClip {
        var clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: length,
                           duration: Int64((Double(length)/speed).rounded()))
        clip.preservePitch = preserve
        return clip
    }
    static func mixer(_ clips: [NLEClip], _ range: Range<Int64>?) throws -> NLEAudioMixer {
        let seq = NLESequence(name: "Speed", tracks: [.init(name: "A1", kind: .audio, clips: clips)])
        let project = NLEProject(sources: [tone, pulse], sequences: [seq])
        return try NLEAudioMixer(project: project, sequence: seq, range: range)
    }
    static func render(_ clips: [NLEClip], _ range: Range<Int64>? = nil, writer: Bool = false) async throws -> [Float] {
        let render = try mixer(clips, range)
        var pcm = [Float]()
        if writer {
            while let block = try await render.nextBuffer() {
                try check(block.presentationTimeStamp == CMTime(value: Int64(pcm.count/2), timescale: 48_000), "PTS")
                var values = [Float](repeating: 0, count: block.sampleCount*2)
                let ok = block.withUnsafeSampleBuffer { buffer in
                    guard let data = buffer.dataBuffer, data.dataLength == values.count*4 else { return false }
                    return values.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) == noErr
                    }
                }
                try check(ok, "output format")
                pcm += values
            }
        } else {
            while let samples = try await render.nextSamples() { pcm += samples }
        }
        try check(stride(from: 0, to: pcm.count, by: 2).allSatisfy { pcm[$0] == -pcm[$0+1] }, "lost stereo phase")
        return pcm
    }
    static func frequency(_ pcm: [Float], first: Int, last: Int) -> Double {
        var count = 0
        for frame in first..<last where pcm[frame*2] <= 0 && pcm[frame*2+2] > 0 { count += 1 }
        return Double(count*48_000)/Double(last-first)
    }
    static func main() async {
        do { try await run(); print("PASS all") }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let unity = try await render([clip(1, false)])
        for speed in [0.5, 0.75, 1, 1.25, 1.5, 2] {
            let item = clip(speed, true)
            let start = ProcessInfo.processInfo.systemUptime
            let values = try await render([item])
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let frames = values.count / 2
            let hz = frequency(values, first: 4800, last: frames-4800)
            print("speed", speed, "source_Hz 440 measured_Hz", hz, "frames", frames, "elapsed_s", elapsed)
            try check(frames == Int((item.duration + step - 1) / step) && abs(hz-440) < 2, "pitch or duration")
            if speed == 1 { try check(values == unity, "1× did not bypass processing") }
            let low = frames-17000, high = frames-5000
            let part = try await render([item], (Int64(low)*step)..<(Int64(high)*step), writer: true)
            try check(part == Array(values[low*2..<high*2]), "writer excerpt differs")
        }
        let plain = try await render([clip(2, false)])
        try check(abs(frequency(plain, first: 4800, last: 91200)-880) < 1, "2× without preserve pitch")
        var variable = clip(1, false)
        variable.ramp = 0.75
        let curve = try await render([variable])
        let early = frequency(curve, first: 12000, last: 36000)
        let late = frequency(curve, first: 156000, last: 180000)
        try check(abs(early-192.5) <= 3 && abs(late-687.5) <= 3 && curve.count == unity.count, "ramp")
        print("PASS natural speed and ramp frequencies", early, late)
        var backwards = clip(1, false)
        backwards.reverse = true
        let silence = try await render([backwards])
        let wave = try await NLEWaveformCache().peaks(for: tone, clip: backwards, visible: 0..<length, columns: 40)
        try check(silence.count == unity.count && silence.allSatisfy { $0 == 0 } && wave.allSatisfy { $0 == 0 }, "reverse")
        var next = clip(1, false)
        next.start = backwards.end
        let combined = try await render([backwards, next], (next.start - 16*step)..<(next.start + 16*step))
        try check(combined.prefix(32).allSatisfy { $0 == 0 } && combined.suffix(32) == unity.prefix(32), "reverse handoff")
        print("PASS reverse silence, waveform, frame-exact unity handoff")
        for speed in [0.5, 1.5, 2.0] {
            let prior = clip(speed, true)
            let stretched = try await render([prior])
            next.start = prior.end
            next.preservePitch = true
            let range = (next.start - 4097*step)..<(next.start + 4097*step)
            let edge = try await render([prior, next], range, writer: true)
            try check(edge == Array(stretched.suffix(8194)) + Array(unity.prefix(8194)), "pitch/unity handoff")
        }
        print("PASS 0.5×, 1.5× and 2× pitch to 1× sample-exact handoff")
        var short = clip(2, true)
        short.sourceOut = 120*step
        short.duration = 60*step
        do {
            _ = try await render([short])
            throw Failure(message: "too short for pitch accepted")
        } catch NLEAudioMixer.SpeedFailure.short {}
        variable.preservePitch = true
        backwards.preservePitch = true
        for unsupported in [clip(0.49, true), clip(2.01, true), variable, backwards] {
            do {
                _ = try mixer([unsupported], nil)
                throw Failure(message: "unsupported setting accepted")
            } catch NLEAudioMixer.SpeedFailure.pitch {}
        }
        var prior = clip(1, false)
        prior.sourceOut = length/2
        prior.duration = length/2
        prior.ramp = 0.25
        next.start = prior.end
        next.audioCrossfade = 1200*step
        do {
            _ = try mixer([prior, next], nil)
            throw Failure(message: "ramped outgoing crossfade accepted")
        } catch NLEAudioMixer.SpeedFailure.crossfade {}
        print("PASS unsupported pitch combinations and ramped outgoing fade rejected")
        let marker = clip(1.5, true, pulse)
        let clicks = try await render([marker])
        var worst = 0
        for i in 1...3 {
            let target = i*32000
            guard let actual = ((target-2400)..<(target+2400)).first(where: { abs(clicks[$0*2]) > 0.03 }) else {
                throw Failure(message: "lost pulse \(i)")
            }
            worst = max(worst, abs(actual-target))
        }
        print("PASS 1.5× transient timing worst_ms", Double(worst)/48)
        try check(worst <= 1920, "pulse timing")
    }
}
