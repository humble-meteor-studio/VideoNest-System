// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AVFoundation

// Supplemental P1/P2 checks on a private copy of synthetic silent media.
@main @MainActor enum PlayerEntry {
    struct Failure: Error { let message: String }
    static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw Failure(message: label)
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults.standard
        func configure(paused: Bool, resume: Bool) {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain([PlayerPreferences.startPaused: paused, "resumeFolder": resume,
                "sidebarPinned": true, "sidebarRecursive": false, "sidebarShowFolders": true],
                forName: UserDefaults.argumentDomain)
        }
        configure(paused: false, resume: true)
        guard let session = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] else {
            throw Failure(message: "missing private profile")
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: session, isDirectory: true).appendingPathComponent("Library", isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let p = Playback()
        p.player.isMuted = true
        p.open([root])
        do {
            try await wait("empty folder") { p.hasSidebar && p.browser.root == root && p.queue == nil && p.openError == nil }
        } catch {
            print("Empty folder", root, "observed", p.browser.root as Any, p.hasSidebar, p.queue?.files as Any, p.openError as Any)
            throw error
        }
        p.close()
        let files = try ["Film 1.mp4", "Film 2.mp4", "Film 10.mp4"].map { name in
            let url = root.appendingPathComponent(name)
            try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: url)
            return url
        }
        p.open([files[1]])
        try await wait("single file with neighbours") {
            p.activeFile == files[1] && p.visibleFiles == files && p.visiblePosition == 2 &&
            p.visibleVideoCount == 3 && p.totalVideoCount == 3 && p.phase == .ready &&
            p.player.timeControlStatus == .playing && p.player.currentTime().seconds > 0.1
        }
        print("PASS empty folder, selected file, natural order, neighbours, count and playback")
        let item = p.player.currentItem
        let start = p.player.currentTime().seconds
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 252, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: ThumbnailList(playback: p, onInteraction: { _ in },
                                                        loadsImages: true, focusRequest: 0))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        for file in files {
            guard let image = await ThumbnailLoader.shared.image(for: file), image.isValid,
                  image.size.width > 0, image.size.height > 0 else { throw Failure(message: "thumbnail") }
            print("PASS sidebar loader", file.lastPathComponent, image.size)
        }
        let before = root.appendingPathComponent("Trip 2", isDirectory: true)
        let after = root.appendingPathComponent("Trip 10", isDirectory: true)
        try fm.createDirectory(at: before, withIntermediateDirectories: false)
        try await wait("folder added") { p.browser.folders == [before] }
        try fm.moveItem(at: before, to: after)
        try await wait("folder renamed") { p.browser.folders == [after] }
        try fm.removeItem(at: after)
        try await wait("folder removed") { p.browser.folders.isEmpty }
        guard item != nil, p.player.currentItem === item, p.player.timeControlStatus == .playing,
              p.activeFile == files[1], p.visibleFiles == files, p.player.currentTime().seconds > start else {
            throw Failure(message: "playback or list lost during folder edits")
        }
        print("PASS live folder add, rename and removal during advancing playback with same item")
        try await wait("clock above 1 second") { p.player.currentTime().seconds > 1 }
        p.player.pause()
        p.close()
        guard let saved = p.reviews.session(for: root), saved.file == files[1], saved.position > 1 else {
            throw Failure(message: "no saved session")
        }
        configure(paused: true, resume: true)
        p.open([root])
        try await wait("start paused at saved position") {
            p.activeFile == saved.file && p.phase == .ready && p.player.rate == 0 &&
            abs(p.player.currentTime().seconds - saved.position) <= 0.05
        }
        print("PASS paused folder resume", saved.position, p.player.currentTime().seconds)
        p.close()
        configure(paused: false, resume: false)
        p.open([root])
        try await wait("resume off") {
            p.activeFile == files[0] && p.phase == .ready && p.player.timeControlStatus == .playing
        }
        print("PASS resume disabled starts first movie")
        try fm.removeItem(at: files[0])
        try await wait("active deletion") {
            p.activeFile == files[1] && p.phase == .ready && p.player.rate == 0 &&
            p.visibleFiles == Array(files.dropFirst()) && p.visibleVideoCount == 2 && p.visiblePosition == 1
        }
        print("PASS deleted playing file selected next movie paused")
        await p.shutdown()
        await ThumbnailLoader.shared.shutdown()
        print("PASS completed PlayerEntry")
    }
}
