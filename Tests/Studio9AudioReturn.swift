// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// R13 / P06. Independent sample oracle for one parallel delay. All stems
/// are read back from disk, including the wet-only and Direct exports.
@main enum Studio9AudioReturn {
    struct Issue: Error { let message: String }
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vn9-return-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let end = NLETime.scale/2
        let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
        var sources = [NLESource]()
        var tracks = [NLETrack]()
        for i in 0..<3 {
            let url = dir.appendingPathComponent("input-\(i).wav")
            let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:24000)!
            b.frameLength = 24000
            for n in 0..<24000 {
                let t = 2*Double.pi*Double(n)/48000
                b.floatChannelData![0][n] = i == 0 ? Float(sin(600*t)*0.12) : 0
                b.floatChannelData![1][n] = i == 1 && n < 18000 ? Float(sin(250*t)*0.4) : 0
                if i == 2 && n % 4000 == 0 { b.floatChannelData![0][n] = 0.25 }
            }
            let f = try AVAudioFile(forWriting:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey:24,AVSampleRateKey:48000,AVNumberOfChannelsKey:2])
            try f.write(from:b)
            f.close()
            let source = NLESource(url:url,duration:end)
            sources.append(source)
            var clip = NLEClip(sourceID:source.id,start:0,sourceIn:0,sourceOut:end)
            if i == 0 { clip.audio = .init(role:.music,duck:true) }
            if i == 1 { clip.audio = .init(role:.voice) }
            tracks.append(NLETrack(name:"Source \(i)",kind:.audio,clips:[clip],
                                   audioBus:i == 0 ? .music : i == 1 ? .dialogue : nil))
        }
        let originals = try sources.map { try Data(contentsOf:$0.url) }
        var sequence = NLESequence(name:"Shared FX",tracks:tracks)
        sequence.mastering = .init(trimDB:-6)
        sequence.audioGroups = [.dialogue:.init(db:-4),.music:.init(db:-3)]
        sequence.audioReturn = SharedAudioReturn(enabled:true,kind:.delay,amount:0,db:-6,direct:0.25,
                                                sends:[.music:0.4,.dialogue:0.7])
        let project = NLEProject(sources:sources,sequences:[sequence])
        try project.validate()
        let reopened = try JSONDecoder().decode(NLEProject.self,from:JSONEncoder().encode(project))
        guard reopened.sequences[0].audioReturn == sequence.audioReturn else { throw Issue(message:"JSON") }
        sequence = reopened.sequences[0]
        let targets = AudioWaveTarget.targets(sequence)
        guard targets.filter(\.isFXReturn).count == 1,targets.filter(\.isMaster).count == 1 else {
            throw Issue(message:"ambiguous target")
        }
        var stems = [String:[Float]]()
        for var target in targets where target.track == nil {
            target.bits = 32
            let url = dir.appendingPathComponent(target.label+".wav")
            try await StudioWave.write(reopened,sequence:sequence,ranges:[0..<end],target:target,to:url)
            let f = try AVAudioFile(forReading:url)
            let b = AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:24000)!
            try f.read(into:b)
            guard b.frameLength == 24000,b.format.channelCount == 2 else { throw Issue(message:"WAV length") }
            var pcm = [Float]()
            for n in 0..<24000 {
                pcm.append(b.floatChannelData![0][n])
                pcm.append(b.floatChannelData![1][n])
            }
            stems[target.label] = pcm
        }
        guard let music = stems["Music"], let voice = stems["Dialogue"], let direct = stems["Direct"],
              let wet = stems["FX Return"], let master = stems["Master"] else { throw Issue(message:"missing") }
        guard stride(from:1,to:music.count,by:2).allSatisfy({music[$0] == 0}),
              stride(from:0,to:voice.count,by:2).allSatisfy({voice[$0] == 0}),
              direct[0] == 0.25, wet.prefix(4320).allSatisfy({$0 == 0}),
              wet.map(abs).max()! > 0.05 else { throw Issue(message:"leakage or silence") }
        sequence.mastering = nil
        let premaster = try NLEAudioMixer(project:reopened,sequence:sequence)
        var full = [Float]()
        while let block = try await premaster.nextSamples() { full += block }
        guard full.count == 48000 else { throw Issue(message:"length") }
        var sumError:Float = 0, returnError:Float = 0, masterError:Float = 0
        let gain = Float(pow(10.0,-6.0/20))
        for i in full.indices {
            let sum = direct[i]+voice[i]+music[i]+wet[i]
            sumError = max(sumError,abs(sum-full[i]))
            masterError = max(masterError,abs(master[i]-sum*gain))
            if i >= 4320 {
                let j = i-4320
                let expected = (direct[j]*0.25 + voice[j]*0.7 + music[j]*0.4)*gain
                returnError = max(returnError,abs(expected-wet[i]))
            }
        }
        guard max(sumError,returnError,masterError)<0.000001 else {
            throw Issue(message:"group sum \(sumError) return \(returnError) master \(masterError)")
        }
        print("PASS R13/P06 5 stereo Float WAV files (24000 frames). Direct+Dialogue+Music+FX Return max error",sumError,
              "wet shift oracle",returnError,"master -6 dB",masterError)
        sequence.tracks[0].clips[0].audio?.duck = false
        let unducked = try NLEAudioMixer(project:reopened,sequence:sequence,wave:.init(label:"Music",group:.music))
        var unduckedPCM = [Float]()
        while let block = try await unducked.nextSamples() { unduckedPCM += block }
        guard abs(unduckedPCM[18210]) > abs(music[18210])*1.2 else { throw Issue(message:"ducking inactive") }
        print("PASS sidechain gain verified. No speech in music. No dry signal in return.")
        sequence.audioReturn = nil
        guard !AudioWaveTarget.targets(sequence).contains(where:\.isFXReturn) else { throw Issue(message:"stale routing") }
        let missing = dir.appendingPathComponent("stale.wav")
        do {
            try await StudioWave.write(reopened,sequence:sequence,ranges:[0..<end],target:.init(label:"FX Return",fxReturn:true),to:missing)
            throw Issue(message:"stale target accepted")
        } catch StudioWave.Failure.missing {}
        guard !FileManager.default.fileExists(atPath:missing.path),
              try sources.map({ try Data(contentsOf:$0.url) }) == originals else { throw Issue(message:"changed files") }
        print("PASS stale return refused without file creation, three original WAVs byte-identical")
    }
}
