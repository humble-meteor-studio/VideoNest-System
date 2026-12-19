// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum ProjectSheet {
    struct Issue: Error { let message: String }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 40) { exit(7) }
        NSApp.run()
    }

    static func wait(_ title: String, _ condition: () -> Bool) async throws {
        for _ in 0..<120 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Issue(message: title)
    }

    static func run() async throws {
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else {
            throw Issue(message: "missing test profile")
        }
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.set(false, forKey: ProjectSetupModel.skipKey)
        UserDefaults.standard.removeObject(forKey: ProjectSetupModel.defaultKey)
        let window = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 900, height: 560),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.becomesKeyOnlyIfNeeded = true
        window.hidesOnDeactivate = false
        let p = Playback()
        p.player.isMuted = true
        let view = ZoomablePlayerView()
        view.player = p.player
        view.controlsStyle = .none
        let host = PlayerView(playback: p, playerView: view, fullScreenFooter: FullScreenFooter(),
                              chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in },
                              homeAction: { if $0 == .newProject { p.requestProject() } }).install(in: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil); p.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        p.requestProject()
        try await wait("Home sheet") { window.attachedSheet != nil }
        guard let setup = p.projectSetup, let sheet = window.attachedSheet else { throw Issue(message: "home setup") }
        sheet.alphaValue = 0
        setup.name = "Sheet Test"
        setup.location = URL.currentDirectory().standardizedFileURL
        for mode in [ProjectSetupMode.automatic, .preset, .custom, .automatic] {
            setup.setMode(mode)
            try await Task.sleep(for: .milliseconds(600))
            guard let size = sheet.contentView?.bounds.size, size.width >= 710,
                  size.height >= (mode == .preset ? 580 : mode == .custom ? 546 : 434) else {
                throw Issue(message: "Sheet clipped in \(mode) at \(String(describing: sheet.contentView?.bounds.size))")
            }
            print("PASS", mode.rawValue, size)
        }
        setup.create()
        try await wait("Open Studio") { window.attachedSheet == nil && p.clipEditor?.sequenceEditor != nil }
        try await Task.sleep(for: .milliseconds(500))
        guard let editor = p.clipEditor else { throw Issue(message: "Studio") }
        editor.requestProject()
        try await wait("Studio sheet") { window.attachedSheet != nil }
        window.attachedSheet?.alphaValue = 0
        try await Task.sleep(for: .milliseconds(500))
        editor.projectSetup?.setMode(.preset)
        try await wait("Studio sheet size") { (window.attachedSheet?.contentView?.bounds.height ?? 0) >= 580 }
        editor.projectSetup?.cancel()
        try await wait("Dismiss Studio sheet") { window.attachedSheet == nil && editor.projectSetup == nil }
        guard editor.projects.count == 1 else { throw Issue(message: "extra tab") }
        p.endEditing(nil)
        print("PASS Home and Studio sheet creation, tab sizing and cancellation")
    }
}
