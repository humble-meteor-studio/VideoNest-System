// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

extension AudioChecks {
    static func studio9() async throws {
        let scale = NLETime.scale
        let a = NLESource(url:URL(fileURLWithPath:"A.wav"),duration:scale/2)
        var clip = NLEClip(sourceID:a.id,start:0,sourceIn:0,sourceOut:a.duration)
        var studio = StudioSound(mapping:.split, routes:[MicRoute(name:"L"),MicRoute(name:"R",mute:true)])
        clip.audio = NLEAudioSettings(studio:studio)
        let track = NLETrack(name:"Dialogue",kind:.audio,clips:[clip],audioBus:.dialogue)
        var sequence = NLESequence(name:"P06",tracks:[track])
        var project = NLEProject(sources:[a],sequences:[sequence])
        func mix(_ seq:NLESequence, _ range:Range<Int64>? = nil, wave:AudioWaveTarget? = nil) async throws -> [Float] {
            let mixer = try NLEAudioMixer(project:project,sequence:seq,range:range,wave:wave)
            var pcm = [Float]()
            while let block = try await mixer.nextSamples() { pcm += block }
            return pcm
        }
        let mic = try await mix(sequence)
        guard mic.count == 48000, mic[0] != 0, stride(from:0,to:mic.count,by:2).allSatisfy({mic[$0]==mic[$0+1]}) else {
            throw Failure(message:"Dual Mono")
        }
        print("PASS P02 Dual Mono centre & mute")
        var copy = track
        copy.id = UUID()
        copy.clips[0].id = UUID()
        copy.clips[0].audio?.role = .music
        copy.clips[0].audio?.duck = true
        copy.audioBus = .music
        sequence.tracks[0].clips[0].audio?.role = .voice
        sequence.tracks.append(copy)
        sequence.audioGroups = [.music:GroupMix(db:-6)]
        let full = try await mix(sequence)
        let music = try await mix(sequence,wave:.init(label:"Music",group:.music))
        let maxDiff = full.indices.reduce(Float.zero) { max($0,abs(full[$1]-mic[$1]-music[$1])) }
        guard maxDiff < 0.000001, abs(music[2000]) < abs(mic[2000])*0.5 else { throw Failure(message:"R13") }
        print("PASS R13 voice sidechain / sum error",maxDiff)
        sequence.tracks = [track]
        for n in [6,8] {
            sequence.settings.channels = n
            sequence.settings.surround = true
            sequence.settings.sampleRate = 96000
            sequence.tracks = []
            for ch in 0..<n {
                var route = track
                route.id = UUID()
                route.clips[0].id = UUID()
                route.gain = Double(ch+1)/10
                route.clips[0].audio?.studio?.routes[0].destination = ch
                sequence.tracks.append(route)
            }
            project.sequences = [sequence]
            try project.validate()
            let persisted = try JSONDecoder().decode(NLEProject.self,from:JSONEncoder().encode(project))
            let pcm = try await mix(persisted.sequences[0])
            guard pcm.count == n*48000, (0..<n).allSatisfy({abs(pcm[$0]-Float($0+1)*pcm[0])<0.00001}) else {
                throw Failure(message:"layout \(n)")
            }
            let split = scale/7
            let partial = try await mix(sequence,split..<a.duration)
            let first = Int(NLETime.sampleIndex(atOrAfter:split,rate:96000)!)
            guard partial.elementsEqual(pcm.dropFirst(first*n)) else { throw Failure(message:"96 kHz") }
            for b in [16,24,32] {
                let name = "P06-\(n)-\(b).wav"
                try await StudioWave.write(project,sequence:sequence,ranges:[0..<a.duration],
                                          target:.init(label:"Master", bits:b),to:URL(fileURLWithPath:name))
                print("PASS P06",name,pcm.count,"values")
            }
        }
        sequence.tracks = [track]
        sequence.settings = .init()
        studio.bands[2].db = 4
        studio.fx = [.init(kind:.echo)]
        sequence.tracks[0].clips[0].audio?.studio = studio
        sequence.mastering = NLEMastering(compressor:true)
        let filtered = try await mix(sequence)
        let cut = try await mix(sequence,(scale/3)..<a.duration)
        guard cut.elementsEqual(filtered.dropFirst(32000)), filtered != mic else { throw Failure(message:"P08") }
        print("PASS P08 EQ, compressor & echo vs dry, excerpt vs full")
        for kind in SoundFX.Kind.allCases {
            let rack = SoundRack(StudioSound(fx:[SoundFX(kind:kind)]),rate:48000)
            for i in 0..<24000 {
                guard rack.process(.init(repeating:i == 0 ? 1:0)).max().isFinite else { throw Failure(message:kind.rawValue) }
            }
        }
        print("PASS finite impulse outputs",SoundFX.Kind.allCases.count)
        let silent = [Float](repeating:0,count:48000)
        var random: UInt32 = 1
        let raw: [Float] = (0..<(48000*16)).map { i in
            if i%240 == 0 { random = random &* 1664525 &+ 1013904223 }
            return Float(random)/Float(UInt32.max)
        }
        guard try SequenceSyncSignal.align(raw,Array(raw.dropFirst(48000*7)))?.offset == scale*7,
              try SequenceSyncSignal.align(silent,silent) == nil else { throw Failure(message:"AS09") }
        print("PASS AS09 7s & silence")
    }
}
