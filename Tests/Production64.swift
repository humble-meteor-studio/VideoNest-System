// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation
import AppKit

@main @MainActor enum Production64 {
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
        if CommandLine.arguments[1] == "--readback" {
            return try await compare(root,NLEDocumentStore(directory:home).inspect(root.appending(path:"Roxen.vnedit")).project)
        }
        let media = URL(fileURLWithPath:CommandLine.arguments[1])
        let shader = URL(fileURLWithPath:CommandLine.arguments[2])
        guard let take = try await TakeScan.scan(media.appending(path:"camera")).first, take.reviewable, take.count > 210 else {
            throw Failure.failed("expected a disposable ONE R pair, at least 211 frames")
        }
        let fm = FileManager.default
        var sources = [NLESource](), v = [NLEClip](), a = [NLEClip]()
        for i in 0...1 {
            let path = media.appending(path:"View-\(i).mov")
            let yaw = i == 0 ? 0.0 : 78.0
            let start = 105*i
            if !fm.fileExists(atPath:path.path) {
                try await StudioExport.save(take:take, frames:start..<(start+105),
                    direction:{ _ in Direction(yaw:yaw,pitch:0,fov:92) }, shader:shader, to:path,progress:{_ in})
            }
            let source = try await NLEImport.scan(path)
            sources.append(source)
            var picture = NLEClip(sourceID:source.id,start:Int64(i)*3*u,sourceIn:0,sourceOut:3*u)
            var sound = NLEClip(sourceID:source.id,start:picture.start,sourceIn:0,sourceOut:3*u)
            let link = UUID()
            picture.linkID = link
            sound.linkID = link
            if i == 1 { picture.adjustments = .init(exposure:0.1) }
            v.append(picture)
            a.append(sound)
        }
        print("PASS original camera pair, two views, import",take.count)
        var seq = NLESequence(name:"Roxen",settings:.init(fpsNumerator:30),tracks:[
            .init(name:"V1",kind:.video,clips:v), .init(name:"A1",kind:.audio,clips:a)])
        seq.marks = [.init(anchor:.sequence,start:0,end:2*u,text:"ROXEN",isTitle:true,title:.init()),
                     .init(anchor:.sequence,start:3*u,end:5*u,text:"On the lake",subtitle:true)]
        let project = NLEProject(sources:sources,sequences:[seq],activeSequenceID:seq.id)
        try project.validate()
        let store = NLEDocumentStore(directory:home)
        let url = root.appending(path:"Roxen.vnedit")
        _ = try store.save(project,to:url)
        let edit = try store.inspect(url).project
        let movie = root.appending(path:"Roxen.mp4"), vertical = root.appending(path:"Portrait.mp4")
        let cache = StudioCheck.Cache()
        var probe = StudioCheck.Input(project:edit,index:0,span:0..<seq.duration,settings:seq.settings,mode:.mp4,destination:nil,offline:[])
        probe.project.sequences[0].tracks[0].clips.removeFirst()
        probe.project.sequences[0].tracks[1].clips.removeFirst()
        let gap = try await StudioCheck.run(probe,cache:cache)
        try check(gap.findings.contains { $0.tool == .edit && $0.tick == 0 },"missing gap")
        probe.project = edit
        probe.destination = movie
        let low = try await StudioCheck.run(probe,cache:cache,freeBytes:{_ in 0})
        try check(low.findings.contains{$0.blocking && $0.text.hasPrefix("Insufficient")},"space blocker")
        let unknown = try await StudioCheck.run(probe,cache:cache,freeBytes:{_ in nil})
        try check(unknown.findings.contains{$0.text.hasPrefix("Free space unknown")},"unknown space")
        let good = try await StudioCheck.run(probe,cache:cache)
        print(good.notes,good.findings.map(\.text))
        try check(!good.findings.contains{$0.blocking || $0.text.hasPrefix("Possible gap")},"clean check")
        try check(await cache.audioRuns == 2,"cache audio")
        try check(await cache.pictureRuns == 2,"cache picture")
        print("PASS reopen, gap detected and corrected, low/unknown/real capacity, cached measurements")
        let revision = try NLEExportQueue.editID(edit,seq)
        let q = NLEExportQueue(directory:home)
        func status(_ expected:StudioDeliveryStatus) async throws {
            let value = await q.studioStatus(projectID:edit.id,sequenceID:seq.id,revision:revision)
            try check(value == expected,"expected \(expected), got \(value)")
            print("PASS status",value)
        }
        func finish() async throws {
            for _ in 0..<900 {
                let state = try await q.snapshot()
                if let error = state.error { throw Failure.failed(error) }
                if state.current == nil && state.rows.allSatisfy(\.done) { return }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw Failure.failed("queue timeout")
        }
        let text = root.appending(path:"Text.srt"), wave = root.appending(path:"Master.wav")
        let target = AudioWaveTarget.targets(seq).first{$0.isMaster}!
        try await q.enqueueTogether([
            try NLEExportJob(project:edit,sequenceID:seq.id,to:text,options:.init(sidecar:true,mode:.audio)),
            try NLEExportJob(project:edit,sequenceID:seq.id,to:wave,options:.init(wav:target,mode:.audio))], checkingCapacity:true)
        try await finish()
        try await status(.ancillary)
        try check(try SequenceText.input(text).contains{$0.text == "On the lake"},"SRT")
        let wav = try AVAudioFile(forReading:wave)
        try check(wav.length == 6*48000 && wav.processingFormat.channelCount == 2,"master audio")
        let buffer = AVAudioPCMBuffer(pcmFormat:wav.processingFormat,frameCapacity:AVAudioFrameCount(wav.length))!
        try wav.read(into:buffer)
        let peak = UnsafeBufferPointer(start:buffer.floatChannelData![0],count:Int(buffer.frameLength)).map{abs($0)}.max() ?? 0
        try check(peak > 0.00001,"silence")
        print("PASS WAV 48k stereo frames",wav.length,"peak",peak,"and SRT")
        let excerpt = try NLEExportJob(project:edit,sequenceID:seq.id,to:root.appending(path:"Excerpt.mp4"),
                                      range:0..<u,options:.init(mode:.mp4))
        try await q.enqueueTogether([excerpt],checkingCapacity:true)
        try await finish()
        try await status(.partial)
        let portrait = StudioDeliverySet.framed(edit,index:0,portrait:true,fill:true)
        try await q.pause()
        try await q.enqueueTogether([
            try NLEExportJob(project:edit,sequenceID:seq.id,to:movie,options:.init(mode:.mp4)),
            try NLEExportJob(project:portrait,sequenceID:seq.id,to:vertical,options:.init(editRevision:revision,mode:.mp4))], checkingCapacity:true)
        try await status(.inQueue)
        try await q.resume()
        try await finish()
        try await status(.verified)
        let history = try await q.deliveries(for:edit.id)
        try check(history.count == 5,"receipts")
        for r in history { try check(try await r.verify(),"receipt") }
        var changed = seq
        changed.marks.removeAll()
        let previous = await q.studioStatus(projectID:edit.id,sequenceID:seq.id,revision:try NLEExportQueue.editID(edit,changed))
        try check(previous == .earlier,"earlier edit")
        let latest = history.first{$0.output == .film}!.url
        let backup = root.appending(path:"Original.mp4")
        try fm.moveItem(at:latest,to:backup)
        try await status(.unavailable)
        try fm.copyItem(at:backup,to:latest)
        try await status(.unavailable)
        try fm.moveItem(at:latest,to:root.appending(path:"Replacement.mp4"))
        try fm.moveItem(at:backup,to:latest)
        try await status(.verified)
        try await compare(root,edit)
    }
    static func compare(_ root:URL,_ edit:NLEProject) async throws {
        let seq = edit.sequences[0], u = NLETime.scale
        let movie = root.appending(path:"Roxen.mp4"), vertical = root.appending(path:"Portrait.mp4")
        let portrait = StudioDeliverySet.framed(edit,index:0,portrait:true,fill:true)
        for (path,version) in [(movie,edit),(vertical,portrait)] {
            let settings = version.sequences[0].settings
            let asset = AVURLAsset(url:path), render = try NLEPicture(version,sequenceID:seq.id)
            let g = AVAssetImageGenerator(asset:asset)
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            let src = try await NLEImport.scan(path)
            let track = NLETrack(name:"V",kind:.video,clips:[.init(sourceID:src.id,start:0,sourceIn:0,sourceOut:6*u)])
            let re = NLESequence(name:"Reimport",settings:settings,tracks:[track])
            let back = try NLEPicture(NLEProject(sources:[src],sequences:[re],activeSequenceID:re.id),sequenceID:re.id)
            var worst = 0.0, worstReimport = 0.0, managed = 0.0
            for n in [0,30,89,90,120,179] {
                let frame = try await g.image(at:CMTime(value:Int64(n),timescale:30))
                try check(frame.image.width == settings.width && frame.image.height == settings.height,"dimensions")
                // Compare encoded RGB values under the same transfer function.
                // Keep the OS display conversion as a separate diagnostic.
                let original = try await render.frame(at:Int64(n)*u/30)
                guard let space = original.colorSpace, let tagged = frame.image.copy(colorSpace:space) else {
                    throw Failure.failed("missing color space")
                }
                let a = samples(tagged), b = samples(original), displayed = samples(frame.image)
                let c = samples(try await back.frame(at:Int64(n)*u/30))
                func difference(_ pixels:[UInt8]) -> Double {
                    var sum = 0
                    for k in pixels.indices where k%4 != 3 { sum += abs(Int(pixels[k])-Int(b[k])) }
                    return Double(sum)/Double(64*36*3)
                }
                worst = max(worst,difference(a))
                worstReimport = max(worstReimport,difference(c))
                managed = max(managed,difference(displayed))
            }
            let stream = try await asset.loadTracks(withMediaType:.audio).first!
            let span = try await stream.load(.timeRange)
            try check(abs(span.duration.seconds-6)<1/30.0 && abs(span.start.seconds)<1/30.0,"audio timing")

            print("Display profile comparison",managed,"reimport",worstReimport)
            try check(worst < 12 && worstReimport < 12,"picture mismatch")
            print("PASS",settings.width,settings.height,"worst RGB mean error",worst,"audio",span.start.seconds,span.duration.seconds)
        }
    }
}
