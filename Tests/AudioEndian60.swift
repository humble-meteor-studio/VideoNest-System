// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum AudioEndianChecks {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let duration = 2 * NLETime.scale
        let cache = NLEWaveformCache()
        for input in [22050, 48000] {
            let aiff = try await NLEImport.scan(URL(fileURLWithPath: "\(input).aiff"))
            let wave = try await NLEImport.scan(URL(fileURLWithPath: "\(input).wav"))
            try check(aiff.audioOnly == true && aiff.duration == duration, "AIFF import")
            func clip(_ source: NLESource) -> NLEClip {
                NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: duration)
            }
            func render(_ source: NLESource, rate: Int, channels: Int) async throws -> [Float] {
                let seq = NLESequence(name: "Audio", settings: .init(sampleRate: rate, channels: channels),
                                      tracks: [.init(name: "A1", kind: .audio, clips: [clip(source)])])
                let project = NLEProject(sources: [source], sequences: [seq])
                try project.validate()
                let mixer = try NLEAudioMixer(project: project, sequence: seq)
                var output = [Float]()
                while let block = try await mixer.nextSamples() { output += block }
                return output
            }
            for (rate, channels) in [(44100, 1), (48000, 2)] {
                let a = try await render(aiff, rate: rate, channels: channels)
                let b = try await render(wave, rate: rate, channels: channels)
                try check(a.count == rate * 2 * channels && a.count == b.count, "length")
                try check(a.contains { abs($0) > 0.06 } && a.allSatisfy { abs($0) < 0.2 }, "amplitude")
                try check(zip(a, b).allSatisfy { abs($0 - $1) < 0.00001 }, "PCM samples")
                print("PASS AIFF", input, "vs WAV at", rate, "Hz", channels, "ch", a.count, "values")
            }
            let peaks = try await cache.peaks(for: aiff, clip: clip(aiff), visible: 0..<duration, columns: 20)
            let reference = try await cache.peaks(for: wave, clip: clip(wave), visible: 0..<duration, columns: 20)
            try check(peaks == reference && peaks[2] > 0.06 && peaks[9] == 0, "waveform")
            let a = try await DuplicateFingerprintAudio.read(AVURLAsset(url: aiff.url), duration: 2)
            let b = try await DuplicateFingerprintAudio.read(AVURLAsset(url: wave.url), duration: 2)
            guard let a, let b, let score = a.similarity(to: b, offset: 0, from: 0, through: 15) else {
                throw Failure(message: "missing signature")
            }
            try check(score >= 99, "signature")
            print("PASS waveform and duplicate audio similarity", score)
        }
        let movie = URL(fileURLWithPath: "tone.mov")
        let scan = try await SceneAnalysis.run(movie) { _ in }
        try check(scan.analysis.suggestions.contains { $0.kind == .quiet && $0.start < 0.75 && $0.end > 1.1 },
                  "scene silence")
        guard let stamp = CacheStamp(movie) else { throw Failure(message: "missing movie") }
        let plan = try await ClipExport.prepare([.init(url: movie, stamp: stamp, startSeconds: 0, endSeconds: 2)])
        let peaks = try await plan.peaks(bins: 20)
        print("Quick Edit peaks", peaks)
        try check(peaks.count == 20 && peaks[1] > 0.8 && peaks[9] < 0.002 &&
                  (0.24...0.26).contains(peaks[17] / peaks[1]), "quick edit peaks")
        print("PASS MOV big endian PCM, quiet detection and Quick Edit peaks")
    }
}
