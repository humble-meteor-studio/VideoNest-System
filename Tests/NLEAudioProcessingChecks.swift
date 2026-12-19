// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum AudioProcessingChecks {
    struct Failure: Error { let message: String }
    static let step = NLETime.scale / 48_000
    static let length = 2*NLETime.scale
    static let steady = source("steady"), music = source("music"), voice = source("voice")
    static let mono = source("mono"), noise = source("noise"), high = source("high"), ramp = source("ramp")
    static func source(_ label: String) -> NLESource {
        NLESource(url: URL(fileURLWithPath: label + ".wav").absoluteURL, duration: length, audioOnly: true)
    }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func row(_ source: NLESource, _ settings: NLEAudioSettings = .init(),
                    gain: Double = 1, pan: Double? = nil) -> NLETrack {
        var clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: length, gain: gain)
        clip.audio = settings
        return NLETrack(name: source.url.lastPathComponent, kind: .audio, clips: [clip], pan: pan)
    }
    static func render(_ tracks: [NLETrack], channels: Int = 2, interval: Range<Int64>? = nil,
                       buffers: Bool = false) async throws -> [Float] {
        let seq = NLESequence(name: "Audio", settings: .init(channels: channels), tracks: tracks)
        let project = NLEProject(sources: [steady, music, voice, mono, noise, high, ramp], sequences: [seq])
        try project.validate()
        let mixer = try NLEAudioMixer(project: project, sequence: seq, range: interval)
        var pcm = [Float]()
        if buffers {
            while let block = try await mixer.nextBuffer() {
                let stamp = CMTime(value: Int64(pcm.count/channels), timescale: 48_000)
                try check(block.presentationTimeStamp == stamp, "writer timestamps")
                var values = [Float](repeating: 0, count: block.sampleCount * channels)
                let ok = block.withUnsafeSampleBuffer { sample in
                    guard let data = sample.dataBuffer, data.dataLength == values.count * 4 else { return false }
                    return values.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) == noErr
                    }
                }
                try check(ok, "block layout")
                pcm += values
            }
        } else {
            while let samples = try await mixer.nextSamples() {
                let peaks = await mixer.peaks
                try check(peaks.count == channels, "meter channel count")
                for channel in peaks.indices {
                    let actual = stride(from: channel, to: samples.count, by: channels).map { abs(samples[$0]) }.max()
                    try check(peaks[channel] == actual, "meter does not match output")
                }
                pcm += samples
            }
        }
        return pcm
    }
    static func main() async {
        do { try await run(); print("PASS all") }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        // Synthetic isolated left and right sources; verify the tap before
        // mastering, including explicit mono and settled pan/mute/solo.
        let toneL = source("left1000"), toneR = source("right500")
        let left = row(toneL), right = row(toneR)
        print("Isolated tones · left 1000 Hz, right 500 Hz · post-fader L/R per track, then master")
        var seq = NLESequence(name: "Stereo", settings: .init(channels: 2), tracks: [left, right])
        seq.mastering = NLEMastering(trimDB: 20 * log10(2))
        func inspect(_ sequence: NLESequence, _ l: [Float]?, _ r: [Float]?, _ master: [Float]) async throws {
            let project = NLEProject(sources: [toneL, toneR, mono], sequences: [sequence])
            let mixer = try NLEAudioMixer(project: project, sequence: sequence,
                                          range: (24000 * step)..<(26000 * step), live: true)
            _ = try await mixer.nextSamples()
            let stems = await mixer.trackChannelPeaks
            let bus = await mixer.peaks
            try check(stems[sequence.tracks[0].id] == l, "left stem")
            try check(stems[sequence.tracks[1].id] == r, "right stem")
            try check(bus == master, "master sum")
            print("PASS channel taps", stems[sequence.tracks[0].id] ?? [], stems[sequence.tracks[1].id] ?? [], bus)
        }
        try await inspect(seq, [0.125, 0], [0, 0.125], [0.25, 0.25])
        seq.tracks[0].pan = 0.5
        seq.tracks[1].gain = 0.25
        try await inspect(seq, [0.0625, 0], [0, 0.03125], [0.125, 0.0625])
        seq.tracks[1].solo = true
        try await inspect(seq, nil, [0, 0.03125], [0, 0.0625])
        seq.tracks[1].muted = true
        try await inspect(seq, nil, nil, [0, 0])
        seq.settings.channels = 1
        seq.tracks = [row(mono), NLETrack(name: "Empty", kind: .audio)]
        try await inspect(seq, [0.125], nil, [0.25])
        let over = try await render([row(steady, gain: 16)])
        try check(over[0] == 2 && over[1] == -1, "overload clamped")
        let one = try await render([row(mono, gain: 12)], channels: 1)
        try check(one.count == 96000 && one.allSatisfy { $0 == 1.5 }, "mono overload")
        print("PASS mono 1.5 and stereo +2/-1, measured maxima on every block")
        var setup = NLEAudioSettings()
        setup.pan = 0.5
        let pan = try await render([row(steady, setup, pan: -1)])
        try check(pan[0] == 0.0625 && pan[1] == 0, "combined pan")
        setup.pan = 0
        setup.offset = 4800*step
        setup.fadeIn = 4800*step
        setup.fadeOut = 2400*step
        let faded = row(steady, setup)
        let pcm = try await render([faded])
        try check(pcm.prefix(9600).allSatisfy { $0 == 0 } && pcm[9600] == 0 && pcm[14400] == 0.0625 &&
                  pcm[19200] == 0.125 && pcm[2*(95999-1200)] == 0.0625 && pcm.suffix(2).allSatisfy { $0 == 0 },
                  "offset or fade")
        let envelope = try await NLEWaveformCache().peaks(for: steady, clip: faded.clips[0], visible: 0..<length, columns: 200)
        try check(envelope.prefix(10).allSatisfy { $0 == 0 } && envelope[14] == 0.0625 && envelope[20] == 0.125, "envelope")
        setup = .init()
        setup.offset = -2400*step
        let early = try await render([row(ramp, setup)])
        try check(early[0] == Float(2400)/32768 && early.suffix(4800).allSatisfy { $0 == 0 }, "negative offset")
        print("PASS clip/track pan, fades, positive and negative offsets, waveform")
        setup = .init()
        setup.lowDB = 20*log10(2)
        let low = try await render([row(steady, setup)])
        try check(abs(low[96000] - 0.25) < 1e-6, "low shelf")
        setup = .init()
        setup.highDB = 20*log10(2)
        let top = try await render([row(high, setup)])
        try check(abs(top[96000]) > 0.19 && abs(top[96000]) < 0.25, "high shelf")
        setup = .init()
        setup.noiseReduction = true
        let gate = try await render([row(noise, setup)])
        try check(gate[96000] > 0 && gate[96000] < 0.00011, "quiet floor")
        setup = .init()
        setup.autoLevel = true
        setup.targetDB = 20*log10(0.25)
        let level = try await render([row(mono, setup)], channels: 1)
        try check(abs(level[48000] - 0.25) < 1e-6, "target RMS")
        print("PASS low and high shelves, noise attenuation, automatic level")
        var bed = NLEAudioSettings()
        bed.role = .music
        bed.duck = true
        bed.duckDB = 20*log10(0.25)
        var talk = NLEAudioSettings()
        talk.role = .voice
        let backing = row(music, bed), speech = row(voice, talk)
        let full = try await render([backing, speech])
        try check(full[1] == 0.125 && abs(full[48001] - 0.03125) < 1e-5 && full[48000] == 0.125 &&
                  abs(full[160001] - 0.125) < 1e-5, "duck attack, sustain or release")
        let swapped = try await render([speech, backing], buffers: true)
        try check(swapped == full, "track order or writer")
        var silent = speech
        silent.muted = true
        let mute = try await render([backing, silent])
        try check(mute[48001] == 0.125 && mute[48000] == 0, "muted speech triggered duck")
        print("PASS dialogue duck, release, track order, muted bypass and writer")
        setup.autoLevel = true
        setup.highDB = 5
        setup.lowDB = -4
        setup.noiseReduction = true
        setup.offset = 231*step
        setup.fadeOut = 18000*step
        let tracks = [backing, speech, row(ramp, setup)]
        let original = try await render(tracks)
        let requested = (56323*step)..<(90341*step)
        let part = try await render(tracks, interval: requested, buffers: true)
        let expected = Array(original[112646..<180682])
        let delta = zip(part, expected).map { abs($0 - $1) }.max()!
        try check(part.count == expected.count && delta < 1e-6, "seek with combined effects")
        print("PASS seek after 1 s against full render, max delta", delta)
    }
}
