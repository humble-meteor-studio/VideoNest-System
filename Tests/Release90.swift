// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation
import AppKit

@main @MainActor enum Release90 {
    struct Fault: Error { let note: String }
    static func require(_ value: Bool, _ why: String) throws {
        if !value { throw Fault(note: why) }
    }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }
    static func exercise() async throws {
        let fm = FileManager.default
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path else { throw Fault(note:"Use Release90.sh") }
        let profile = root.appending(path:"profile",directoryHint:.isDirectory)
        let store = NLEDocumentStore(directory: profile)
        let unit = NLETime.scale
        let first = try await NLEImport.scan(root.appending(path:"A.mov"))
        let second = try await NLEImport.scan(root.appending(path:"B.mov"))
        let film = NLESequence(name:"Interview",settings:.init(width:320,height:180),tracks:[
            NLETrack(name:"V1",kind:.video), NLETrack(name:"A1",kind:.audio)])
        var project = NLEProject(sources:[first,second],sequences:[film],activeSequenceID:film.id)
        var a = StudioCard(source:first), b = StudioCard(source:second)
        a.range = 0..<1
        b.range = 2..<3
        project = try await StudioCard.assemble([a,b],project:project,index:0,newSequence:false,routing:.init(),motion:false)
        try require(project.sequences[0].tracks[0].clips.count == 2, "duplicate opening clip")
        let old = try store.save(project,to:root.appending(path:"Legacy.vnedit"))
        let bytes = try Data(contentsOf:old.revision.url)
        try require(try store.inspect(old.revision.url).project == project,"round trip")
        print("PASS P01 two ordered ranges, save and reopen")
        project.sequences[0].settings.sampleRate = 96000
        do {
            _ = try store.save(project,to:old.revision.url,replacing:old.revision)
            throw Fault(note:"overwrote legacy")
        } catch NLEDocument.Failure.version {}
        try require(try Data(contentsOf:old.revision.url) == bytes,"legacy changed")
        let copy = try store.save(project,to:root.appending(path:"Studio.vnedit"))
        let draft = try store.saveDraft(project)
        try require(copy.revision.studioFormat && draft.revision.studioFormat, "headers")
        try require(try store.inspect(draft.revision.url).project == project,"draft")
        print("PASS R11 old file unchanged, new document and recovery at 96 kHz")
        project.sequences[0].settings.sampleRate = 48000
        let mark = NLEMark(anchor:.sequence,start:0,end:unit,text:"Interview",isTitle:true,subtitle:true)
        project.sequences[0].marks = [mark]
        var seq = project.sequences[0]
        let span = 0..<seq.duration
        var check = StudioCheck.Input(project:project,index:0,span:span,settings:seq.settings,mode:.mp4,destination:nil,offline:[])
        let cache = StudioCheck.Cache()
        for index in check.project.sequences[0].tracks.indices where !check.project.sequences[0].tracks[index].clips.isEmpty {
            check.project.sequences[0].tracks[index].clips.removeFirst()
        }
        check.project.sequences[0].marks.append(.init(anchor:.sequence,start:unit/2,end:unit+unit/2,text:"Overlap",subtitle:true))
        let issues = try await StudioCheck.run(check,cache:cache)
        try require(issues.findings.contains(where:{$0.tool == .edit}) && issues.findings.contains(where:{$0.tool == .titles}),"gap and overlap")
        check.project = project
        check.offline.insert(first.id)
        let offline = try await StudioCheck.run(check,cache:cache)
        try require(offline.findings.contains(where:{$0.blocking}),"offline source")
        check.offline = []
        let fixed = try await StudioCheck.run(check,cache:cache)
        try require(!fixed.findings.contains(where:{$0.blocking || $0.tool == .edit}),"rechecked")
        print("PASS P05 gap, subtitles, offline source and targeted correction",fixed.notes)
        let selects = try StudioExcerpt.cutting(seq,ranges:[0..<unit/2,unit..<(unit+unit/2),unit/2..<unit])
        project.sequences.append(selects)
        try NLEDocument.validate(project)
        let portable = try await NLEPortable.prepare(project,selected:Set([first.id,second.id]))
        let file = try await NLEPortable.collect(portable,to:root.appending(path:"Handoff",directoryHint:.isDirectory))
        let folder = root.appending(path:"Moved",directoryHint:.isDirectory)
        try fm.moveItem(at:file.deletingLastPathComponent(),to:folder)
        let isolated = root.appending(path:"Offline",directoryHint:.isDirectory)
        try fm.createDirectory(at:isolated,withIntermediateDirectories:false)
        for src in [first,second] {
            try fm.moveItem(at:src.url,to:isolated.appending(path:src.url.lastPathComponent))
        }
        guard let moved = try await NLEPortable.open(folder.appending(path:"Project.vnedit")) else { throw Fault(note:"portable") }
        try require(moved.id != project.id && moved.sources.allSatisfy{$0.url.path.hasPrefix(folder.path)}, "handoff identity")
        let movedFrame = try NLEPicture(moved,sequenceID:moved.sequences[0].id)
        _ = try await movedFrame.frame(at:unit)
        for src in [first,second] {
            try fm.moveItem(at:isolated.appending(path:src.url.lastPathComponent),to:src.url)
        }
        print("PASS P07 portable copy, independent sources and identity")
        let queue = NLEExportQueue(directory:profile)
        try await queue.pause()
        let portrait = StudioDeliverySet.framed(project,index:1,portrait:true,fill:true)
        func job(_ p:NLEProject,_ index:Int,_ filename:String,_ opts:NLEExportOptions) throws -> NLEExportJob {
            try NLEExportJob(project:p,sequenceID:p.sequences[index].id,to:root.appending(path:filename),options:opts)
        }
        let movie = try job(project,0,"Interview.mp4",.init(mode:.mp4))
        let sub = try job(project,0,"Interview.srt",.init(sidecar:true,mode:.audio))
        let sound = try job(project,0,"Interview.wav",.init(wav:.init(label:"Master"),mode:.audio))
        let vertical = try job(portrait,1,"Short.mp4",.init(mode:.mp4))
        do { try await queue.enqueueTogether([movie,movie]); throw Fault(note:"conflict") }
        catch NLEExportQueue.Failure.conflict {}
        try require(try await queue.snapshot().rows.isEmpty,"partial batch")
        try await queue.enqueueTogether([movie,sub,sound,vertical])
        seq.name = "Changed after queue"
        project.sequences[0] = seq
        let full = NLEExportQueue(directory:profile,freeBytes:{_ in 0})
        try await full.resume()
        try await waitForQueue(full,expectFailure:true)
        try require(!fm.fileExists(atPath:root.appending(path:"Interview.mp4").path),"partial file")
        let resumed = NLEExportQueue(directory:profile)
        try await resumed.resume()
        try await waitForQueue(resumed,expectFailure:false)
        let saved = try await resumed.deliveries(for:project.id)
        try require(saved.count == 4 && saved.allSatisfy{$0.name != seq.name},"frozen revision")
        for item in saved { try require(try await item.verify(),"file receipt") }
        let text = try SequenceText.input(root.appending(path:"Interview.srt"))
        try require(text.count == 1 && text[0].text == "Interview","sidecar")
        let wave = try AVAudioFile(forReading:root.appending(path:"Interview.wav"))
        try require(wave.length == 96000,"wave duration")
        for url in [root.appending(path:"Interview.mp4"),root.appending(path:"Short.mp4")] {
            let asset = AVURLAsset(url:url)
            let duration = try await asset.load(.duration)
            let generator = AVAssetImageGenerator(asset:asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for t in [0.0,1.0,duration.seconds-0.04] {
                let frame = try await generator.image(at:CMTime(seconds:t,preferredTimescale:600)).image
                try require(frame.width == (url == root.appending(path:"Interview.mp4") ? 320 : 1080),"encoded dimensions")
            }
            print("PASS decoded first, cut and last frame",url.lastPathComponent,duration.seconds)
        }
        try await resumed.remove()
        let again = NLEExportQueue(directory:profile)
        let records = try await again.deliveries()
        try require(records.count == 4,"clearing queue lost receipts")
        guard let receipt = records.first(where:{$0.url == root.appending(path:"Interview.srt")}) else { throw Fault(note:"no receipt") }
        try Data("Replacement".utf8).write(to:root.appending(path:"Interview.srt"), options:.atomic)
        try require(try await !receipt.verify(),"stale receipt")
        try await again.clearDeliveries()
        try require(fm.fileExists(atPath:root.appending(path:"Interview.mp4").path),"clear deleted movie")
        print("PASS P07 conflict, injected full destination, restart, four frozen outputs, history survives clear, replaced file rejected")
    }
    static func waitForQueue(_ queue:NLEExportQueue,expectFailure:Bool) async throws {
        for _ in 0..<600 {
            let state = try await queue.snapshot()
            if let error = state.error {
                if expectFailure && error.contains("Insufficient") { return }
                throw Fault(note:error)
            }
            if state.current == nil && state.rows.allSatisfy(\.done) && !expectFailure { return }
            try await Task.sleep(for:.milliseconds(100))
        }
        throw Fault(note:"Queue timeout")
    }
}
