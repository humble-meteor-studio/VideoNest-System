// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation

@main @MainActor enum CameraTests {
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
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { throw Fault(note:"Use CameraSync79.sh") }
        var media = [NLESource]()
        for file in ["A.mov","B.mov","B2.mov","master.wav"] { media.append(try await NLEImport.scan(root.appending(path:file))) }
        let base = NLESequence(name:"Source",settings:.init(width:320,height:180),tracks:[
            NLETrack(name:"V1",kind:.video), NLETrack(name:"A1",kind:.audio)])
        var project = NLEProject(sources:media,sequences:[base],activeSequenceID:base.id)
        let a = NLECameraAngle(id:media[0].id,offset:0)
        let b = NLECameraAngle(id:media[1].id,offset:0)
        var restart = NLECameraAngle(id:media[2].id,offset:3750*ms,lane:b.id)
        let master = NLECameraAngle(id:media[3].id,offset:0)
        let stamp = try await CameraSync79.stamp(media[0])
        let second = try await CameraSync79.stamp(media[2])
        guard let stamp, let second else { throw Fault(note:"missing timecode") }
        try check(second.difference(from:stamp) == 4*unit,"bad timecode \(stamp) \(second)")
        try check(try await CameraSync79.stamp(media[3]) == nil,"timecode on WAV")
        let matched = try await CameraSync79.refined(restart, reference: media[0],source:media[2])
        try check(matched?.offset == 4*unit, "audio sync around 3.75s failed \(String(describing:matched))")
        restart.offset = 4*unit
        var probe = SequenceSyncSignal.Estimate(offset:8*ms,correlation:1,refined:true,offsets:[8*ms,28*ms,48*ms])
        let proposed = CameraSync79.fit(restart,estimate:probe,duration:112*unit,sourceStart:0)
        try check(proposed?.correction == 500 && proposed?.offset == restart.offset,"linear correction")
        probe.offsets[1] = -100*ms
        try check(CameraSync79.fit(restart,estimate:probe,duration:112*unit,sourceStart:0) == nil,"nonlinear correction")
        print("PASS QuickTime timecode across midnight, audio around approximate offset, drift fit and outlier rejection")
        let longA = try await NLEImport.scan(root.appending(path:"longA.wav"))
        let longB = try await NLEImport.scan(root.appending(path:"longB.wav"))
        let match = try await CameraSync79.refined(NLECameraAngle(id:longB.id,offset:0),reference:longA,source:longB)
        guard let match, let correction = match.correction else { throw Fault(note:"clock drift not detected") }
        try check(abs(correction-250) < 70 && abs(match.aligned(longB.duration)-longA.duration) < 6*ms,"bad rate")
        print("PASS 120s 250 ppm audio drift measured",correction,"ppm. End residual ms",Double(match.aligned(longB.duration)-longA.duration)/Double(ms))
        let original = project
        var overlap = restart
        overlap.offset = 1*unit
        do {
            try SequenceAssembly.multicam(&project,index:0,angles:[a,b,overlap],audio:true,name:"Overlap",master:master)
            throw Fault(note:"overlap accepted")
        } catch is SequenceImport.Issue {}
        try check(original == project,"partial change")
        restart.correction = 9000
        try SequenceAssembly.multicam(&project,index:0,angles:[a,b,restart],audio:true,name:"Live",master:master)
        let masterTrack = project.sequences[1].tracks[1]
        project.sequences[1].tracks[1].muted = true
        let desk = LiveMulticam()
        defer { desk.close() }
        await desk.prepare(project,index:1,offline:[],proxies:false,start:0)
        try check(desk.ready && desk.screens.count == 2 && desk.issue.isEmpty,"preview \(desk.issue)")
        try check(desk.screens[b.id]?.windows.count == 2,"restart count")
        desk.seek(20*frame); desk.take(b.id)
        try check(desk.active == b.id, "first take")
        desk.seek(3*unit)
        let before = desk.draft
        desk.take(b.id)
        try check(desk.active == a.id && desk.draft == before && desk.issue.contains("unavailable"), "gap cut")
        desk.seek(100*frame); desk.take(b.id)
        try check(desk.active == b.id,"restart selection \(desk.issue)")
        desk.roll(frame)
        try check(desk.boundaries.last == 101*frame,"roll \(desk.issue)")
        desk.seek(3800*ms); desk.play()
        for _ in 0..<250 {
            if desk.position > 4300*ms || !desk.issue.isEmpty { break }
            try await Task.sleep(for:.milliseconds(15))
        }
        try check(desk.playing && desk.active == b.id && desk.position > 4300*ms,"restart playback \(desk.issue)")
        desk.pause()
        guard var live = desk.draft else { throw Fault(note:"lost live draft") }
        desk.close()
        live.sequences[1].tracks[1].muted = masterTrack.muted
        try check(live.sequences[1].tracks[1] == masterTrack,"sound master changed")
        try check(live.sequences[1].tracks[0].clips.map(\.sourceID) == [a.id,b.id,a.id,restart.id],"cuts")
        for variant in ["frozen","marker","effect"] {
            var protected = live
            let clipID = protected.sequences[1].tracks[0].clips[3].id
            switch variant {
            case "marker":
                protected.sequences[1].marks = [.init(anchor:.clip(clipID),start:0,end:frame,text:"Keep")]
            case "frozen":
                protected.sequences[1].tracks[0].clips[3].frozenAt = unit
            default:
                protected.sequences[1].tracks[0].clips[3].opacity = 0.75
            }
            let snapshot = protected
            do {
                try SequenceAssembly.cut(&protected,index:1,angle:a.id,at:5*unit)
                throw Fault(note:"protected angle replaced")
            } catch is SequenceImport.Issue {}
            do {
                try SequenceAssembly.rollCamera(&protected,index:1,at:101*frame,by:frame)
                throw Fault(note:"protected angle rolled")
            } catch is SequenceImport.Issue {}
            try check(snapshot == protected,"mutation of protected clips")
        }
        print("PASS protected frozen, clip marker and opacity edits reject cut/roll atomically")
        let windows = try CameraWindow.windows(for:restart,sequence:live.sequences[1],duration:6*unit)
        try check(windows.count == 1 && windows.first?.start == 4*unit,"reopen drift")
        var history = try NLEHistory(project:project)
        try history.replace(live); history.undo()
        try check(history.project == project, "undo camera take")
        history.redo()
        try check(history.project == live, "redo camera take")
        let store = NLEDocumentStore(directory: profile)
        let saved = try store.save(live, to:root.appending(path:"Restart.vnedit"))
        let read = try store.open(saved.revision.url).project
        try check(read == live, "reopen")
        print("PASS live restart across gap, overlap rejected, roll, undo/redo, save, reopen, untouched audio")
        try await NLEWriter.write(read,sequenceID:live.sequences[1].id,to:root.appending(path:"Restart.mov"))
    }
}
