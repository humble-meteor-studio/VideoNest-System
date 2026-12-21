// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

@main enum AudioChecks {
    struct Failure: Error { let message: String }

    static func main() async {
        do {
            try await exercise()
            try await studio9()
            print("PASS")
        } catch {
            print("FAIL", error)
            exit(1)
        }
    }

    static func exercise() async throws {
        let scale = NLETime.scale, step = scale / 48_000
        func source(_ name: String) -> NLESource {
            NLESource(url: URL(fileURLWithPath: name + ".wav"), duration: name == "C" ? scale * 3 : scale / 2)
        }
        let a = source("A"), b = source("B"), c = source("C")
        func sample(_ name: Int, _ frame: Int, _ channel: Int) -> Float {
            Float((frame * 13 + channel * 47 + name) % 251 - 125) / 256
        }
        func compare(_ actual: [Float], _ expected: [Float], _ label: String) throws {
            guard actual.count == expected.count else {
                throw Failure(message: "\(label) got \(actual.count) expected \(expected.count)")
            }
            if let i = actual.indices.first(where: { abs(actual[$0] - expected[$0]) > 0.000001 }) {
                throw Failure(message: "\(label) at \(i) got \(actual[i]) expected \(expected[i])")
            }
            print("PASS", label, actual.count, "values")
        }
        func render(_ sequence: NLESequence, range: Range<Int64>? = nil, buffers: Bool = false) async throws -> [Float] {
            let project = NLEProject(sources: [a, b, c], sequences: [sequence])
            try project.validate()
            let mixer = try NLEAudioMixer(project: project, sequence: sequence, range: range)
            var pcm: [Float] = []
            if buffers {
                while let buffer = try await mixer.nextBuffer() {
                    let count = buffer.sampleCount * sequence.settings.channels
                    guard (1...2048).contains(buffer.sampleCount),
                          buffer.presentationTimeStamp == CMTime(value: Int64(pcm.count / sequence.settings.channels),
                                                                 timescale: Int32(sequence.settings.sampleRate))
                    else { throw Failure(message: "Non-contiguous output PTS") }
                    var block = [Float](repeating: 0, count: count)
                    let copied = buffer.withUnsafeSampleBuffer { sample in
                        guard let data = sample.dataBuffer, data.dataLength == count * 4 else { return false }
                        return block.withUnsafeMutableBytes {
                            CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) == noErr
                        }
                    }
                    guard copied else { throw Failure(message: "Invalid output PCM") }
                    pcm += block
                }
            } else {
                while let block = try await mixer.nextSamples() { pcm += block }
            }
            return pcm
        }
        let sequence = NLESequence(name: "Stereo", tracks: [
            NLETrack(name: "A1", kind: .audio, clips: [
                NLEClip(sourceID: a.id, start: 17 * step, sourceIn: 123 * step, sourceOut: 8123 * step),
                NLEClip(sourceID: a.id, start: 9017 * step, sourceIn: 2000 * step,
                        sourceOut: 14_000 * step, duration: 6000 * step, gain: 0.5)
            ]),
            NLETrack(name: "A2", kind: .audio, clips: [
                NLEClip(sourceID: b.id, start: 3017 * step, sourceIn: 37 * step, sourceOut: 5037 * step, gain: 0.25),
                NLEClip(sourceID: a.id, start: 10_017 * step, sourceIn: 147 * step, sourceOut: 1147 * step)
            ])
        ])
        var stereo: [Float] = []
        for i in 0..<15_017 {
            for ch in 0..<2 {
                var value: Float = 0
                if (17..<8017).contains(i) { value += sample(65, 123 + i - 17, ch) }
                if (3017..<8017).contains(i) { value += sample(66, 37 + i - 3017, ch) * 0.25 }
                if i >= 9017 { value += sample(65, 2000 + (i - 9017) * 2, ch) * 0.5 }
                if (10_017..<11_017).contains(i) { value += sample(65, 147 + i - 10_017, ch) }
                stereo.append(value)
            }
        }
        try compare(try await render(sequence), stereo, "overlap, silence, repeated and simultaneous source, speed 2x")
        try compare(try await render(sequence, buffers: true), stereo, "writer blocks and timestamps")
        let excerpt = (5000 * step + 1)..<(11_001 * step + 1)
        try compare(try await render(sequence, range: excerpt, buffers: true),
                    Array(stereo[10_002..<22_004]), "excerpt rounded up, exclusive Out")
        let monoStep = scale / 44_100
        let mono = NLESequence(name: "Mono", settings: NLESettings(sampleRate: 44_100, channels: 1), tracks: [
            NLETrack(name: "A1", kind: .audio, clips: [
                NLEClip(sourceID: c.id, start: 0, sourceIn: 13 * monoStep,
                        sourceOut: 8013 * monoStep, duration: 16_000 * monoStep)
            ])
        ])
        var expected: [Float] = []
        for i in 0..<16_000 {
            let index = 13 + i / 2
            let l = sample(67, index, 0), r = sample(67, min(index + 1, 8012), 0)
            expected.append(i % 2 == 0 ? l : (l + r) / 2)
        }
        try compare(try await render(mono, buffers: true), expected, "mono 44.1 kHz, half speed, no read past Out")
        let converted = NLESequence(name: "Stereo at 48 kHz", tracks: [
            NLETrack(name: "A1", kind: .audio, clips: [
                NLEClip(sourceID: c.id, start: 0, sourceIn: 0, sourceOut: c.duration)
            ]),
            NLETrack(name: "V1", kind: .video, clips: [
                NLEClip(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: a.duration, duration: 4 * scale)
            ])
        ])
        let stereo48 = try await render(converted)
        guard stereo48.count == 384_000, stereo48[288_000...].allSatisfy({ $0 == 0 }),
              stereo48[..<48_000].contains(where: { abs($0) > 0.1 }),
              stride(from: 0, to: 48_000, by: 2).allSatisfy({ stereo48[$0] == stereo48[$0 + 1] })
        else { throw Failure(message: "Resampling or silent timeline tail") }
        try compare(try await render(converted, range: (3379 * step)..<(15_375 * step)),
                    Array(stereo48[6758..<30_750]), "resampled excerpt matches the full render")
        try compare(try await render(converted, range: (99_379 * step)..<(111_375 * step)),
                    Array(stereo48[198_758..<222_750]), "resampled excerpt after a nonzero seek")
        // A varying waveform detects wrong seek offsets, repeated samples
        // and decoder discontinuities hidden by a constant-level meter test.
        for seq in [mono, sequence] {
            let input = NLEProject(sources: [a, b, c], sequences: [seq])
            let live = try NLEAudioMixer(project: input, sequence: seq, live: true)
            let original = try await render(seq)
            var cursor = 0
            let channels = seq.settings.channels
            var adjusted = seq
            adjusted.tracks[0].gain = 0.37
            adjusted.tracks[0].pan = -0.21
            let fader = try await render(adjusted)
            var muted = seq
            muted.tracks[0].muted = true
            let silence = try await render(muted)
            while cursor < original.count {
                let frame = cursor / channels
                let choice = frame < 2048 ? 0 : frame < 4096 ? 1 : frame < 6144 ? 2 : 0
                let snapshot = NLEAudioMixer.Faders([seq, adjusted, muted][choice])
                guard let block = try await live.nextSamples(liveMix: snapshot), !block.isEmpty,
                      cursor + block.count <= original.count else { throw Failure(message: "Live block size") }
                let expected = [original, fader, silence][choice]
                let ramp = [2048, 4096, 6144].contains(frame) ? 128 * channels : 0
                guard block.dropFirst(ramp).elementsEqual(expected[(cursor + ramp)..<(cursor + block.count)])
                else { throw Failure(message: "Live cursor mismatch at " + String(frame)) }
                cursor += block.count
            }
            print("PASS live PCM continuity through gain, pan, mute and restore", seq.settings.sampleRate, cursor)
        }
        let project = NLEProject(sources: [a, b, c], sequences: [converted])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await NLEAudioMixer(project: project, sequence: converted).nextSamples()
        }
        do {
            _ = try await cancelled.value
            throw Failure(message: "Cancellation ignored")
        } catch is CancellationError { print("PASS cancelled render") }
        var offline = project
        offline.sources[2].url = URL(fileURLWithPath: "gone.wav")
        do {
            _ = try await NLEAudioMixer(project: offline, sequence: converted).nextSamples()
        } catch {
            print("PASS missing source refused")
            return
        }
        throw Failure(message: "Missing source was silently rendered")
    }
}
