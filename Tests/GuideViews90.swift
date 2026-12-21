// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreImage
import AppKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum GuideViews90 {
    struct Fault: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Fault(message: why) }
    }
    static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw Fault(message: "Unsafe operation accepted")
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }
    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path: "profile").path else {
            throw Fault(message: "Use GuideViews90.sh")
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let projectFile = try store.inspect(URL(fileURLWithPath: CommandLine.arguments[1]))
        let project = projectFile.project
        let editor = ClipEditor()
        let model = try SequenceEditor(project, file: projectFile, store: store)
        editor.activateProject(model)
        defer { model.shutdown(discard: true) }
        for _ in 0..<80 where !model.ready { try await Task.sleep(for: .milliseconds(50)) }
        try check(model.ready, "preview ready")
        model.guideVisible = true
        let seed = model.sequence.tracks[0].clips[0]
        model.selection = [seed.id]
        let panel = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 800),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: SequenceWorkspace(editor: editor, model: model, player: model.player, close: {}))
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(220))
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
        }
        func snapshot(_ title: String, _ view: NSView) throws {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Fault(message: "hosting bounds")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw Fault(message: "render") }
            try data.write(to: root.appending(path: "\(title).png"))
            print(title, view.bounds.size)
        }
        func show<V: View>(_ view: V, _ title: String) async throws {
            let item = NSHostingView(rootView: view.background(EditSurfaceStyle.base).modifier(EditSystemAppearance()))
            panel.contentView = item
            panel.setContentSize(item.fittingSize)
            try await Task.sleep(for: .milliseconds(title == "Delivery Set" ? 1500 : 350))
            item.layoutSubtreeIfNeeded()
            try snapshot(title,item)
        }
        if ProcessInfo.processInfo.environment["VN_DELIVERY_ONLY"] == "1" {
            try await show(StudioDeliverySet(project:project,activeIndex:model.sequenceIndex,interval:nil,cursor:0,queued:{}),"Delivery Set")
            let current = model.sequence
            let review = StudioCheck.Input(project:project,index:model.sequenceIndex,span:0..<current.duration,settings:current.settings,mode:.mp4,destination:nil,offline:[])
            model.outputChoice.sequence = current.id
            model.outputChoice.result = try await StudioCheck.run(review, cache:model.outputChoice.cache)
            try await show(StudioQualityView(model:model),"Checked")
            try check(model.project == project, "Changed edit")
            print("PASS delivery previews and technical report")
            return
        }
        try await settle()
        model.player.seek(model.tick * 4)
        try await settle()
        let at = model.player.position
        for tool in [StudioTool.media,.edit,.color,.audio,.deliver,.edit] {
            model.guideJump = tool
            try await settle()
            try check(model.studioPage.tool == tool && model.selection == [seed.id] &&
                      model.player.position == at && model.project == project, "lost state " + tool.rawValue)
            try snapshot(tool.rawValue, host)
        }
        model.guideVisible = false
        try await settle()
        try check(model.selection == [seed.id] && model.player.position == at && model.project == project, "Free")
        try snapshot("Free",host)
        model.guideVisible = true
        panel.setContentSize(NSSize(width: 860,height: 620))
        try await settle()
        try snapshot("Compact",host)
        try await show(StudioQualityView(model: model), "Quality Control")
        model.storyboard = model.project.sources.map { StudioCard(source:$0) }
        model.storyboard[0].range = 2..<3
        try await show(StudioBoard(model: model), "Storyboard")
        try await show(StudioCompare(model: model), "Compare Versions")
        try await show(StudioQuotes(model: model), "Edit from Text")
        try check(model.project == project, "opening panel changed edit")
        print("PASS Studio workspaces and Guided / Free share unchanged timeline, selection and position")
    }
}
