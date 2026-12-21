// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation
import Speech

@main @MainActor enum AV4K78 {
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
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { throw Fault(note:"Use AV4K78.sh") }
        if CommandLine.arguments.last == "export" {
            let project = try NLEDocumentStore(directory: profile).open(root.appending(path:"Live.vnedit")).project
            try await export(project,1,"Live")
            return
        }
        var media = [NLESource]()
        for file in ["A.mov","B.mov","C.mov","master.wav"] { media.append(try await NLEImport.scan(root.appending(path:file))) }
        for (i,key) in ["A","B","C"].enumerated() {
            let variant = try JSONDecoder().decode(NLEVariant.self,from:Data(contentsOf: root.appending(path:key+".json")))
            let track = try await NLEImport.restrictedAsset(media[i].url).loadTracks(withMediaType:.video).first!
            let size = try await track.load(.naturalSize)
            try check(size == CGSize(width:3840,height:2160) && media[i].presentationTimes.count == 4500,"4K size")
            media[i].variants.append(variant)
        }
        try check(Set(media.flatMap(\.variants).map(\.url)).count == 3, "proxy files")
        let base = NLESequence(name:"Source",settings:.init(width:3840,height:2160),tracks:[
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
        let audioEnabled = project.sequences[1].tracks[1].muted
        project.sequences[1].tracks[1].muted = true // no synthetic noise on the user’s speakers
        let master = project.sequences[1].tracks[1]
        try check(master.clips.first?.sourceID == media[3].id && master.clips.first?.duration == 180*unit,"bad master")
        print("PASS 4K audio offset −80 ms, external 0 ms, no match for silence")
        let desk = LiveMulticam()
        defer { desk.close() }
        var long = project
        for row in 0...1 {
            let original = project.sequences[1].tracks[row].clips
            for take in 1...4 {
                for var clip in original {
                    clip.id = UUID()
                    clip.start += Int64(take)*180*unit
                    long.sequences[1].tracks[row].clips.append(clip)
                }
            }
        }
        try NLEDocument.validate(long)
        for enabled in [false,true] {
            await desk.prepare(long,index:1,offline:[],proxies:enabled,start:894*unit)
            try check(desk.ready && desk.screens.count == 3 && desk.screens.values.allSatisfy{$0.proxy == enabled},
                      "late seek routing \(desk.issue)")
            for t in [894,12,898] {
                desk.seek(Int64(t)*unit)
                desk.play()
                for _ in 0..<350 {
                    if desk.position >= Int64(t)*unit+250*ms || !desk.issue.isEmpty { break }
                    try await Task.sleep(for:.milliseconds(12))
                }
                try check(desk.playing && desk.screens.values.allSatisfy{ abs($0.player.currentTime().seconds - Double(t) - 0.25) < 0.15 }, "long seek \(t) \(desk.issue)")
                desk.pause()
            }
            print("PASS 15 minute repeated montage. Seek 894→12→898, clocks, all proxies", enabled)
            desk.close()
        }
        await desk.prepare(project,index:1,offline:[],proxies:true,start:0)
        try check(desk.ready && desk.screens.count == 3 && desk.issue.isEmpty && desk.screens.values.allSatisfy{$0.proxy},"preview \(desk.issue)")
        print("Starting 180s live monitor",desk.status)
        desk.play()
        let order = (1...15).map { $0 % 3 }
        for (index,i) in order.enumerated() {
            let t = (index+1)*11500
            desk.preview = media[i].id
            for _ in 0..<1600 {
                if desk.position >= Int64(t)*ms || !desk.issue.isEmpty { break }
                try await Task.sleep(for:.milliseconds(10))
            }
            try check(desk.playing && desk.position >= Int64(t)*ms && desk.position < Int64(t+240)*ms, "clock \(desk.position/ms) \(desk.issue)")
            try check(desk.screens.values.allSatisfy { abs($0.player.currentTime().seconds - Double(t)/1000.0) < 0.20 }, "camera clocks disagree")
            desk.take(media[i].id)
            try check(desk.active == media[i].id && desk.issue.isEmpty,"bad live take \(desk.issue)")
            print("Take",i,"at",desk.position/ms,"ms, camera spread",desk.screens.values.map{$0.player.currentTime().seconds})
        }
        for _ in 0..<900 {
            if desk.position >= 180*unit-frame || !desk.issue.isEmpty { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        try check(desk.position >= 180*unit-frame,"short playback")
        print("Drop report",String(describing:desk.drops))
        desk.pause()
        let cuts = desk.boundaries
        try check(cuts.count == order.count,"wrong cut count")
        desk.seek(cuts[0]); desk.roll(frame)
        try check(desk.boundaries.first == cuts[0]+frame,"bad roll \(desk.issue)")
        guard let live = desk.draft else { throw Fault(note:"lost live draft") }
        try check(live.sequences[1].tracks[1] == master,"master changed")
        try check(live.sequences[1].tracks[0].clips.map(\.sourceID) == ([0]+order).map { media[$0].id }, "live order")
        print("PASS 4K 3 synchronized AVPlayers plus external master, 15 live cuts, roll +1f. Frames",desk.boundaries.map { $0/frame })
        desk.reset()
        try check(desk.draft == project, "reset")
        desk.close()
        var history = try NLEHistory(project: project)
        try history.replace(live); history.undo()
        try check(history.project == project, "undo camera take")
        history.redo()
        try check(history.project == live, "redo camera take")
        var delivery = live
        delivery.sequences[1].tracks[1].muted = audioEnabled
        let store = NLEDocumentStore(directory: profile)
        let saved = try store.save(delivery, to:root.appending(path:"Live.vnedit"))
        let read = try store.open(saved.revision.url).project
        try check(read == delivery, "reopen")
        print("PASS undo, redo, save, reopen, audio master restored")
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

}
