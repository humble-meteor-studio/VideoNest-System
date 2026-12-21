// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import SwiftUI
import AppKit

@main @MainActor enum StudioProgress64 {
    struct Fault: Error { let note: String }
    static func require(_ value: Bool, _ why: String) throws {
        if !value { throw Fault(note: why) }
    }
    static func wait(_ why: String, until: () -> Bool) async throws {
        for _ in 0..<180 {
            if until() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Fault(note: why)
    }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }

    static func exercise() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path,
              ReviewStore.storageDirectory.path.hasPrefix(root.path + "/") else { throw Fault(note:"Use StudioProgress64.sh") }
        let source = try await NLEImport.scan(root.appending(path:"Portrait.mp4"))
        let card = StudioCard(source:source)
        let film = NLESequence(name:"Portrait test", settings:.init(width:320,height:180), tracks:[
            NLETrack(name:"V1",kind:.video), NLETrack(name:"A1",kind:.audio)])
        let seed = NLEProject(sources:[source],sequences:[film],activeSequenceID:film.id)
        let project = try await StudioCard.assemble([card],project:seed,index:0,newSequence:false,routing:.init(),motion:false)
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let doc = try store.save(project, to:root.appending(path:"Two formats.vnedit"))
        let model = try SequenceEditor(project, file:doc, store:store)
        let editor = ClipEditor()
        editor.activateProject(model)
        defer { model.shutdown(discard:true) }
        let panel = NSPanel(contentRect: NSRect(x:-30000,y:-30000,width:860,height:620),
                            styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView:SequenceWorkspace(editor:editor,model:model,player:model.player,close:{}))
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func snapshot(_ title: String, _ view: NSView, immediate:Bool = false) async throws {
            if !immediate { try await Task.sleep(for:.milliseconds(240)) }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw Fault(note:"bounds") }
            view.cacheDisplay(in:view.bounds,to:rep)
            guard let data = rep.representation(using:.png,properties:[:]) else { throw Fault(note:"image") }
            try data.write(to:root.appending(path:title + ".png"))
            print(title,view.bounds.size)
        }
        if ProcessInfo.processInfo.environment["VN_DESTINATION_ONLY"] == "1" {
            let seq = model.sequence
            model.verify(at:0)
            try require(model.checkingMedia && !model.offline.isEmpty,"validation not in progress")
            let check = NSHostingView(rootView:StudioQualityView(model:model).background(EditSurfaceStyle.base))
            panel.contentView = check
            panel.setContentSize(check.fittingSize)
            try await snapshot("Validating",check,immediate:true)
            try await wait("media validation") { !model.checkingMedia && model.offline.isEmpty }
            let target = root.appending(path:"Checked movie.mp4")
            model.deliveryChoice = NLEExportOptions.Mode.mp4.rawValue
            model.deliveryPreferences[seq.id] = .init(input:seq.settings,profile:.init(seq.settings),
                template:"{name}-{n}",scope:.selected,generation:model.generation)
            model.outputChoice = .init(sequence:seq.id,destination:target,scope:.whole,mode:.mp4)
            let input = model.studioCheckInput
            try require(input.destination == target && input.span == 0..<seq.duration,"target lost before Check")
            model.outputChoice.result = try await StudioCheck.run(input,cache:model.outputChoice.cache)
            try require(model.outputChoice.result?.findings.contains(where: { $0.blocking }) == false,"blocked target")
            try await snapshot("Capacity",check)
            let output = NSHostingView(rootView:SequenceDelivery(model:model,initialMode:.mp4,queued:{}))
            panel.contentView = output
            panel.setContentSize(output.fittingSize)
            try await Task.sleep(for:.milliseconds(420))
            try await snapshot("Output",output)
            panel.contentView = nil
            try await Task.sleep(for:.milliseconds(200))
            try require(model.outputChoice.destination == target && model.outputChoice.scope == .whole &&
                        model.deliveryPreferences[seq.id]?.scope == .whole,"destination transfer")
            try require(!FileManager.default.fileExists(atPath:target.path),"check unexpectedly wrote a movie")
            print("PASS Check to Output with prior selected scope, same target and entire sequence, no file created")
            return
        }
        if ProcessInfo.processInfo.environment["VN_COMPARISON_ONLY"] == "1" {
            // The offscreen native sheet has a transparent material. Render this one
            // panel separately on the same Graphite base as the rest of the editor.
            let view = StudioDeliverySet(project:project,activeIndex:0,interval:nil,cursor:0,queued:{},startPortrait:true)
            let comparison = NSHostingView(rootView:view.background(EditSurfaceStyle.base).modifier(EditSystemAppearance()))
            panel.contentView = comparison
            panel.setContentSize(comparison.fittingSize)
            try await Task.sleep(for:.milliseconds(950))
            try await snapshot("Portrait comparison",comparison)
            print("PASS standalone portrait comparison on editor background")
            return
        }
        try await wait("missing progress") { model.currentProgress != nil }
        let guide = StudioGuide(model:model, tool:.edit, choose:{ _ in })
        let strip = StudioStrip(model:model, current:.edit, choose:{ _ in })
        func hint() -> StudioEvidence.Hint? { model.nextAdvice(guide.evidence,gap:nil,microphone:nil) }
        try require(model.currentDelivery == .none && model.currentCheck == .unchecked, "false completion")
        try require(project.sequences[0].settings.width > project.sequences[0].settings.height &&
                    guide.evidence.portrait && hint() == .vertical && guide.reason(.vertical).1 == .formats,
                    "landscape sequence with portrait original")
        try await snapshot("Preview advice",host)
        let at = model.player.position, selected = model.selection
        model.guideJump = guide.reason(.vertical).1
        try await wait("missing comparison sheet") { model.previewFormats && panel.attachedSheet?.contentView != nil }
        try await Task.sleep(for:.milliseconds(900))
        if let sheet = panel.attachedSheet?.contentView { try await snapshot("Both formats",sheet) }
        model.previewFormats = false
        try await wait("comparison not dismissed") { panel.attachedSheet == nil }
        try require(!model.exportOptions && model.player.position == at && model.selection == selected && project == model.project,
                    "comparison changed edit")
        print("PASS portrait metadata and direct comparison, cancel preserves edit, selection and position")

        model.outputChoice.sequence = model.sequence.id
        model.outputChoice.mode = .mp4
        let check = try await StudioCheck.run(model.studioCheckInput,cache:model.outputChoice.cache)
        try require(!check.findings.contains(where: { $0.blocking }), "unexpected blocker")
        model.outputChoice.result = check
        model.rememberCheck(check)
        try await wait("check not observed") { model.currentProgress != nil }
        let warning = StudioCheck.Finding(text:"Test warning",tick:0,clip:nil,tool:.edit)
        model.outputChoice.result?.findings.append(warning)
        try require(model.currentCheck == .review && hint() == .inspect, "warning")
        model.skipAdvice(.inspect, guide.evidence, gap:nil, microphone:nil)
        try require(hint() == .output, "skipped warning prevented optional export")
        try require(StudioMemory.load(project).pages[model.sequence.id]?.skips.count == 1, "skip did not persist")
        model.outputChoice.accepted = Set(model.outputChoice.result!.findings.map(\.id))
        try require(model.currentCheck == .ready && hint() == .output && strip.badge(.check)?.icon == "checkmark",
                    "ready did not advance")
        model.outputChoice.result?.findings.append(.init(text:"Test blocker",tick:0,clip:nil,tool:.edit,blocking:true))
        try require(model.currentCheck == .blocked && hint() == .inspect, "blocker")
        model.restoreAdvice()
        model.outputChoice.result = check
        model.outPoint = model.indexed.duration/2
        model.outputChoice.marked = true
        try require(model.currentCheck == .changed && model.verticalInterval == 0..<(model.indexed.duration/2),
                    "stale range")
        model.outputChoice.marked = false
        model.deliveryChoice = NLEExportOptions.Mode.audio.rawValue
        try require(model.currentCheck == .changed, "stale audio profile")
        model.deliveryChoice = NLEExportOptions.Mode.mp4.rawValue
        try await snapshot("Checked",host)
        try require(model.currentCheck == .ready && hint() == .output, "check loop")
        print("PASS check, injected warning and blocker, acceptance, range and audio profile")

        let queue = NLEExportQueue.shared
        let url = root.appending(path:"Film.mp4")
        let job = try NLEExportJob(project:model.project,sequenceID:model.sequence.id,to:url,options:.init(mode:.mp4))
        try await queue.pause()
        _ = try await queue.enqueue(job)
        try await wait("missing queue signal") { model.currentDelivery == .inQueue && hint() == .queue }
        try await queue.resume()
        try await wait("missing delivery signal") { model.currentDelivery == .verified }
        try require(strip.badge(.export)?.icon == "checkmark" && hint() == .finished, "delivery loop")
        try await snapshot("Delivered",host)
        model.update { doc, i in doc.sequences[i].tracks[0].clips[0].opacity = 0.6 }
        try require(strip.badge(.export)?.icon != "checkmark", "badge retained after edit")
        try await wait("missing revision change") { model.currentDelivery == .earlier && hint() == .check }
        try await snapshot("Changed",host)
        model.undo(redo:false)
        try await wait("undo did not restore receipt") { model.currentDelivery == .verified }
        try Data("Replacement in disposable test folder".utf8).write(to:url,options:.atomic)
        NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
        try await wait("stale receipt") { model.currentDelivery == .unavailable && hint() == .missing }
        print("PASS MP4 queued, verified, changed, undo, replaced file rejected on simulated activation")
        for (status,action) in [(StudioDeliveryStatus.failed,StudioEvidence.Hint.retry),(.partial,.finished),(.ancillary,.finished)] {
            if let progress = model.currentProgress {
                model.studioProgress = .init(key:progress.key,revision:progress.revision,originalsUnchanged:true,delivery:status)
            }
            try require(hint() == action && strip.badge(.export)?.icon != "checkmark","false full delivery")
        }
        print("PASS simulated failed, excerpt and ancillary statuses never show full film completion")
    }
}
