// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation
import AppKit

@main @MainActor enum Interview90 {
    enum Failure:Error { case failed(String) }
    static func check(_ actual: Bool, _ why: String) throws { if !actual { throw Failure.failed(why) } }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL",error,error.localizedDescription); exit(1) }
    }
    static func samples(_ image: CGImage) -> [UInt8] {
        let c = CGContext(data:nil,width:64,height:36,bitsPerComponent:8,bytesPerRow:256,
                          space:CGColorSpace(name:CGColorSpace.itur_709)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(image,in:CGRect(x:0,y:0,width:64,height:36))
        return Array(UnsafeBufferPointer(start:c.data!.assumingMemoryBound(to:UInt8.self),count:64*36*4))
    }
    static func exercise() async throws {
        let root = URL.currentDirectory().standardizedFileURL, u = NLETime.scale
        let home = root.appending(path:"profile")
        try check(ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == home.path,"Isolated profile required")
        let store = NLEDocumentStore(directory:home)
        if CommandLine.arguments[1] == "--readback" {
            return try await verify(root,cut:store.inspect(root.appending(path:"Cut.vnedit")))
        }
        let ref = try store.inspect(URL(fileURLWithPath:CommandLine.arguments[1]))
        var proj = ref.project
        let i = proj.sequences.firstIndex(where:{$0.id == proj.activeSequenceID})!
        var seq = proj.sequences[i]
        try check(seq.duration == 4*u,"missing quote cuts")
        seq.tracks[2].audioBus = .dialogue
        seq.marks.append(.init(anchor:.sequence,start:2*u,end:3*u,text:"Third quote",subtitle:true))
        let wave = try await NLEImport.scan(root.appending(path:"Music.wav"))
        let still = try await NLEImport.scan(root.appending(path:"Photo.png"))
        proj.sources += [wave,still]
        let music = NLEClip(sourceID:wave.id,start:0,sourceIn:0,sourceOut:u)
        seq.tracks.append(.init(name:"Score",kind:.audio,clips:[music],audioBus:.music))
        seq.tracks.append(.init(name:"Photo",kind:.video,clips:[.init(sourceID:still.id,start:3*u,sourceIn:0,sourceOut:u/2)]))
        proj.sequences[i] = seq
        try proj.validate()
        let cut = try store.save(proj,to:root.appending(path:"Cut.vnedit"))
        var input = StudioCheck.Input(project:proj,index:i,span:0..<seq.duration,settings:seq.settings,mode:.mp4,destination:nil,offline:[])
        let cache = StudioCheck.Cache()
        input.project.sequences[i].tracks[0].clips.remove(at:1)
        input.project.sequences[i].tracks[2].clips.remove(at:1)
        let bad = try await StudioCheck.run(input,cache:cache)
        print("Gap checked",bad.notes)
        try check(bad.findings.contains(where:{$0.tool == .edit && $0.tick == u}),"gap")
        input.project = try store.inspect(cut.revision.url).project
        let good = try await StudioCheck.run(input,cache:cache)
        try check(!good.findings.contains(where:{$0.blocking || $0.text.hasPrefix("Possible gap")}),"repaired")
        print("PASS P02 P05",good.notes, good.findings.map(\.text))
        let movie = root.appending(path:"Interview.mp4")
        let main = try NLEExportJob(project:proj,sequenceID:seq.id,to:movie,options:.init(mode:.mp4))
        let q = NLEExportQueue(directory:home)
        try await q.pause()
        var jobs = [main,try NLEExportJob(project:proj,sequenceID:seq.id,to:root.appending(path:"Captions.srt"),options:.init(sidecar:true,mode:.audio))]
        try FileManager.default.moveItem(at:still.url,to:root.appending(path:"Moved.png"))
        input.offline = [still.id]
        input.mode = .audio
        let audio = try await StudioCheck.run(input,cache:cache)
        try check(!audio.findings.contains(where:{$0.blocking}),"wrong dependencies")
        for t in AudioWaveTarget.targets(seq) where t.group != nil || t.isMaster {
            let sound = try NLEExportJob(project:proj,sequenceID:seq.id,to:root.appending(path:"Stem-"+t.label+".wav"),options:.init(wav:t,mode:.audio))
            try check(!(await sound.sources).contains(where:{$0.id == still.id}),"unnecessary photo")
            jobs.append(sound)
        }
        try FileManager.default.moveItem(at:root.appending(path:"Moved.png"),to:still.url)
        try await q.enqueueTogether(jobs)
        try await q.resume()
        proj.sequences[i].tracks[0].clips[0].adjustments = .init(exposure:1)
        for _ in 0..<900 {
            let status = try await q.snapshot()
            if let error = status.error { throw Failure.failed(error) }
            if status.rows.allSatisfy(\.done) { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        let receipts = try await q.deliveries(for:proj.id)
        try check(receipts.count == jobs.count,"incomplete delivery")
        for r in receipts {
            try check(try await r.verify(),"receipt")
            try check(try NLEExportQueue.editID(proj,proj.sequences[i]) != r.revision,"stale revision")
            try check(try NLEExportQueue.editID(cut.project,seq) == r.revision,"wrong revision")
        }
        try await verify(root,cut:cut)
    }
    static func verify(_ root:URL,cut:NLEDocument) async throws {
        let movie = root.appending(path:"Interview.mp4"), u = NLETime.scale
        let seq = cut.project.sequences.first { $0.id == cut.project.activeSequenceID }!
        var worst = 0.0
        let asset = AVURLAsset(url:movie), render = try NLEPicture(cut.project,sequenceID:seq.id)
        let g = AVAssetImageGenerator(asset:asset)
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        for t in [0.0,0.96,1.0,1.96,2.0,2.96,3.0,3.6,3.96] {
            let frame = try await g.image(at:CMTime(seconds:t,preferredTimescale:600))
            let a = samples(frame.image), b = samples(try await render.frame(at:Int64((frame.actualTime.seconds*Double(u)).rounded())))
            var sum = 0
            for k in a.indices where k%4 != 3 { sum += abs(Int(a[k])-Int(b[k])) }
            let error = Double(sum)/Double(64*36*3)
            print("RGB mean absolute error",t,error)
            worst = max(worst,error)
        }
        let stream = try await asset.loadTracks(withMediaType:.audio).first!
        let span = try await stream.load(.timeRange)
        try check(abs(span.duration.seconds-4)<0.04 && abs(span.start.seconds)<0.04,"audio timing")
        for name in ["Dialogue","Music","Master"] {
            let wav = try AVAudioFile(forReading:root.appending(path:"Stem-"+name+".wav"))
            try check(wav.length == Int64(seq.settings.sampleRate)*4,"wav length")
        }
        try check(try SequenceText.input(root.appending(path:"Captions.srt")).contains{$0.text == "Third quote"},"missing text")
        try check(worst < 12,"picture mismatch")
        print("PASS P07 R05 R09 R14","outputs, frozen edit, photo, cuts, audio start",span.start.seconds,"duration",span.duration.seconds)
    }
}
