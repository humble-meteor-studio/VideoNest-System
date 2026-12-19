// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum CrossfadeChecks {
    struct Failure: Error { let message: String }
    static let step = NLETime.scale / 48_000
    static let length = NLETime.scale
    static let a = NLESource(url: URL(fileURLWithPath: "out.wav").absoluteURL, duration: length, audioOnly: true)
    static let b = NLESource(url: URL(fileURLWithPath: "in.wav").absoluteURL, duration: length, audioOnly: true)

    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func plan(_ outgoing: NLEClip, _ incoming: NLEClip) -> NLEProject {
        let track = NLETrack(name: "Audio", kind: .audio, clips: [incoming, outgoing])
        let seq = NLESequence(name: "Fade", settings: .init(channels: 1), tracks: [track])
        return NLEProject(sources: [a,b], sequences: [seq])
    }
    static func mix(_ project: NLEProject, range: Range<Int64>? = nil, writer: Bool = false) async throws -> [Float] {
        try project.validate()
        let mixer = try NLEAudioMixer(project: project, sequence: project.sequences[0], range: range)
        var values = [Float]()
        if writer {
            while let block = try await mixer.nextBuffer() {
                let stamp = CMTime(value: Int64(values.count), timescale: 48_000)
                try check(block.presentationTimeStamp == stamp, "writer timing")
                var pcm = [Float](repeating: 0, count: block.sampleCount)
                let ok = block.withUnsafeSampleBuffer { buffer in
                    guard let data = buffer.dataBuffer, data.dataLength == pcm.count * 4 else { return false }
                    return pcm.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) == noErr
                    }
                }
                try check(ok, "writer PCM")
                values += pcm
            }
        } else {
            while let samples = try await mixer.nextSamples() { values += samples }
        }
        return values
    }
    static func refuse(_ project: NLEProject, _ why: String) throws {
        do {
            try NLEAudioMixer.validateCrossfades(project: project, sequence: project.sequences[0])
            throw Failure(message: why)
        } catch let error as NLEAudioMixer.CrossfadeFailure {
            try check(!error.localizedDescription.isEmpty, "no reason")
        }
    }
    static func main() async {
        do { try await run(); print("PASS all") }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let cut = 12_000 * step
        let d = 4800 * step
        let out = NLEClip(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: cut)
        var incoming = NLEClip(sourceID: b.id, start: cut, sourceIn: 100*step, sourceOut: 12100*step)
        incoming.audioCrossfade = d
        let project = plan(out, incoming)
        let full = try await mix(project)
        try check(full.count == 24000 && full[11999] == 0.25 && full[12000] == 0.125 &&
                  full[14400] == 0 && full[16800] == -0.125, "real post-Out samples")
        for frame in 12000..<16800 {
            let expected = 0.125 - 0.25 * Float(frame - 12000) / 4800
            try check(abs(full[frame] - expected) < 1e-6, "linear fade")
        }
        let entire = try await mix(project, writer: true)
        try check(entire == full, "writer/full")
        for i in [11999,12000,12001,13741,14400,16799,16800] {
            let t = Int64(i)*step
            let sample = try await mix(project, range: (t-1)..<(t+1), writer: true)
            try check(sample == [full[i]], "one-sample excerpt at \(i)")
        }
        let gap = try await mix(project, range: (cut+1)..<(cut+2), writer: true)
        try check(gap.isEmpty, "extra sample")
        print("PASS 4800-sample fade, actual post-Out signal, seven one-sample intervals, zero-sample interval")
        incoming.gain = 0
        incoming.keyframes = [.init(property: .gain, source: incoming.sourceIn, value: 0),
                              .init(property: .gain, source: incoming.sourceIn + d, value: 1)]
        let keyed = plan(out, incoming)
        let samples = try await mix(keyed)
        let written = try await mix(keyed, range: (cut + 1)..<(cut + d), writer: true)
        try check(samples[14400] == 0.03125 && samples[16800] == -0.125, "source-bound gain")
        try check(written == Array(samples[12001..<16800]), "animated excerpt")
        let peaks = try await NLEWaveformCache().peaks(for: b, clip: incoming, visible: cut..<(cut+d), columns: 1)
        try check(peaks == [0.03125], "waveform midpoint")
        print("PASS source-bound gain with zero static fader, waveform, animated writer excerpt")
        var fast = out
        fast.sourceOut = 2 * cut
        let fastPCM = try await mix(plan(fast, incoming))
        try check(fastPCM[14400] == samples[14400], "rate-scaled continuation")
        fast.sourceIn = 16_000*step
        fast.sourceOut = 40_000*step
        try refuse(plan(fast, incoming), "insufficient post-Out at 2x")
        var short = out
        short.sourceIn = 31_200*step
        short.sourceOut = 43_200*step
        let exact = plan(short, incoming)
        try NLEAudioMixer.validateCrossfades(project: exact, sequence: exact.sequences[0])
        var settings = NLEAudioSettings()
        settings.offset = -step
        short.audio = settings
        try refuse(plan(short, incoming), "offset overran source by one sample")
        var shortAudio = out
        shortAudio.sourceIn = length - cut
        shortAudio.sourceOut = length
        var longerMovie = plan(shortAudio, incoming)
        longerMovie.sources[0].duration = 2*length
        do {
            _ = try await mix(longerMovie)
            throw Failure(message: "audio shorter than movie")
        } catch NLEAudioMixer.CrossfadeFailure.material {
            print("PASS insufficient selected audio even when the movie has spare duration")
        }
        short = out
        short.duration -= step
        try refuse(plan(short, incoming), "gap")
        short = out
        short.frozenAt = 0
        try refuse(plan(short, incoming), "frozen")
        incoming.audioCrossfade = incoming.duration + 1
        try refuse(plan(out, incoming), "duration")
        print("PASS 2x rate, exact handle, insufficient source, offset, gap, frozen and overlong")
    }
}
