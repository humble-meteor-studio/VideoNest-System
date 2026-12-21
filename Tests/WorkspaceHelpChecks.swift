// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum WorkspaceHelpChecks {
    struct Failure: Error { let message: String }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let root = URL.currentDirectory().resolvingSymlinksInPath()
        guard root.lastPathComponent.hasPrefix("vn-help86."),
              root.appending(path:"profile").path == ReviewStore.storageDirectory.resolvingSymlinksInPath().path
        else { throw Failure(message:"Use WorkspaceHelp.sh") }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused:true, "reviewAdvance":true,
            "resumeFolder":false, "sidebarRecursive":false, "sidebarAutoplay":false], forName:UserDefaults.argumentDomain)
        let playback = Playback()
        playback.player.isMuted = true
        var count = 0
        func expect(_ topic: String, _ home: HomeSection = .watch, _ window: NSWindow? = nil) throws {
            let actual = WorkspaceHelp.topic(playback: playback, home: home, window: window)
            guard topic == actual, WorkspaceHelp.page(actual, in: folder)?.lastPathComponent == topic+".html" else {
                throw Failure(message:"Expected \(topic), got \(actual)")
            }
            count += 1
        }
        try expect("player-start-from-home")
        try expect("duplicates", .cleanUp)
        try expect("review-rate-a-folder", .review)
        try expect("first-trim-open-one-recording", .quickEdit)
        try expect("first-movie-pick-two-shots", .studio)
        playback.showsSceneShelf = true
        try expect("review-assemble-a-scene-collection")
        playback.showsSceneShelf = false
        playback.showsLibrary = true
        try expect("library-index-more-than-one-folder")
        playback.showsLibrary = false
        playback.showsExportQueue = true
        try expect("queue-monitor-a-batch")
        playback.showsExportQueue = false
        let setup = ProjectSetupModel()
        playback.projectSetup = setup
        try expect("media-create-a-studio-project")
        setup.mode = .preset
        try expect("media-choose-a-preset-for-a-delivery-format")
        setup.mode = .custom
        try expect("media-design-a-custom-timeline")
        playback.projectSetup = nil
        playback.workspace = .visual
        try expect("review-compare-shots-in-visual-review")
        playback.workspace = .cleanup
        try expect("review-clean-up-remove-later-files")
        playback.workspace = .studio
        try expect("panorama-animate-a-camera-move-in-360-studio")
        playback.workspace = .player
        let review = root.appending(path:"Review",directoryHint:.isDirectory)
        if FileManager.default.fileExists(atPath:review.path) {
            func wait(_ label:String, for ready:()->Bool) async throws {
                for _ in 0..<400 {
                    if ready() { return }
                    try await Task.sleep(for:.milliseconds(25))
                }
                throw Failure(message:label)
            }
            playback.open([review])
            try await wait("load practice clips") { playback.phase == .ready }
            playback.startReview()
            for decision: ReviewKey in [.keep,.again] {
                try await wait("rating enabled") { playback.canRate }
                try expect("review-rate-a-folder")
                decision.run(playback)
            }
            try await wait("pass ended") { playback.reviewPassEnded }
            try expect("review-what-happens-when-i-finish-reviewing-a-folder")
            playback.keptProposal = playback.keptSnapshot
            try expect("review-start-a-project-from-whole-takes")
            playback.keptProposal = nil
            playback.endReview()
            try expect("player")
            print("PASS folder review, summary, keepers and Done")
        }
        let editor = ClipEditor()
        playback.installEditor(editor)
        defer { editor.shutdown() }
        try expect("quick")
        editor.focus = true
        try expect("quick-choose-a-clip-and-mark-a-selection")
        editor.focus = false
        let sequence = NLESequence(name:"Test", settings:.init(), tracks:[.init(name:"V1", kind:.video),.init(name:"A1",kind:.audio)])
        let project = NLEProject(sources:[],sequences:[sequence],activeSequenceID:sequence.id)
        let model = try SequenceEditor(project, store:NLEDocumentStore(directory: ReviewStore.storageDirectory), pristine:true)
        editor.activateProject(model)
        for (tool,target) in [(StudioTool.color,"color"),(.effects,"effects"),(.audio,"audio"),(.preview,"check-watch-the-cut-first"),(.deliver,"deliver"),(.edit,"edit")] {
            model.studioPage.tool = tool
            try expect(target)
        }
        model.studioPage.tool = .review
        model.showLibrary = true
        try expect("sources-rate-unrated-clips-in-studio")
        model.showLibrary = false
        model.studioPage.tool = .audio
        model.mixerSection = .master
        try expect("audio-control-the-overall-level")
        model.mixerSection = .effects
        try expect("enhance")
        let panel = NSPanel(contentRect: NSRect(x:-30000,y:-30000,width:980,height:720), styleMask:[.borderless,.nonactivatingPanel], backing:.buffered,defer:false)
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func show<V:View>(_ view: V, in panel: NSWindow) async throws {
            let host = NSHostingView(rootView:view)
            panel.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.milliseconds(90))
        }
        for page in SettingsPage65.allCases {
            try await show(PlayerSettings(playback: playback, initial:page), in:panel)
            try expect(page.anchor, .watch, panel)
        }
        try await show(PlayerSettings(playback:playback,search:"proxy"), in:panel)
        try expect("settings",.watch,panel)
        try await show(SequenceSyncView(model:model,startWithMusic:true), in:panel)
        try expect("recording-add-background-music",.watch,panel)
        let about = VideoNestAboutWindow()
        about.window?.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(90))
        try expect("settings-check-your-version-and-licenses", .studio, about.window)
        let overlay = "quick-export-a-playable-copy"
        for visible in [false, true, false] {
            try await show(Text("Panel").guideOverlay(visible ? overlay : "").guideSection("quick"), in:panel)
            try expect(visible ? overlay : "quick", .watch, panel)
        }
        try await show(Text("Board").guideSection("storyboard-choose-clips-in-playback-order"), in:panel)
        try expect("storyboard-choose-clips-in-playback-order",.watch,panel)
        let sheet = NSPanel(contentRect:NSRect(x:0,y:0,width:400,height:300),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        sheet.alphaValue = 0
        panel.beginSheet(sheet, completionHandler: nil)
        try await show(Text("Settings").guideSection("sequences-set-frame-rate-color-depth-and-sound"),in:sheet)
        try expect("sequences-set-frame-rate-color-depth-and-sound",.watch,panel)
        try expect("sequences-set-frame-rate-color-depth-and-sound",.watch,sheet)
        panel.endSheet(sheet)
        for _ in 0..<50 where panel.attachedSheet != nil { try await Task.sleep(for:.milliseconds(20)) }
        try expect("storyboard-choose-clips-in-playback-order",.watch,panel)
        panel.contentView = nil
        try expect("enhance",.watch,panel)
        for name in ["index","missing-topic","../outside"] {
            guard WorkspaceHelp.page(name,in:folder)?.lastPathComponent == "index.html" else { throw Failure(message:name) }
        }
        guard WorkspaceHelp.page("index",in:root) == nil else { throw Failure(message:"Missing guide") }
        print("PASS",count,"context checks, nested sheet, dismissal, fallback and missing guide")
    }
}
