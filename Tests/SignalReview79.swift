// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Check79 {
    static func main() async {
        do { try await exercise() } catch { print("FAIL",error);exit(1) }
    }
    static func exercise() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let cwd = URL.currentDirectory().standardizedFileURL, profile = cwd.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { exit(2) }
        let source = try await NLEImport.scan(cwd.appending(path:"hlg.mov"))
        var settings = NLESettings(width:320,height:180)
        settings.signal = .hlg
        let tick = settings.frameDuration!
        let a = NLEClip(sourceID:source.id,start:0,sourceIn:tick,sourceOut:11*tick)
        var b = a
        b.id = UUID()
        b.start = a.end
        b.adjustments = NLEAdjustments(exposure:-1)
        var seq = NLESequence(name:"Evening",settings:settings,tracks:[.init(name:"V1",kind:.video,clips:[a,b])])
        var project = NLEProject(sources:[source],sequences:[seq],activeSequenceID:seq.id)
        let picture = try NLEPicture(project,sequenceID:seq.id)
        var values = [Int]()
        for instant in [Int64(0),b.start] {
            let frame = try await picture.outputFrame(at:instant,reference:true)
            print("Program",frame.bitsPerComponent, frame.colorSpace?.name as Any,frame.bitmapInfo,frame.alphaInfo,frame.contentHeadroom)
            let signal = try await HLGSignal79.read(frame,at:instant)
            print("Signal",signal.low,signal.high,signal.peaks,signal.clipped,signal.rgbOutside)
            precondition(signal.count == 57600 && signal.waveform.reduce(0,+) == 57600)
            values.append(signal.high)
        }
        let normal = try await picture.outputFrame(at:0,reference:false)
        precondition(normal.bitsPerComponent == 8)
        let player = NLEPlayback()
        player.referenceHLG = true
        player.muted = true
        player.load(project,sequenceID:seq.id,at:0)
        try await Task.sleep(for:.milliseconds(350))
        player.play()
        for _ in 0..<90 where player.playing { try await Task.sleep(for:.milliseconds(40)) }
        print("Transport",player.frameTick as Any,player.error as Any)
        precondition(player.frameTick == seq.duration-tick && player.frame?.bitsPerComponent == 16 && player.error == nil)
        player.shutdown()
        print("Displays",NSScreen.screens.map { [$0.maximumExtendedDynamicRangeColorComponentValue,$0.maximumPotentialExtendedDynamicRangeColorComponentValue] })
        let model = try SequenceEditor(project,store:.init(directory:profile),pristine:true)
        defer { model.shutdown(discard:true) }
        let views = [("Monitor",AnyView(HLGMonitor79(model:model))),("Client",AnyView(StudioReviewPanel79(model:model)))]
        for (name,panel) in views {
            let view = NSHostingView(rootView:panel.fixedSize().background(Color(white:0.14)).environment(\.colorScheme,.dark))
            let window = NSPanel(contentRect:.init(origin:.zero,size:view.fittingSize),styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
            window.appearance = NSAppearance(named:.darkAqua)
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.contentView=view
            window.orderFrontRegardless()
            try await Task.sleep(for:.milliseconds(750))
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:cwd.appending(path:name+".png"))
            window.orderOut(nil)
        }
        seq.settings.signal = .sdr8
        project.sequences[0] = seq
        typealias Ledger = StudioReview79
        let digest = try await Ledger.signature(seq,sources:[source])
        var cut = Ledger.Cut(name:"<script>alert(1)</script>",digest:digest,duration:seq.duration)
        let folder = try await Ledger.render(cut,project:project,sequence:seq,folder:cwd)
        let html = try String(contentsOf:folder.appending(path:"Review.html"),encoding:.utf8)
        precondition(!html.contains("<script>alert") && !html.contains(cwd.path) && html.contains(cut.id.uuidString))
        let db = Ledger(directory:profile,project:project.id,sequence:seq.id)
        let initial = try await db.load()
        let saved = try await initial.save(cut)
        let note = Ledger.Note(ms:50,author:"Daniel",text:"Shorten",resolved:true)
        let packet = Ledger.Packet(version:cut.id,notes:[note])
        let target = cwd.appending(path:"notes.json")
        try JSONEncoder().encode(packet).write(to:target,options:.withoutOverwriting)
        try cut.merge(try await Ledger.incoming(target))
        precondition(cut.notes[0].resolved == nil)
        cut.notes[0].resolved = true
        try cut.merge(packet)
        precondition(cut.notes.count == 1 && cut.notes[0].resolved == true)
        do { try cut.merge(.init(version:UUID(),notes:[note]));fatalError("wrong version") } catch {}
        do { try cut.merge(.init(version:cut.id,notes:[.init(ms:-1,author:"x",text:"bad")]));fatalError("invalid time") } catch {}
        _ = try await saved.save(cut)
        do { _ = try await saved.save(cut);fatalError("stale writer") } catch {}
        let after = try await db.load()
        precondition(after.versions.first?.notes == cut.notes)
        seq.tracks[0].clips[0].gain = 0.8
        let changed = try await Ledger.signature(seq,sources:[source])
        precondition(changed != digest)
        try await NLEMedia.verify(source)
        print("PASS offline render, version, untrusted comment, conflict, old timestamp, duplicate, resolve/reopen")
        precondition(abs(values[0]-904)<9 && abs(values[1]-810)<10)
        print("PASS HLG pre-map levels, 8-bit standard, live transport")
    }
}
