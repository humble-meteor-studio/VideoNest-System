// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum Audio70 {
    struct Issue: Error { let message: String }

    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }

    static func tone(_ url: URL, rate: Int, channels: Int, frequency: Double = 1000) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels))!
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let output = try AVAudioFile(forWriting: url, settings: settings)
        let count = AVAudioFrameCount(rate * 2)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        for i in 0..<Int(count) {
            let value = Float(0.1 * sin(2 * Double.pi * frequency * Double(i) / Double(rate)))
            for channel in 0..<channels { buffer.floatChannelData![channel][i] = value }
        }
        try output.write(from: buffer)
    }

    static func exercise(_ root: URL, rate: Int, channels: Int) async throws {
        let url = root.appending(path: "\(rate)-\(channels).wav")
        try tone(url, rate: rate, channels: channels)
        let source = NLESource(url: url, duration: NLETime.scale * 2, audioOnly: true)
        let settings = NLESettings(sampleRate: rate, channels: channels)
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let sequence = NLESequence(name: "Audio", settings: settings, tracks: [.init(name: "A1", kind: .audio, clips: [clip])])
        let project = NLEProject(sources: [source], sequences: [sequence])
        func mix(_ bus: NLEMastering?, live: Bool = false, range: Range<Int64>? = nil) throws -> NLEAudioMixer {
            var output = sequence
            output.mastering = bus
            return try NLEAudioMixer(project: project, sequence: output, range: range, live: live)
        }
        func samples(_ bus: NLEMastering?, live: Bool = false) async throws -> [Float] {
            let mixer = try mix(bus, live: live)
            var output = [Float]()
            while let block = try await mixer.nextSamples() { output += block }
            return output
        }
        let reference = try await mix(nil).measure()
        let expected = channels == 1 ? -23.0 : -20.0
        try check(reference.frames == Int64(rate * 2), "duration")
        try check(abs((reference.integratedLUFS ?? 0) - expected) < 0.1, "1 kHz loudness \(reference)")
        try check(abs((reference.samplePeakDB ?? 0) + 20) < 0.01, "sample peak")
        let tooShort = try await mix(nil, range: 0..<(NLETime.scale / 5)).measure()
        try check(tooShort.integratedLUFS == nil, "short window")
        let muted = try mix(nil, live: true)
        var silent = sequence
        silent.tracks[0].muted = true
        _ = try await muted.nextSamples(liveMix: .init(silent))
        let silence = try await muted.measure()
        try check(silence.integratedLUFS == nil && silence.samplePeakDB == nil, "silence")
        let gain = reference.normalizedTrim(target: -16, bus: NLEMastering())!
        let normalized = try await mix(.init(trimDB: gain)).measure()
        try check(abs((normalized.integratedLUFS ?? 0) + 16) < 0.05, "normalization")
        let capped = reference.normalizedTrim(target: 12, bus: NLEMastering())!
        try check(abs(capped - 19) < 0.01, "normalization headroom")
        print("PASS \(rate) Hz, \(channels) channels, loudness gates, trim, peak protection")
        let flat = try await samples(nil)
        let bypass = try await samples(.init(bypass: true, compressor: true, trimDB: 20))
        try check(flat == bypass, "bypass")
        let eq = try await samples(.init(presenceDB: 9))
        try check(eq.suffix(2048).max()! > 0.12, "equalizer")
        let compressed = try await samples(.init(compressor: true, thresholdDB: -36, ratio: 8))
        try check(compressed.suffix(2048).max()! < 0.04, "compressor")
        let bus = NLEMastering(lowCut: true, bassDB: -2, presenceDB: 6, airDB: 5, compressor: true,
                               thresholdDB: -22, ratio: 5, trimDB: 24, limiter: true, ceilingDB: -6)
        let preview = try await samples(bus, live: true)
        let written = try await samples(bus)
        try check(preview == written && preview.count == rate * channels * 2, "live vs offline")
        try check(abs(Double(written.map(abs).max()!) - pow(10, -6.0/20)) < 0.00001, "ceiling")
        var changed = project
        changed.sequences[0].mastering = bus
        let restored = try JSONDecoder().decode(NLEProject.self, from: JSONEncoder().encode(changed))
        try check(restored == changed, "master project round-trip")
        var history = try NLEHistory(project: project)
        try history.replace(changed)
        history.undo()
        try check(history.project == project, "undo")
        history.redo()
        try check(history.project == changed, "redo")
        changed.sequences[0].mastering?.ratio = 0
        do {
            try changed.validate()
            throw Issue(message: "invalid ratio accepted")
        } catch NLEProject.Failure.invalidSettings { }
        print("PASS \(rate) Hz, bypass, EQ, compressor, limiter, exact preview vs export mixer samples, persistence, undo and validation")
    }

    static func main() async throws {
        let temp = FileManager.default.temporaryDirectory.appending(path: "vn-master-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await exercise(temp, rate: 48000, channels: 2)
        try await exercise(temp, rate: 44100, channels: 1)
        fflush(nil)
    }
}
