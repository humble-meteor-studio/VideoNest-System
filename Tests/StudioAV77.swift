// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation
import Speech

@main @MainActor enum StudioAV77 {
    static let unit = NLETime.scale, ms = NLETime.scale/1000, frame = NLETime.scale/25
    static let root = URL.currentDirectory().standardizedFileURL
    struct Fault: Error { let note: String }
    static func check(_ ok: Bool, _ why: String) throws { if !ok { throw Fault(note: why) } }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }
    static func exercise() async throws {
        let profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { throw Fault(note:"Use StudioAV77.sh") }
        var media = [NLESource]()
        for file in ["A.mov","B.mov","C.mov","master.wav"] { media.append(try await NLEImport.scan(root.appending(path:file))) }
        let base = NLESequence(name:"Source",settings:.init(width:320,height:180),tracks:[
            NLETrack(name:"V1",kind:.video), NLETrack(name:"A1",kind:.audio)])
        var project = NLEProject(sources:media,sequences:[base],activeSequenceID:base.id)
        let angles = media.prefix(3).enumerated().map { n,m in NLECameraAngle(id:m.id,offset:n == 1 ? -80*ms : 0) }
        func raw(_ n:Int) -> NLEClip { .init(sourceID:media[n].id,start:0,sourceIn:0,sourceOut:media[n].duration) }
        for i in [1,3] {
            let estimate = try await SequenceSyncSignal.estimate(reference:raw(0),original:media[0],external:raw(i),recording:media[i])
            try check(estimate?.offset == (i == 1 ? -80*ms : 0), "bad sync estimate \(String(describing: estimate))")
        }
        try check(try SequenceSyncSignal.align(Array(repeating:0,count:48000),Array(repeating:0,count:48000)) == nil,"silent false sync")
        try SequenceAssembly.multicam(&project,index:0,angles:angles,audio:true,name:"Live",master:.init(id:media[3].id,offset:0))
        let master = project.sequences[1].tracks[1]
        try check(master.clips.first?.sourceID == media[3].id && master.clips.first?.duration == 7*unit,"bad master")
        print("PASS P07 audio offset −80 ms, external 0 ms, no match for silence")
        let desk = LiveMulticam()
        defer { desk.close() }
        await desk.prepare(project,index:1,offline:[media[1].id],proxies:false,start:unit)
        try check(desk.screens.count == 2 && desk.issue.contains("Missing camera"),"missing camera \(desk.issue)")
        desk.take(media[1].id)
        try check(!desk.changed && desk.issue.contains("unavailable"),"offline camera modified draft")
        print("PASS P07 missing camera visibly unavailable, no edit")
        desk.close()
        await desk.prepare(project,index:1,offline:[],proxies:true,start:0)
        try check(desk.ready && desk.screens.count == 3 && desk.issue.isEmpty,"preview \(desk.issue)")
        desk.play()
        for (i,t) in [(1,1200),(2,2400),(0,4000),(2,5200),(0,6100)] {
            desk.preview = media[i].id
            for _ in 0..<500 {
                if desk.position >= Int64(t)*ms || !desk.issue.isEmpty { break }
                try await Task.sleep(for:.milliseconds(10))
            }
            try check(desk.playing && desk.position >= Int64(t)*ms && desk.position < Int64(t+240)*ms, "clock \(desk.position/ms) \(desk.issue)")
            try check(desk.screens.values.allSatisfy { abs($0.player.currentTime().seconds - Double(t)/1000.0) < 0.25 }, "camera clocks disagree")
            desk.take(media[i].id)
            try check(desk.active == media[i].id && desk.issue.isEmpty,"bad live take \(desk.issue)")
        }
        desk.pause()
        let cuts = desk.boundaries
        try check(cuts.count == 5,"wrong cut count")
        desk.seek(cuts[0]); desk.roll(frame)
        try check(desk.boundaries.first == cuts[0]+frame,"bad roll \(desk.issue)")
        guard let live = desk.draft else { throw Fault(note:"lost live draft") }
        try check(live.sequences[1].tracks[1] == master,"master changed")
        try check(live.sequences[1].tracks[0].clips.map(\.sourceID) == [0,1,2,0,2,0].map { media[$0].id }, "live order")
        print("PASS P07 3 synchronized AVPlayers plus external master, 5 live cuts, roll +1f. Frames",desk.boundaries.map { $0/frame })
        desk.reset()
        try check(desk.draft == project, "reset")
        desk.close()
        var history = try NLEHistory(project: project)
        try history.replace(live); history.undo()
        try check(history.project == project, "undo camera take")
        history.redo()
        try check(history.project == live, "redo camera take")
        let store = NLEDocumentStore(directory: profile)
        let saved = try store.save(live, to:root.appending(path:"Live.vnedit"))
        let read = try store.open(saved.revision.url).project
        try check(read == live, "reopen")
        try await export(read,1,"Live")
        try await interview(read,store)
    }

    static func export(_ project:NLEProject, _ index:Int, _ name:String) async throws {
        let seq = project.sequences[index]
        var expected = [Int]()
        for tick in stride(from:Int64(0),to:seq.duration,by:Int(frame)) {
            guard let clip = seq.tracks[0].clips.first(where:{ $0.start <= tick && $0.end > tick }),
                  let n = project.sources.firstIndex(where:{ $0.id == clip.sourceID }) else { throw Fault(note:"picture gap") }
            expected.append(n)
        }
        try JSONEncoder().encode(expected).write(to:root.appending(path:name+".json"),options:.withoutOverwriting)
        try await NLEWriter.write(project,sequenceID:seq.id,to:root.appending(path:name+".mov"))
        print("PASS saved, reopened and rendered",name,expected.count,"frames")
    }

    static func interview(_ project:NLEProject,_ store:NLEDocumentStore) async throws {
        let seq = project.sequences[1]
        let words:[(String,Int64,Int64)] = [("Ready?",240,1000),(" Yes.",1260,1900),(" I am.",3200,4000),
                                          (" Um.",4200,4700),(" Lets",4900,5500),(" go.",6400,6900)]
        func span(_ a:Int64,_ b:Int64)->CMTimeRange {
            .init(start:.init(value:a,timescale:1000),end:.init(value:b,timescale:1000))
        }
        var string = AttributedString("")
        for (text,a,b) in words {
            var word = AttributedString(text)
            word.audioTimeRange = span(a,b)
            string += word
        }
        var input = SequenceAutoCaptions.Draft(duration:seq.duration,limit:100,wordTimes:true)
        try input.append(string,range:span(0,7000))
        try check(input.cues.count == 6 && input.cues.map(\.start) == words.map{ $0.1*ms },"word timing")
        var edit = StudioInterview(input.cues)
        edit.names = ["Åsa","Fred"]
        try check(edit.units[1].speaker == 1 && edit.units[2].speaker == 0,"turn suggestion")
        edit.changeTurn(at:2)
        edit.units[4].cue.text = "Let's"
        edit.style = .amber
        try check(edit.units[3].filler && edit.pause(before:2) != nil && edit.pause(before:5) != nil,"suggestions")
        try check(try edit.ranges(duration:seq.duration,frame:frame) == [0..<seq.duration],"caption-only changes media")
        edit.excluded.insert(edit.units[3].id)
        edit.shortenBefore.insert(edit.units[5].id)
        try check(try edit.ranges(duration:seq.duration,frame:frame) == [0..<4120*ms,4760*ms..<5600*ms,6320*ms..<7000*ms],"cut ranges")
        let rough = try edit.roughCut(seq,saved:nil)
        try check(rough.duration == 5640*ms && rough.tracks[1].clips.map(\.sourceIn) == [0,4760*ms,6320*ms],"master spans")
        try check(rough.marks.map(\.text) == ["Åsa: Ready?","Fred: Yes.","Fred: I am.","Fred: Let's","Fred: go."],"speaker or text")
        try check(rough.marks.allSatisfy { $0.title?.color == "#F8BB3F" },"style")
        try check(rough.marks[2].start - rough.marks[1].end == 1300*ms,"intentional pause")
        for format in SequenceText.Format.allCases {
            let path = root.appending(path:"Interview."+format.rawValue)
            try SequenceText.export(rough.marks, format:format,to:path)
            let cues = try SequenceText.input(path)
            try check(cues.map(\.start) == [240,1260,3200,4260,5040].map { Int64($0)*ms } &&
                      cues.map(\.end) == [1000,1900,4000,4860,5540].map { Int64($0)*ms } &&
                      cues.map(\.text) == rough.marks.map(\.text),"sidecar \(format)")
        }
        var next = project
        next.sequences.append(rough); next.activeSequenceID = rough.id
        let tick = 132*frame
        let chosen = project.sources[1].id
        try SequenceAssembly.cut(&next,index:2,angle:chosen,at:tick)
        let shot = next.sequences[2].tracks[0].clips.first { $0.start <= tick && $0.end > tick }
        try check(shot?.sourceTime(at:tick) == tick + 1440*ms, "camera sync after text jumps")
        let spans = try CameraWindow.windows(for:.init(id:chosen,offset:-80*ms),sequence:next.sequences[2],duration:seq.duration)
        try check(spans.map(\.sourceIn) == [80*ms,4840*ms,6400*ms], "preview sync after ripple")
        var history = try NLEHistory(project:project)
        try history.replace(next); history.undo()
        try check(history.project == project,"undo interview")
        history.redo()
        let saved = try store.save(history.project,to:root.appending(path:"Interview.vnedit"))
        let reopened = try store.open(saved.revision.url).project
        try check(reopened == next && reopened.sequences[1] == seq,"original modified")
        print("PASS P09 supplied timed speech runs, two speakers, corrected turn, protected 1.30 s pause, filler and 0.72 s silence removed, style, SRT/VTT, undo/redo, switch after ripple")
        try await export(reopened,2,"Interview")
        do {
            _ = try await SequenceAutoCaptions.transcribe(project:project,sequence:seq,language:.init(locale:Locale(identifier:"zz_ZZ"),model:.speech),limit:10,wordTimes:true) { _ in }
            throw Fault(note:"unavailable model accepted")
        } catch let error as SequenceText.Failure {
            try check(error.localizedDescription.contains("installed"),"missing model diagnostic")
        }
        print("PASS P09 unavailable language rejected. Installed:",await SequenceAutoCaptions.languages().map(\.name))
    }
}
