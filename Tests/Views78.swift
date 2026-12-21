// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Views78 {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let cwd = URL.currentDirectory()
        let input = try await NLEImport.scan(cwd.appending(path:"follow.mov"))
        let clip = NLEClip(sourceID:input.id,start:0,sourceIn:0,sourceOut:input.duration)
        var seq = NLESequence(name:"Evening",settings:.init(width:320,height:192),tracks:[.init(name:"V1",kind:.video,clips:[clip])])
        seq.settings.signal = .hlg
        let doc = NLEProject(sources:[input],sequences:[seq],activeSequenceID:seq.id)
        let editor = try SequenceEditor(doc,store:NLEDocumentStore(directory:cwd.appending(path:"profile")),pristine:true)
        defer { editor.shutdown(discard:true) }
        editor.selection = [clip.id]
        let cues = [NLEMark(anchor:.sequence,start:0,end:NLETime.scale,text:"On the way.",isTitle:true,subtitle:true)]
        let panels = [("Color",AnyView(SequenceSettingsView(model:editor))),
                      ("Interview",AnyView(StudioInterviewView(model:editor,cues:cues,finish:{})))]
        for (name,panel) in panels {
            let view = NSHostingView(rootView:panel.fixedSize().background(Color(white:0.14)).environment(\.colorScheme,.dark).preferredColorScheme(.dark))
            let window = NSPanel(contentRect:.init(origin:.zero,size:view.fittingSize),
                styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
            window.appearance = NSAppearance(named:.darkAqua)
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.contentView = view
            window.orderFrontRegardless()
            try await Task.sleep(for:.milliseconds(800))
            window.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:cwd.appending(path:name+".png"))
            print(name,view.bounds)
            window.orderOut(nil)
        }
    }
}
