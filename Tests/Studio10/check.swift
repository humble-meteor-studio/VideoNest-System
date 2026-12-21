// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
@testable import PlayerCore
@main @MainActor enum Check77 {
    static let root = URL.currentDirectory()
    static let unit = NLETime.scale/25
    static let store = NLEDocumentStore(directory:root.appending(path:"profile"))
    static func url(_ s:String) -> URL { root.appending(path:s) }
    static func ensure(_ ok:Bool,_ why:String) throws { if !ok { throw SequenceImport.Issue(why) } }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try await run();print("PASS") } catch { print("FAIL",error);exit(1) }
    }
    static func sample(_ file:String) async throws -> NLEProject {
        let s = try await NLEImport.scan(url(file+".mov"))
        let c = NLEClip(sourceID:s.id,start:0,sourceIn:0,sourceOut:s.duration)
        let seq = NLESequence(name:file,settings:.init(width:320,height:192),tracks:[.init(name:"V1",kind:.video,clips:[c])])
        return NLEProject(sources:[s],sequences:[seq],activeSequenceID:seq.id)
    }
    static func render(_ p:NLEProject) throws -> NLEPicture { try NLEPicture(p,sequenceID:p.activeSequenceID!) }
    static func run() async throws {
        let task = CommandLine.arguments[1]
        let old = try store.open(url("old.vnedit"))
        let seq = old.project.sequences[0]
        let clip = seq.tracks[0].clips[0]
        let renderer = try render(old.project)
        if task == "shake" {
            let p = try await sample("shake")
            let item = p.sequences[0].tracks[0].clips[0]
            let engine = try render(p)
            let cancel = Task { try await engine.analyze77(item,draft:.init(),camera:true,anchor:0,range:0...item.sourceOut) }
            cancel.cancel()
            do { _ = try await cancel.value;throw SequenceImport.Issue("analysis ignored cancellation") } catch is CancellationError {}
            let m = try await engine.analyze77(item,draft:.init(),camera:true,anchor:0,range:0...item.sourceOut)
            try ensure(m.camera.count == 2700,"frame count")
            let bounds = CGRect(x:0,y:0,width:320,height:192)
            var before = 0.0, after = 0.0
            var last:CGPoint?, initial:CGPoint?
            for v in m.camera {
                let xf = m.correction(v.time,bounds)
                let point = CGPoint(x:v.x*320+160,y:96-v.y*192)
                let sample = point.applying(xf)
                let zoom = hypot(xf.a,xf.b)
                try ensure(zoom <= 1/(1-m.crop)+0.0001,"crop")
                for x in [0.0,320.0] { for y in [0.0,192.0] {
                    let source = CGPoint(x:x,y:y).applying(xf.inverted())
                    try ensure(bounds.insetBy(dx:-0.01,dy:-0.01).contains(source),"edge")
                }}
                if let last,let initial {
                    before += hypot(initial.x-point.x,initial.y-point.y)
                    after += hypot(last.x-sample.x,last.y-sample.y)
                }
                last = sample; initial = point
            }
            print("P05",m.camera.count,before,after,"lost",m.camera.filter(\.lost).count,"rotation",m.camera.map { abs($0.angle) }.max()!)
            try ensure(before > 0 && after < before,"shake")
            return
        }
        if task == "color" {
            let a = try await sample("color"), b = try await sample("ref")
            let from = try await ColorMatch77.Stats(render(a).frame(at:0))
            let to = try await ColorMatch77.Stats(render(b).frame(at:0))
            let fit = ColorMatch77.fit(from,to)
            var graded = a
            graded.sequences[0].tracks[0].clips[0].match77 = fit
            let after = try await ColorMatch77.Stats(render(graded).frame(at:0))
            func delta(_ x:ColorMatch77.Stats) -> Double { zip(x.mean,to.mean).map { abs($0-$1) }.reduce(0,+) }
            print("P02",delta(from),delta(after),fit)
            try ensure(delta(after) < delta(from),"color difference")
            let editor = try SequenceEditor(a,store:store)
            defer { editor.shutdown(discard:true) }
            try editor.commit(graded);editor.undo(redo:false)
            try ensure(editor.project.sequences == a.sequences,"undo")
            return
        }
        if task == "ui" {
            let editor = try SequenceEditor(old.project,store:store)
            defer { editor.shutdown(discard:true) }
            editor.selection = [clip.id]
            for color in [false,true] {
                let tool = MotionPanel77(model:editor,clip:clip,items:[clip],color:color)
                let view = NSHostingView(rootView:tool.preferredColorScheme(.dark))
                let window = NSWindow(contentRect:.init(x:0,y:0,width:720,height:570),styleMask:[.titled],backing:.buffered,defer:false)
                window.alphaValue = 0;window.ignoresMouseEvents = true;window.contentView = view
                window.orderFrontRegardless()
                try await Task.sleep(for:.milliseconds(850))
                view.layoutSubtreeIfNeeded()
                let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                view.cacheDisplay(in:view.bounds,to:rep)
                try rep.representation(using:.png,properties:[:])!.write(to:url(color ? "match.png":"track.png"))
                window.orderOut(nil)
            }
            return
        }
        if task == "flow" {
            var p = old.project
            var ramp = Ramp77()
            ramp.method = .flow
            ramp.blur = 0.24
            let r = NLESpeedCurve.multi(ramp)
            let slice = r.slice(0.13,0.87)
            for i in 0...100 {
                let u = Double(i)/100
                let expected = (r.progress(at:0.13+0.74*u)-r.progress(at:0.13))/(r.progress(at:0.87)-r.progress(at:0.13))
                try ensure(abs(slice.progress(at:u)-expected)<1e-8,"split")
            }
            for i in 0...1 { p.sequences[0].tracks[i].clips[0].ramp = r }
            let engine = try render(p)
            try await engine.still(at:unit*9,to:url("speed2.png"))
            print("P08 fallback",await engine.flowFallback77)
            try await NLEWriter.write(p,sequenceID:seq.id,to:url("flow2.mov"))
            try ensure(try await NLEImport.scan(url("flow2.mov")).presentationTimes.count == 50,"speed frames")
            return
        }
        var m = StudioMotion77()
        let pin = CGPoint(x:90.0/320,y:76.0/192)
        m.pin(pin,at:unit*10)
        m = try await renderer.analyze77(clip,draft:m,camera:false,anchor:unit*10,range:0...clip.sourceOut)
        print("P01 initial",m.warnings(clip),m.subject[0],m.subject[10],m.subject[22],m.subject[27],m.subject[49])
        try ensure(m.needsReview(clip),"no occlusion warning")
        for i in [22,27] { m.pin(.init(x:Double(40+5*i)/320,y:76.0/192),at:unit*Int64(i)) }
        m = try await renderer.analyze77(clip,draft:m,camera:false,anchor:unit*27,range:unit*15...unit*39)
        try ensure(m.subject[10].locked && m.subject[22].locked && m.subject[27].locked,"pin")
        m.bridgeLoss()
        var p = old.project
        var item = clip
        var mask = PictureMask()
        mask.shape = .rectangle; mask.effect = .cover;mask.box.width = 0.19
        try m.attach(mask,to:&item)
        item.motion77 = m
        p.sequences[0].tracks[0].clips[0] = item
        do { _ = try store.save(p,to:old.revision.url,replacing:old.revision);throw SequenceImport.Issue("overwrote old") }
        catch NLEDocument.Failure.version {}
        print("post",m.warnings(item)); try ensure(!m.needsReview(item),"lost after correction")
        let path = url("corrected.vnedit")
        _ = try store.save(p,to:path)
        let read = try store.open(path)
        try ensure(read.revision.v10 && read.project == p,"roundtrip")
        let queue = NLEExportQueue(directory:url("queue2"))
        try await queue.pause()
        _ = try await queue.enqueue(NLEExportJob(project:read.project,sequenceID:seq.id,to:url("covered2.mov")))
        let square = StudioMotion77.version(p.sequences[0],ratio:1)
        let phone = StudioMotion77.version(p.sequences[0],ratio:9.0/16)
        p.sequences[0].tracks[0].clips[0].masks = nil
        try await queue.resume()
        for _ in 0..<400 {
            let snap = try await queue.snapshot()
            if snap.rows.first?.done == true { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        try ensure(try await queue.snapshot().rows.first?.done == true,"queue2")
        try ensure(square.settings.width == square.settings.height && seq.settings.width == 320,"original")
        p.sequences.append(phone);p.sequences.append(square);p.activeSequenceID = phone.id
        try await NLEWriter.write(p,sequenceID:phone.id,to:url("portrait2.mov"))
        try await NLEWriter.write(p,sequenceID:square.id,to:url("square.mov"))
        print("P01 P06 S02",m.warnings(item),phone.settings.width,phone.settings.height)
    }
}
