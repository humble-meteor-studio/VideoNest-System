// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@preconcurrency import AVFoundation
@testable import PlayerCore

@main @MainActor enum Check {
    struct Fault: Error { let note: String }
    static func check(_ ok: Bool,_ note:String) throws { if !ok { throw Fault(note:note) } }
    static func wait(_ note:String, _ ready: () -> Bool) async throws {
        for _ in 0..<250 {
            if ready() { return }
            try await Task.sleep(for:.milliseconds(15))
        }
        throw Fault(note:note)
    }
    static func makeMovie(_ url:URL) async throws {
        let w = 1280, h = 720
        let writer = try AVAssetWriter(outputURL:url,fileType:.mov)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:w,AVVideoHeightKey:h,
            AVVideoCompressionPropertiesKey:[AVVideoMaxKeyFrameIntervalKey:60, AVVideoAllowFrameReorderingKey:true]])
        let pipe = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:w,kCVPixelBufferHeightKey as String:h])
        writer.add(input)
        try check(writer.startWriting(),"writer failed")
        writer.startSession(atSourceTime:.zero)
        for i in 0..<180 {
            try await wait("ready"){ input.isReadyForMoreMediaData }
            var buffer:CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil,pipe.pixelBufferPool!,&buffer)
            guard let b = buffer else { throw Fault(note:"buffer") }
            CVPixelBufferLockBaseAddress(b,[])
            let base = CVPixelBufferGetBaseAddress(b)!
            let row = CVPixelBufferGetBytesPerRow(b)
            memset(base,Int32(88+(i*39)%148),row*h)
            for y in 0..<h {
                memset(base.advanced(by:y*row+4*((i*17+y)%1150)),230,480)
            }
            CVPixelBufferUnlockBaseAddress(b,[])
            try check(pipe.append(b,withPresentationTime:CMTime(value:Int64(i),timescale:30)),"append")
        }
        input.markAsFinished()
        await writer.finishWriting()
        try check(writer.status == .completed,"finish")
    }
    static func main() async {
        do { try await exercise() } catch { print("FAIL",error);exit(1) }
    }
    static func exercise() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named:.darkAqua)
        let root = URL.currentDirectory().standardizedFileURL
        try check(ReviewStore.storageDirectory.path.hasPrefix(root.path+"/") && ProcessInfo.processInfo.processName.hasPrefix("VideoNestScrub66-"),"isolated test only")
        let one = root.appending(path:"A.mov"), two = root.appending(path:"B.mov")
        try await makeMovie(one)
        let editor = ClipEditor()
        editor.player.isMuted = true
        editor.load(one,at:1)
        try await wait("load MOV"){ editor.busy == nil && editor.player.currentItem?.status == .readyToPlay }
        let player = editor.player
        guard let item = player.currentItem else { throw Fault(note:"MOV") }
        let display = AVPlayerItemVideoOutput(pixelBufferAttributes:nil)
        item.add(display)
        for new in ProcessInfo.processInfo.environment["VN_SKIP_MEASUREMENT"] == "1" ? [] : [false,true] {
            for reverse in [false,true] {
                let from = reverse ? 5.0 : 1.0, to = 6 - from
                editor.seek(from)
                try await Task.sleep(for:.milliseconds(150))
                var frames = Set<Int64>()
                for n in 1...96 {
                    let t = from + (to-from)*Double(n)/96
                    if new { editor.scrubPlayhead(t) } else { editor.seek(t) }
                    try await Task.sleep(for:.milliseconds(8))
                    var pts = CMTime.invalid
                    if display.copyPixelBuffer(forItemTime:player.currentTime(),itemTimeForDisplay:&pts) != nil && pts.isNumeric {
                        frames.insert(Int64((pts.seconds*600).rounded()))
                    }
                }
                editor.finishDrag()
                try await wait("release"){ abs(player.currentTime().seconds-to)<0.0001 }
                print(new ? "coalesced" : "exact",reverse ? "backward" : "forward",frames.count,"unique PTS / 96 samples")
            }
        }
        item.remove(display)
        editor.select(start:0.4,end:0.9)
        let g = PreviewGesture()
        func move(_ dx:CGFloat,_ dy:CGFloat,_ phase:NSEvent.Phase,_ momentum:Bool=false)->Bool {
            g.update(dx:dx,dy:dy,phase:phase,momentum:momentum,start:{editor.beginScrub()})
        }
        try check(!move(1,9,.began) && !move(10,0,.changed),"vertical")
        try check(move(40,0,.began) && move(-8,0,.changed) && move(0,0,.ended),"horizontal")
        try check(move(40,0,.changed,true),"momentum")
        try await wait("gesture exact"){abs(player.currentTime().seconds-2)<0.0001}
        try check(editor.timeline?.start == 0.4 && editor.timeline?.end == 0.9 && editor.timeline?.time == 2,"selection")
        editor.play()
        try await wait("start play"){player.rate > 0}
        try check(move(-200,0,.began) && move(0,0,.ended),"clamp")
        try await wait("restart playback"){ player.rate > 0 && player.currentTime().seconds < 1 }
        editor.stop()
        editor.boundary(true,0.6,dragging:true)
        editor.boundary(true,0.5,dragging:true)
        editor.finishDrag()
        try await wait("trim"){abs(player.currentTime().seconds - (editor.timeline?.start ?? -1))<0.0001}
        editor.undo()
        try await wait("undo ready"){editor.busy == nil && player.currentItem?.status == .readyToPlay}
        try check(editor.timeline?.start == 0.4,"undo trim once")
        print("PASS gesture, selection, resume and trim undo")
        editor.markRange()
        editor.select(start:1.1,end:1.5)
        editor.markRange()
        for mode in [ClipEditor.Output.selection,.joined,.separate] {
            let before = editor.timeline
            editor.previewOutput(mode)
            try await wait("build preview"){editor.outputPreview != nil}
            guard let q = editor.outputPreview else { throw Fault(note:"queue") }
            for i in 1...2 {
                if i == 2 { editor.replayOutput() }
                try await wait("start preview"){q.currentTime().seconds > 0.10 && q.rate > 0}
                if mode == .separate { try await wait("second item"){ q.items().count == 1 && q.currentTime().seconds > 0.10 } }
                try await wait("rewound with image"){q.currentItem?.status == .readyToPlay && q.rate == 0 && q.currentTime().seconds < 0.01}
                try check(q.items().count == (mode == .separate ? 2 : 1),"replenish")
            }
            editor.endOutputPreview()
            try check(editor.timeline == before,"timeline changed")
            print("PASS",mode,"twice, edit intact")
        }
        try await views(editor,root)
        try await other(one,two)
    }
    static func views(_ editor:ClipEditor,_ root:URL) async throws {
        let p = NSPanel(contentRect: NSRect(x:-30000,y:-30000,width:980,height:660),
            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.alphaValue = 0
        p.hidesOnDeactivate = false
        let host = NSHostingView(rootView:ClipEditorView(editor:editor,close:{_ in}))
        p.contentView = host
        p.orderFrontRegardless()
        defer { p.orderOut(nil) }
        func areas(_ view:NSView) -> [ScrubArea] {
            if let area = view as? ScrubArea {return [area]}
            return view.subviews.flatMap { areas($0) }
        }
        try await Task.sleep(for:.milliseconds(220))
        let count = areas(host).filter { $0.start != nil && !$0.visibleRect.isEmpty }.count
        try check(count >= 2,"missing regions \(count)")
        editor.focus = true
        try await Task.sleep(for:.milliseconds(330))
        func capture(_ view:NSView, _ title:String = "") throws -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw Fault(note:"snapshot") }
            view.cacheDisplay(in:view.bounds,to:rep)
            if !title.isEmpty { try rep.representation(using:.png,properties:[:])?.write(to:root.appending(path:title+".png")) }
            return rep
        }
        var checks = 0
        for first in [true,false] {
            for delta in [1,-1,1,-1] {
                editor.nudge(first,by:delta)
                for ms in [1,8,50] {
                    try await Task.sleep(for:.milliseconds(ms))
                    let rep = try capture(host,checks==0 ? "focus" : "")
                    for x in [0.25,0.75] {
                        let c = rep.colorAt(x:Int(Double(rep.pixelsWide)*x),y:rep.pixelsHigh*2/5)?.usingColorSpace(.deviceRGB)
                        try check((c?.redComponent ?? 0)>0.18,"dark flash \(checks)")
                        checks += 1
                    }
                }
            }
        }
        print("PASS Focus Trim",checks,"image samples;",count,"Quick Edit gesture regions")
        let m = GraphiteModel()
        m.section = .studio
        let home = NSHostingView(rootView:GraphiteHome(model:m,targeted:false,perform:{_ in}))
        p.contentView = home
        try await Task.sleep(for:.milliseconds(180))
        _ = try capture(home,"home")
        UserDefaults.standard.set(true,forKey:ProjectSetupModel.skipKey)
        let playback = Playback()
        playback.requestProject(browsePresets:true)
        guard let setup = playback.projectSetup, setup.mode == .preset else { throw Fault(note:"preset mode") }
        let plans = setup.presets.filter { $0.builtIn && $0.production != nil }
        try check(plans.count == 14 && setup.skipNext,"production plans")
        for plan in plans {
            setup.selectPreset(plan)
            try check(setup.production != nil && setup.presetName == plan.name,"preset \(plan.name)")
        }
        setup.onCancel()
        try check(playback.projectSetup == nil,"cancel setup")
        print("PASS 14 production presets, explicit chooser bypasses shortcut, cancel")
    }
    static func other(_ one:URL,_ two:URL) async throws {
        let source = try await NLEImport.scan(one)
        let film = NLESequence(name:"test",settings:.init(width:320,height:180),tracks:[
            NLETrack(name:"V1",kind:.video),NLETrack(name:"A1",kind:.audio)])
        let seed = NLEProject(sources:[source],sequences:[film],activeSequenceID:film.id)
        let project = try await StudioCard.assemble([StudioCard(source:source)],project:seed,index:0,newSequence:false,routing:.init(),motion:false)
        let nle = NLEPlayback()
        nle.load(project,sequenceID:film.id,at:0)
        try await wait("Studio"){nle.frame != nil}
        guard let drag = nle.beginScrub() else { throw Fault(note:"NLE") }
        drag.move(80);drag.move(-40);drag.finish(resume:true)
        try await wait("Studio frame"){ nle.frameTick == Int64(NLETime.scale)*2 }
        nle.shutdown()
        let store = NLEDocumentStore(directory:ReviewStore.storageDirectory)
        let url = one.deletingLastPathComponent().appending(path:"layout.vnedit")
        _ = try store.save(project,to:url)
        let saved = try Data(contentsOf:url)
        let layout = try await ProjectLaunch.layout(from:url,store:store)
        let unchanged = try Data(contentsOf:url)
        try check(saved == unchanged && layout.sources.isEmpty && layout.sequences.first?.tracks.map{$0.name} == project.sequences.first?.tracks.map{$0.name},"layout")
        print("PASS Studio frame and reuse layout, original unchanged")
        try FileManager.default.copyItem(at:one,to:two)
        guard let left = DuplicateFile(one), let right = DuplicateFile(two) else { throw Fault(note:"pair") }
        let pair = DuplicateComparisonPlayer()
        await pair.load([left,right],offsets:[:],selected:one)
        guard let scrub = pair.beginScrub() else { throw Fault(note:"pair load") }
        scrub.move(60);scrub.move(-20);scrub.finish(resume:true)
        try await wait("pair sync"){ pair.sides.count == 2 && pair.sides.allSatisfy{ abs($0.player.currentTime().seconds-2)<0.02 } }
        pair.stop()
        print("PASS synchronized duplicate previews")
    }
}
