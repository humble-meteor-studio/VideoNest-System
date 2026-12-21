// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// Read actual WAV samples back. Matching channels alone do not prove isolation.
@main enum Audio64 {
    static let d = NLETime.scale
    static let input = NLESource(url: URL(fileURLWithPath:"input.wav").absoluteURL, duration:5*d, audioOnly:true)
    static let impulse = NLESource(url: URL(fileURLWithPath:"impulse.wav").absoluteURL, duration:d/10, audioOnly:true)
    struct Failure: Error { let message: String }

    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func project(_ clip: NLEClip) -> NLEProject {
        let track = NLETrack(name:"Dialogue",kind:.audio,clips:[clip])
        return NLEProject(sources:[input],sequences:[NLESequence(name:"test",tracks:[track])])
    }
    static func write(_ p:NLEProject, _ name:String, _ span:Range<Int64>? = nil) async throws -> [[Float]] {
        try p.validate()
        let url = URL(fileURLWithPath:name+".wav")
        let s = p.sequences[0], range = span ?? 0..<s.duration
        try await StudioWave.write(p,sequence:s,ranges:[range],target:.init(label:"Master",bits:32),to:url)
        let file = try AVAudioFile(forReading:url)
        let expected = NLETime.sampleIndex(atOrAfter:range.upperBound,rate:48000)!
            - NLETime.sampleIndex(atOrAfter:range.lowerBound,rate:48000)!
        try check(file.length == expected && file.processingFormat.channelCount == 2, name+" length/layout")
        let b = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
        try file.read(into:b)
        try check(b.frameLength == file.length, name+" short read")
        return (0...1).map { Array(UnsafeBufferPointer(start:b.floatChannelData![$0],count:Int(file.length))) }
    }
    static func compare(_ pcm:[[Float]], _ full:[[Float]], from:Int, tolerance:Float = 0) throws -> Float {
        var err:Float = 0
        for c in 0...1 {
            try check(from+pcm[c].count <= full[c].count, "wrong sample count")
            for i in pcm[c].indices {
                let delta = abs(pcm[c][i]-full[c][from+i])
                try check(delta.isFinite, "non-finite sample")
                err = max(err, delta)
            }
        }
        try check(err <= tolerance, "sample error \(err) at offset \(from)")
        return err
    }
    static func main() async {
        do { try await run(); try await longTail(); try await modulation() }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        var clip = NLEClip(sourceID:input.id,start:0,sourceIn:0,sourceOut:d)
        var sound = StudioSound(mapping:.split, routes:[MicRoute(name:"L"),MicRoute(name:"R",mute:true)])
        for label in ["Mute-dry","Mute-Width","Solo-Width","Right-Width"] {
            if label == "Mute-Width" { sound.fx = [SoundFX(kind:.width, wet:1, amount:0)] }
            if label == "Solo-Width" { sound.routes[1].mute = false; sound.routes[0].solo = true }
            if label == "Right-Width" { sound.routes[0].solo = false }
            clip.audio = NLEAudioSettings(studio:sound)
            let pcm = try await write(project(clip),label)
            for channel in pcm {
                let peak = channel.map(abs).max()!
                try check(peak == (label == "Right-Width" ? 0.25 : 0), label+" leakage or wrong gain")
            }
        }
        print("PASS Dual Mono dry/width mute + solo peak 0 on both outputs, unmute peak 0.25")
        sound.fx = []
        sound.rides = [SoundRide(control:.level,keys:[.init(t:0,value:0),.init(t:d/2,value:-12)])]
        clip.audio = .init(studio:sound)
        let initial = project(clip)
        var history = try NLEHistory(project:initial)
        let original = try await write(initial,"Original")
        try history.apply(.split(clip.id,at:d/2))
        let split = try await write(history.project,"Split")
        let err = try compare(split,original,from:0)
        let peak = split[0][24000..<24480].map(abs).max()!
        try check(abs(peak - 0.25*Float(pow(10.0,-12.0/20))) < 1e-6, "wrong split level")
        history.undo()
        try check(history.project == initial, "undo")
        history.redo()
        let saved = try JSONDecoder().decode(NLEProject.self,from:JSONEncoder().encode(history.project))
        _ = try compare(try await write(saved,"Reopened"),original,from:0)
        print("PASS level after split",peak,"max error",err,"undo/redo and JSON")
        sound.fx = [SoundFX(kind:.distortion, wet:1, amount:0.2)]
        sound.rides?.append(SoundRide(control:.pan,keys:[.init(t:0,value:-1),.init(t:d,value:0.75)]))
        sound.rides?.append(SoundRide(control:.blend,keys:[.init(t:0,value:0.9),.init(t:d,value:0.1)]))
        clip.audio = .init(studio:sound)
        let combined = try await write(project(clip),"Combined")
        history = try NLEHistory(project:project(clip))
        try history.apply(.split(clip.id,at:d/4))
        let splitMid = try compare(try await write(history.project,"Between"),combined,from:0,tolerance:1e-6)
        history.undo()
        try history.apply(.trim(clip.id,from:d/4,to:d))
        let trimmed = try compare(try await write(history.project,"Trim",d/4..<d),combined,from:12000,tolerance:1e-6)
        let ranged = try clip.ranged(d/4,d)
        try check(ranged == history.project.sequences[0].tracks[0].clips[0],"advanced trim")
        let sliced = try clip.speedSlice(d/4,d)
        try check(sliced.audio == ranged.audio,"speed slice")
        print("PASS level/pan/blend between keys, simple/advanced trims and speed slice",splitMid,trimmed)
    }

    static func longTail() async throws {
        var clip = NLEClip(sourceID:impulse.id,start:0,sourceIn:0,sourceOut:impulse.duration)
        let delays = (0..<6).map { _ in SoundFX(kind:.delay,wet:1,amount:1) }
        clip.audio = .init(studio:StudioSound(fx:delays))
        let end = NLEClip(sourceID:input.id,start:7*d,sourceIn:0,sourceOut:d)
        let track = NLETrack(name:"Cue",kind:.audio,clips:[clip],audioBus:.sfx)
        let other = NLETrack(name:"End",kind:.audio,clips:[end])
        var sequence = NLESequence(name:"Long tail",tracks:[track,other])
        sequence.audioGroups = [.sfx: GroupMix(fx:[SoundFX(kind:.echo,wet:1,amount:1)])]
        sequence.audioReturn = SharedAudioReturn(enabled:true,kind:.delay,amount:1,db:0,sends:[.sfx:1])
        let p = NLEProject(sources:[input,impulse],sequences:[sequence])
        let full = try await write(p,"Long")
        // Six 425 ms delays feed the group's 425 ms echo, then the
        // parallel 425 ms delay. Second echo and return coincide.
        let step = 20400
        try check(full[0].prefix(7*step).allSatisfy { $0 == 0 }, "premature delay")
        try check(full[0][7*step] == 0.25 && abs(full[0][8*step]-0.3275)<1e-6,"tail oracle")
        let span = (3*d+1)..<(6*d+d/2)
        let part = try await write(p,"Tail",span)
        let e = try compare(part,full,from:144001)
        try check(part[0].map(abs).max()! > 0.32 && part[1].allSatisfy { $0 == 0 }, "empty tail or crosstalk")
        try check(sequence.audioLookback(for:clip,bus:.sfx) > 6*d, "missing dependency")
        var offline = p
        offline.sources[1].url = URL(fileURLWithPath:"missing.wav")
        let mixer = try NLEAudioMixer(project:offline,sequence:sequence,range:span)
        var refused = false
        do { _ = try await mixer.nextSamples() } catch { refused = true }
        try check(refused,"missing echo source accepted")
        var unrelated = p
        var early = clip
        early.id = UUID()
        early.audio = nil
        early.sourceID = UUID()
        var missing = impulse
        missing.id = early.sourceID
        missing.url = URL(fileURLWithPath:"unrelated.wav")
        unrelated.sources.append(missing)
        unrelated.sequences[0].tracks[1].clips.append(early)
        _ = try compare(try await write(unrelated,"Unrelated",span),full,from:144001)
        print("PASS six delays + group echo + return, 3.4 s peak",full[0][8*step],"excerpt max error",e,"missing source rejected, unrelated missing source ignored")
    }

    static func modulation() async throws {
        var clip = NLEClip(sourceID:input.id,start:0,sourceIn:0,sourceOut:5*d)
        clip.audio = .init(studio:StudioSound(fx:[SoundFX(kind:.chorus,wet:1,amount:0.42)]))
        var p = project(clip)
        p.sequences[0].tracks[0].audioBus = .music
        p.sequences[0].audioGroups = [.music:GroupMix(fx:[SoundFX(kind:.flanger)])]
        let full = try await write(p,"Modulated")
        let part = try await write(p,"Middle",4*d..<5*d)
        let error = try compare(part,full,from:192000,tolerance:1e-5)
        print("PASS clip/group modulation after nonzero seek, max error", error)
    }
}
