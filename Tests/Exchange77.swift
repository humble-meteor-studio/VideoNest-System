// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum Exchange77 {
    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL, profile = cwd.appending(path: "profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path,
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == cwd.appending(path:"home").path else { exit(2) }
        let url = cwd.appending(path: "Räven & #1.mov")
        let src = try await NLEImport.scan(url)
        let settings = NLESettings(width: 320, height: 180, fpsNumerator: 30000, fpsDenominator: 1001)
        let tick = settings.frameDuration!, link = UUID()
        var a = NLEClip(sourceID: src.id, start: 5*tick, sourceIn: 4*tick, sourceOut: 24*tick, linkID: link)
        a.name = "Ö & <\"3\">"
        let b = NLEClip(sourceID: src.id, start: 7*tick, sourceIn: 12*tick, sourceOut: 24*tick)
        var c = NLEClip(sourceID: src.id, start: 5*tick, sourceIn: 4*tick, sourceOut: 24*tick, linkID: link)
        c.audio = .init(role:.voice)
        var d = NLEClip(sourceID: src.id, start: 10*tick + 735, sourceIn: 0, sourceOut: 7*tick)
        d.audio = .init(role:.music)
        let e = NLEClip(sourceID: src.id, start: 28*tick, sourceIn: 25*tick, sourceOut: 27*tick)
        let seq = NLESequence(name:"Assembly", settings: settings, tracks:[
            .init(name:"V1",kind:.video,clips:[a,e]),
            .init(name:"V2",kind:.video,clips:[b]),
            .init(name:"A1",kind:.audio,clips:[c]),
            .init(name:"A2",kind:.audio,clips:[d],muted:true),
            .init(name:"V3",kind:.video)])
        let project = NLEProject(sources:[src],sequences:[seq])
        let store = NLEDocumentStore(directory: profile)
        func reject(_ text: String, _ format: SequenceExchange) {
            do { _ = try format.read(Data(text.utf8)); fatalError("accepted unsupported input") } catch {}
        }
        for format in [SequenceExchange.otio,.fcpxml] {
            let output = try format.prepare(project, sequenceID: seq.id)
            let dest = cwd.appending(path: "cuts." + format.rawValue)
            try await format.export(output,snapshot:project,sequenceID:seq.id,to:dest,movie:format == .fcpxml)
            do { try await format.export(output,snapshot:project,sequenceID:seq.id,to:dest,movie:false);fatalError("wrote over a file") }
            catch {}
            let draft = try await SequenceExchange.load(dest)
            var back = try draft.project()
            precondition(back.id != project.id && back.sources.count == 1 && back.sources[0].url == url)
            back.sources[0] = try await SequenceExchange.resolve(back.sources[0],at:url,tracks:draft.sequence.tracks)
            let saved = cwd.appending(path: format.rawValue + ".vnedit")
            _ = try store.save(back,to:saved)
            let loaded = try store.inspect(saved).project
            precondition(loaded == back)
            let sequence = loaded.sequences[0]
            precondition(sequence.duration == seq.duration && sequence.settings == settings && sequence.tracks.count == seq.tracks.count)
            for (row,copy) in zip(seq.tracks,sequence.tracks) {
                precondition(row.name == copy.name && row.kind == copy.kind && row.muted == copy.muted && row.clips.count == copy.clips.count)
                for (cut,clone) in zip(row.clips,copy.clips) {
                    precondition(cut.start == clone.start && cut.end == clone.end && cut.sourceIn == clone.sourceIn && cut.sourceOut == clone.sourceOut)
                    precondition(cut.name == clone.name && cut.audio?.role == clone.audio?.role)
                    precondition((clone.linkID != nil) == (format == .otio && cut.linkID != nil))
                }
            }
            let raw = String(decoding:output.data,as:UTF8.self)
            reject(raw.replacingOccurrences(of:"file:///",with:"https://example.invalid/"),format)
            reject(raw.replacingOccurrences(of:"file:///",with:"file://remote.invalid/"),format)
            reject(String(raw.prefix(100)),format)
            var altered = project
            altered.sequences[0].tracks[1].clips[0].reverse = true
            let simple = try format.prepare(altered,sequenceID:seq.id)
            let empty = try format.read(simple.data).sequence.tracks[1].clips
            precondition(empty.isEmpty && simple.report.contains("GAPS"))
            altered.sequences[0].tracks[0].clips[1].reverse = true
            do { _ = try format.prepare(altered,sequenceID:seq.id);fatalError("end changed") } catch {}
            if format == .fcpxml {
                reject(raw.replacingOccurrences(of:"<!DOCTYPE fcpxml>",with:"<!DOCTYPE fcpxml [<!ENTITY x SYSTEM 'file:///missing'>]>"),format)
                reject(raw.replacingOccurrences(of:"</gap>",with:"<transition duration=\"1s\"/></gap>"),format)
                reject(raw.replacingOccurrences(of:"1001/30000s",with:"1/0s"),format)
            } else {
                reject(raw.replacingOccurrences(of:"Gap.1",with:"Transition.1"),format)
                reject(raw.replacingOccurrences(of:"Clip.2",with:"Stack.1"),format)
            }
            print("PASS",format.rawValue,"5 tracks, empty lane, 29.97 exact, 1-sample offset, linked sound, role, gap, muted lane, save, reopen, source checks, non-overwrite and rejects")
        }
        let external = """
        <fcpxml version="1.10"><resources><format id="f" frameDuration="1001/24000s" width="1920" height="1080"/>
        <asset id="a" start="20s" hasVideo="1" hasAudio="1"><media-rep src="file:///absent/source.mov"/></asset>
        </resources><library><event><project name="External"><sequence format="f" tcStart="10s" duration="2s">
        <spine><asset-clip ref="a" offset="10s" start="21s" duration="2s">
        <asset-clip ref="a" lane="1" srcEnable="video" offset="22s" start="20s" duration="1s"/>
        </asset-clip></spine></sequence></project></event></library></fcpxml>
        """
        let ext = try SequenceExchange.fcpxml.read(Data(external.utf8))
        precondition(ext.sequence.tracks.count == 3 && ext.sequence.tracks[0].clips[0].sourceIn == NLETime.scale &&
                     ext.sequence.tracks[1].clips[0].start == NLETime.scale && ext.sequence.settings.fpsNumerator == 24000)
        let file = try ext.project().sources[0]
        do { _ = try await SequenceExchange.resolve(file,at:url,tracks:ext.sequence.tracks); fatalError("accepted short replacement") }
        catch {}
        if ProcessInfo.processInfo.environment["VN_OTIO_READER"] != nil {
            let item = try await SequenceExchange.load(cwd.appending(path:"external.otio"))
            let frame = NLETime.scale * 1001 / 24000
            precondition(item.sequence.tracks.count == 2 && item.sequence.settings.frameDuration == frame)
            for track in item.sequence.tracks {
                let clip = track.clips[0]
                precondition(clip.start == frame*3 && clip.sourceIn == frame*5 && clip.duration == frame*12)
            }
            print("PASS independent OpenTimelineIO writer to Studio, A/V cuts, leading gap and nonzero source epoch")
        }
        try await NLEMedia.verify(src)
        print("PASS independent FCPXML fixture, connected offset, A/V split, 23.976, missing media, short replacement, unchanged input")
    }
}
