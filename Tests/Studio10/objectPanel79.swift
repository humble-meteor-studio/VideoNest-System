// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit
@testable import PlayerCore
@main @MainActor enum CheckPanel79 {
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try await run() }
        catch { print("FAIL",error);exit(1) }
    }
    static func capture(_ view:some View,_ filename:String,_ width:CGFloat,_ height:CGFloat, editor:SequenceEditor? = nil) async throws {
        let surface = NSHostingView(rootView:view.preferredColorScheme(.dark))
        let window = NSPanel(contentRect:.init(x:-30000,y:-30000,width:width,height:height),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.becomesKeyOnlyIfNeeded = true;window.hidesOnDeactivate = false;window.alphaValue = 0;window.ignoresMouseEvents = false;window.contentView = surface
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for:.milliseconds(800))
        surface.layoutSubtreeIfNeeded()
        let rep = surface.bitmapImageRepForCachingDisplay(in:surface.bounds)!
        surface.cacheDisplay(in:surface.bounds,to:rep)
        if let editor {
            let frame = editor.sequence.settings.frameDuration!
            let item = editor.sequence.pictureLayers![0]
            for leading in [true,false] {
                let px = 732 * Double(frame) / Double(editor.sequence.duration)
                let x = leading ? 208 + 732 * Double(item.start)/Double(editor.sequence.duration) + 6 : 934
                for (i,t) in [NSEvent.EventType.leftMouseDown,.leftMouseDragged,.leftMouseDragged,.leftMouseUp].enumerated() {
                    let v = NSEvent.mouseEvent(with:t,location:.init(x:x+Double(min(2,i))*px*(leading ? 1 : -1),y:surface.bounds.height - 74),
                        modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                    window.sendEvent(v); surface.layoutSubtreeIfNeeded(); surface.displayIfNeeded(); CATransaction.flush()
                    try await Task.sleep(for:.milliseconds(50))
                }
                let result = editor.sequence.pictureLayers![0]
                print("Layer after drag",result.start,result.end)
                let expected = ((item.end - 2*frame + frame/2) / frame) * frame
                guard leading ? result.start == item.start+2*frame : result.end == expected else {
                    throw SequenceImport.Issue("drag failed")
                }
                editor.undo(redo:false)
                guard editor.sequence.pictureLayers == [item] else { throw SequenceImport.Issue("drag undo") }
                print("PASS drag, undo", leading ? "start":"end")
            }
        }
        try rep.representation(using:.png,properties:[:])!.write(to:URL.currentDirectory().appending(path:filename))
    }
    static func run() async throws {
        let root = URL.currentDirectory()
        let store = NLEDocumentStore(directory:root.appending(path:"profile"))
        var p = try store.open(root.appending(path:"masked.vnedit")).project
        let seq = p.sequences[0], clip = seq.tracks[0].clips[0]
        let layer = PictureLayer(start:0,end:clip.duration,effect:.init(kind:.warm))
        p.sequences[0].pictureLayers = [layer]
        let editor = try SequenceEditor(p,store:store)
        defer { editor.shutdown(discard:true) }
        editor.selection = [clip.id]
        try await capture(MotionPanel77(model:editor,clip:clip,items:[clip],color:false),"panel.png",720,570)
        let frame = seq.settings.frameDuration!
        let next = layer.trimmed79(startEdge:true,to:frame*3,frame:frame,duration:clip.duration)
        editor.update { doc,i in doc.sequences[i].pictureLayers = [next] }
        guard editor.sequence.pictureLayers == [next] else { throw SequenceImport.Issue("commit") }
        editor.undo(redo:false)
        guard editor.sequence.pictureLayers == [layer] else { throw SequenceImport.Issue("undo") }
        editor.undo(redo:true)
        guard editor.sequence.pictureLayers == [next] else { throw SequenceImport.Issue("redo") }
        let timeline = NLETimelineView(model:editor,manageTracks:{},project:editor.project,sequence:editor.sequence,
            player:editor.player,selection:.constant(editor.selection), seek:editor.player.seek,edit:editor.apply,
            command:editor.command, moveMark:editor.moveMark,trackAction:{_,_ in},roll:{_,_ in},
            editKey:{_,_ in},resize:{_ in},beginDrag:{})
        try await capture(timeline,"timeline.png",940,240,editor:editor)
        print("PASS panel and timeline, commit/undo/redo")
    }
}
