// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVKit

// Local clicks in a transparent test panel. Picker results are supplied at
// the callbacks. No global pointer input or interaction with other windows.
@main @MainActor enum Welcome {
    struct Failure: Error { let message: String }
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) } catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { exit(7) }
        NSApp.run()
    }

    static func run() async throws {
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(["startPaused": true, "resumeFolder": false,
            "sidebarRecursive": false], forName: UserDefaults.argumentDomain)
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else {
            throw Failure(message: "missing private profile")
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let files = try ["First.mp4", "Second.mp4"].map { name in
            let file = root.appendingPathComponent(name)
            try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: file)
            return file
        }
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                             styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        window.becomesKeyOnlyIfNeeded = true
        window.alphaValue = 0
        let p = Playback()
        p.player.isMuted = true
        let view = ZoomablePlayerView()
        view.player = p.player
        view.controlsStyle = .none
        var commands = [String]()
        let host = PlayerView(playback: p, playerView: view, fullScreenFooter: FullScreenFooter(),
            chooseFiles: { commands.append("files"); p.open([files[1]]) },
            chooseFolder: { commands.append("folder"); p.open([root]) },
            rotateVideo: { _ in }).install(in: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for (label, file, x) in [("Open Files", files[1], 115.0), ("Open Folder", files[0], 335.0)] {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(500))
            // Button implementations can consume mouse-up in a tracking loop.
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 32), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure(message: "click") }
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
                else { window.sendEvent(event) }
            }
            for _ in 0..<300 {
                if p.activeFile == file && p.phase == .ready && view.isReadyForDisplay { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard p.phase == .ready, p.activeFile == file, p.visibleFiles == files, view.isReadyForDisplay,
                  p.workspace == .player && p.clipEditor == nil else {
                print("Observed", commands, p.activeFile?.lastPathComponent ?? "-", p.phase, view.isReadyForDisplay)
                throw Failure(message: "start " + label)
            }
            print("PASS start button", label, "with injected selection,", file.lastPathComponent, "display ready")
            p.close()
        }
        guard commands == ["files", "folder"] else { throw Failure(message: "callback order") }
        await p.shutdown()
        print("PASS completed PlayerEntryWelcome")
    }
}
