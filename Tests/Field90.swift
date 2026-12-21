// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum Field90 {
    static func main() async throws {
        let input = URL(fileURLWithPath: "pulse.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        tone.frameLength = 4800
        for i in 0..<4800 { tone.floatChannelData![0][i] = 0.25 }
        do {
            try AVAudioFile(forWriting: input, settings: format.settings).write(from: tone)
        }
        let source = NLESource(url: input, duration: NLETime.scale / 10)
        let route = MicRoute(name: "Field", azimuth: 0)
        for n in [6, 8] {
            let angles = n == 6 ? [-30,30,0,999,-110,110] : [-30,30,0,999,-90,90,-150,150]
            for angle in -180...180 {
                let v = route.surroundWeights(Double(angle), channels:n)!
                precondition(v[3] == 0 && abs((v*v).sum()-1) < 0.000001)
                if let index = angles.firstIndex(of: angle) { precondition(v[index] == 1) }
            }
            precondition(route.surroundWeights(-180,channels:n) == route.surroundWeights(180,channels:n))
            var clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
            var moving = route
            moving.azimuth = n == 6 ? -70 : 120
            clip.audio = NLEAudioSettings(studio: StudioSound(mapping: .manual, routes:[moving]))
            var seq = NLESequence(name:"Field", tracks:[NLETrack(name:"A1",kind:.audio,clips:[clip])])
            seq.settings.channels = n
            seq.settings.surround = true
            seq.settings.sampleRate = 48000
            let project = NLEProject(sources:[source], sequences:[seq])
            let copy = try JSONDecoder().decode(NLEProject.self, from: JSONEncoder().encode(project))
            try copy.validate()
            let output = URL(fileURLWithPath: "Field-\(n).wav")
            try await StudioWave.write(copy, sequence:copy.sequences[0], ranges:[0..<source.duration],
                                       target:.init(label:"Master",bits:32),to:output)
            let file = try AVAudioFile(forReading:output)
            let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:4800)!
            try file.read(into:buffer)
            let levels = (0..<n).map { buffer.floatChannelData![$0][2400] }
            print("WAV",n,levels)
            for i in 0..<n {
                let expected: Float = (n == 6 ? [0,4] : [5,7]).contains(i) ? 0.25 / sqrt(2.0) : 0
                precondition(abs(levels[i]-expected) < 0.00001)
            }
        }
        print("PASS 722 positions, LFE excluded, center, wrap, constant energy, JSON + 5.1 and 7.1 WAV readback")
    }
}
