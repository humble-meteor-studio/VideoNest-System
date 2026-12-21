// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// Use a local synthesized, mono 48 kHz speech WAV and a new output directory.
/// Measure voiced PCM separately from leading and trailing steady fan noise.
@main enum Studio9Speech {
    static func pcm(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading:url)
        guard f.processingFormat.sampleRate == 48000, f.processingFormat.channelCount == 1,
              f.length > 48000, f.length < 60*48000,
              let b = AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:UInt32(f.length)) else {
            throw StudioWave.Failure.format
        }
        try f.read(into:b)
        return Array(UnsafeBufferPointer(start:b.floatChannelData![0],count:Int(b.frameLength)))
    }
    static func main() async throws {
        let args = CommandLine.arguments
        let url = URL(fileURLWithPath:args[1])
        let dir = URL(fileURLWithPath:args[2],isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let raw = try pcm(url)
        let peak = raw.map(abs).max()!
        guard peak > 0 else { throw StudioWave.Failure.missing }
        let count = (raw.count/48000+5)*48000
        var clean = [Float](repeating:0,count:count)
        for i in raw.indices { clean[96000+i] = raw[i]*0.55/peak }
        let fmt = AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let buf = AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:UInt32(count))!
        buf.frameLength = UInt32(count)
        var rng: UInt64 = 98123
        var wind: Float = 0
        for i in 0..<count {
            let w = 2*Double.pi*Double(i)/48000
            rng = rng &* 6364136223846793005 &+ 1
            let hiss = Float(rng >> 40)/8388608-1
            wind += 0.045*(hiss-wind)
            let motor = Float(0.018*sin(50*w)+0.01*sin(100*w)+0.008*sin(150*w))
            buf.floatChannelData![0][i] = clean[i]+motor+wind*0.11+hiss*0.007
        }
        let input = dir.appendingPathComponent("fan-source.wav")
        let f = try AVAudioFile(forWriting:input,settings:[AVFormatIDKey:kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey:24,AVSampleRateKey:48000,AVNumberOfChannelsKey:1])
        try f.write(from:buf)
        f.close()
        let end = Int64(count/48000)*NLETime.scale
        let source = NLESource(url:input,duration:end)
        let clip = NLEClip(sourceID:source.id,start:0,sourceIn:0,sourceOut:end)
        let mic = NLETrack(name:"Mic",kind:.audio,clips:[clip])
        var seq = NLESequence(name:"Speech vs fan",tracks:[mic])
        seq.settings.channels = 1
        let config = StudioSound(voice:0.45,denoise:0.75,deEss:0.12,wind:true,hum:50)
        let pause = Array(48000..<96000) + Array(count-48000..<count)
        let voice = clean.indices.filter { abs(clean[$0]) > 0.04 }
        var originalNoise = 0.0, originalVoice = 0.0
        for enhanced in [false,true] {
            if enhanced { seq.tracks[0].clips[0].audio = .init(studio:config) }
            let project = NLEProject(sources:[source],sequences:[seq])
            let file = dir.appendingPathComponent(enhanced ? "After.wav" : "Before.wav")
            try await StudioWave.write(project,sequence:seq,ranges:[0..<end],target:AudioWaveTarget.targets(seq)[0],to:file)
            let samples = try pcm(file)
            guard samples.count == count, samples.allSatisfy(\.isFinite) else { throw StudioWave.Failure.length }
            func level(_ indices:[Int]) -> Double {
                10*log10(indices.reduce(0.0) { $0 + Double(samples[$1]*samples[$1]) }/Double(indices.count))
            }
            let noiseDB = level(pause), voiceDB = level(voice)
            print(file.lastPathComponent,count,"samples. Fan dBFS",noiseDB,"voiced dBFS",voiceDB)
            if enhanced {
                let improvement = originalNoise-noiseDB
                let change = voiceDB-originalVoice
                print("Noise reduction dB",improvement,"voice sample change dB",change)
                guard improvement > 3, abs(change) < 6 else { throw StudioWave.Failure.clipped }
                print("PASS synthetic speech and fan")
            } else { originalNoise = noiseDB; originalVoice = voiceDB }
        }
    }
}
