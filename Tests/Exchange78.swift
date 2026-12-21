// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum Exchange78 {
    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL, profile = cwd.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path,
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == cwd.appending(path:"home").path else { exit(2) }
        let src = try await NLEImport.scan(cwd.appending(path:"Stereo.wav"))
        let settings = NLESettings(width:320,height:180,fpsNumerator:30_000,fpsDenominator:1001)
        let sample: Int64 = 735
        let tick = settings.frameDuration!
        let a = NLEClip(sourceID:src.id,start:sample,sourceIn:0,sourceOut:3*tick)
        let b = NLEClip(sourceID:src.id,start:sample+3*tick,sourceIn:0,sourceOut:4*tick)
        let c = NLEClip(sourceID:src.id,start:12000*sample,sourceIn:0,sourceOut:12001*sample)
        let d = NLEClip(sourceID:src.id,start:0,sourceIn:0,sourceOut:9000*sample)
        let seq = NLESequence(name:"Återklang",settings:settings,tracks:[
            .init(name:"Röst",kind:.audio,clips:[b,a]),
            .init(name:"Musik",kind:.audio,clips:[c]),
            .init(name:"Excluded",kind:.audio,clips:[d],muted:true)
        ])
        func make(_ s: NLESequence) -> NLEProject { NLEProject(sources:[src],sequences:[s]) }
        func plan(_ s: NLESequence) throws -> StudioAAF { try StudioAAF(make(s),sequenceID:seq.id) }
        let output = try plan(seq), url = cwd.appending(path:"Audio",directoryHint:.isDirectory)
        try await output.export(to:url)
        precondition(output.report.contains("4 mono WAVs") && output.report.contains("24001 samples"))
        do { try await output.export(to:url);fatalError("overwrote destination") } catch {}
        var changed = seq
        changed.settings.sampleRate = 44_100
        do { _ = try plan(changed);fatalError("accepted wrong sample rate") } catch {}
        changed = seq
        changed.tracks[2].solo = true
        do { _ = try plan(changed);fatalError("exported muted solo") } catch {}
        changed = seq
        changed.tracks[1].solo = true
        let solo = try plan(changed)
        precondition(solo.report.contains("2 mono WAVs"))
        changed = seq
        changed.tracks[0].gain = 10
        let retry = cwd.appending(path:"Refused",directoryHint:.isDirectory)
        do { try await plan(changed).export(to:retry);fatalError("clipped") }
        catch { precondition(error.localizedDescription.contains("clip")) }
        let cancel = Task { try await output.export(to:retry) }
        cancel.cancel()
        do { try await cancel.value;fatalError("ignored cancel") } catch is CancellationError {}
        let contents = try FileManager.default.contentsOfDirectory(atPath:cwd.path)
        precondition(!contents.contains("Refused") && !contents.contains(where:{ $0.hasSuffix(".staging") }))
        var offline = make(seq)
        offline.sources[0].url = cwd.appending(path:"Missing.wav")
        let missing = try StudioAAF(offline, sequenceID:seq.id)
        do { try await missing.export(to:retry);fatalError("accepted offline media") } catch {}
        precondition(!FileManager.default.fileExists(atPath:retry.path))
        changed = seq
        changed.settings.fpsNumerator = 24_000
        changed.settings.surround = true
        changed.settings.channels = 6
        changed.tracks[0].solo = true
        let surround = try plan(changed)
        precondition(surround.report.contains("6 mono WAVs") && surround.report.contains("24000/1001"))
        let mix = cwd.appending(path:"Surround",directoryHint:.isDirectory)
        try await surround.export(to:mix)
        let labels = try String(contentsOf:mix.appending(path:"Transfer.txt"),encoding:.utf8)
        for (i,key) in ["L","R","C","LFE","Ls","Rs"].enumerated() {
            precondition(labels.contains("A001_C0\(i+1).wav · A1 Röst · \(key)\n"))
        }
        changed = seq
        changed.settings.signal = .hlg
        for format in [SequenceExchange.otio,.fcpxml] {
            let transfers = try format.prepare(make(changed),sequenceID:seq.id)
            precondition(transfers.report.contains("Rec.2100 HLG"))
            let sdr = try format.prepare(make(seq),sequenceID:seq.id)
            precondition(!sdr.report.contains("Rec.2100 HLG"))
        }
        try await NLEMedia.verify(src)
        print("PASS AAF render, 29.97, odd length, solo/mute, conflict, rate, clipping, cancellation, missing media, 23.976 surround labels, HLG reports")
    }
}
