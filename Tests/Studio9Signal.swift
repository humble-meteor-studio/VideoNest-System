// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum Studio9Signal {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vn9-signals-\(UUID())",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let url = root.appendingPathComponent("stereo.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
        let tone = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000)!
        tone.frameLength = 48000
        for i in 0..<48000 {
            tone.floatChannelData![0][i] = Float(0.5*sin(2*Double.pi*1000*Double(i)/48000))
            tone.floatChannelData![1][i] = tone.floatChannelData![0][i]
        }
        let sink = try AVAudioFile(forWriting:url,settings:format.settings)
        try sink.write(from:tone)
        sink.close()
        let source = NLESource(url:url,duration:NLETime.scale)
        let clip = NLEClip(sourceID:source.id,start:0,sourceIn:0,sourceOut:NLETime.scale)
        var sequence = NLESequence(name:"guard",tracks:[NLETrack(name:"Stereo",kind:.audio,clips:[clip])])
        let project = NLEProject(sources:[source],sequences:[sequence])
        let mic = try await MicPreview.analyze(clip,source:source,count:2)
        guard mic.count == 2, mic[0].count > 2, mic[0] == mic[1],
              abs((mic[0].max() ?? 0)-0.5) < 0.001 else { throw StudioWave.Failure.length }
        print("PASS channel source peaks and envelope", mic[0].count, "bins")
        let baseline = try await NLEAudioMixer(project:project,sequence:sequence).measure()
        let decoded = try await AudioPeakMeter.readFile(url)
        guard let decoded, let value = baseline.integratedLUFS,
              abs(value+6.02) < 0.1, abs(decoded+6.02)<0.02 else { throw StudioWave.Failure.length }
        print("PASS 1 kHz stereo -6.02 dBFS",value,"LUFS",decoded,"dBTP")
        sequence.mastering = .init(trimDB:18,limiter:true,ceilingDB:-1,truePeakGuard:true)
        let guarded = try await NLEAudioMixer(project:project,sequence:sequence).measure()
        guard let peak = guarded.truePeakDB, peak <= -0.999 else { throw StudioWave.Failure.length }
        print("PASS ceiling -1 dBTP conservative guard",peak)
        var ride = SoundRide(control:.level)
        ride.record([.init(t:0,value:0),.init(t:100,value:6)],mode:.write,through:200)
        guard ride.read(50)==3 else { throw StudioWave.Failure.length }
        ride.record([.init(t:50,value:2)],mode:.touch,through:200)
        guard ride.read(50)==2, ride.read(200)==6 else { throw StudioWave.Failure.length }
        ride.record([.init(t:90,value:1)],mode:.latch,through:200)
        guard ride.read(200)==1 else { throw StudioWave.Failure.length }
        print("PASS write/touch/latch")
        var studio = StudioSound()
        studio.insert = .init(name:"Missing plug-in",manufacturer:0,subtype:0)
        sequence.tracks[0].clips[0].audio = .init(studio:studio)
        do {
            _ = try await NLEAudioMixer(project:project,sequence:sequence).nextSamples()
            throw StudioWave.Failure.length
        } catch is StudioInsert.Issue { print("PASS absent unit blocks rendering") }
        guard let unit = SoundInsert.choices().first(where:{ $0.manufacturer == kAudioUnitManufacturer_Apple && $0.subtype == kAudioUnitSubType_LowPassFilter }) else {
            print("SKIP Apple low pass unavailable")
            return
        }
        UserDefaults.standard.setVolatileDomain([unit.key:true],forName:UserDefaults.argumentDomain)
        studio.insert = unit
        sequence.tracks[0].clips[0].audio = .init(studio:studio)
        guard let block = try await NLEAudioMixer(project:project,sequence:sequence).nextSamples(),
              block.allSatisfy(\.isFinite),block.contains(where:{$0 != 0}) else { throw StudioWave.Failure.length }
        let controls = try await StudioInsert.controls(unit,rate:48000,channels:2)
        guard let cutoff = controls.first(where:{ $0.range.contains(120) && $0.range.upperBound >= 10000 }) else {
            throw StudioWave.Failure.missing
        }
        studio.insert?.settings = [.init(address:cutoff.id,identifier:cutoff.identifier,value:120)]
        let reopened = try JSONDecoder().decode(StudioSound.self,from:JSONEncoder().encode(studio))
        guard reopened == studio, reopened.valid else { throw StudioWave.Failure.format }
        sequence.tracks[0].clips[0].audio = .init(studio:reopened)
        let updated = try NLEAudioMixer(project:project,sequence:sequence)
        _ = try await updated.nextSamples()
        guard let changed = try await updated.nextSamples(), let newPeak = changed.map(abs).max(),
              newPeak < 0.2 else { throw StudioWave.Failure.clipped }
        print("PASS Apple AU",unit.name,"reopened 120 Hz",cutoff.name,"peak",newPeak)
        studio.insert?.settings?[0].value = 1e9
        sequence.tracks[0].clips[0].audio = .init(studio:studio)
        do {
            _ = try await NLEAudioMixer(project:project,sequence:sequence).nextSamples()
            throw StudioWave.Failure.format
        } catch is StudioInsert.Issue { print("PASS invalid saved parameter rejected") }
    }
}
