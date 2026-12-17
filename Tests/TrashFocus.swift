// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit

@MainActor func smokeBridge(_ app: Playback, _ host: NSWindow) async {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["VN_BRIDGE_FOLDER"], let session = env["VIDEONEST_REGRESSION_DIR"],
          let delegate = NSApp.delegate as? VideoNestApp else { print("FAIL missing focus fixture"); exit(2) }
    let dir = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    let root = dir.deletingLastPathComponent()
    guard root.deletingLastPathComponent() == URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath(), root.lastPathComponent.hasPrefix("vn-focus."),
          URL(fileURLWithPath: session).resolvingSymlinksInPath().path == root.appending(path: "session").path, dir.lastPathComponent == "clips" else { print("FAIL unexpected fixture path"); exit(2) }
    let files = (1...3).map { dir.appending(path: "Focus-\($0)-\(root.lastPathComponent).mp4") }
    let full = env["VN_FOCUS_FULLSCREEN"] == "--fullscreen"
    let player = delegate.playerView
    func delay(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func fail(_ why: String) -> Never {
        print("FAIL", why, app.phase, app.visibleVideoCount, "key", host.isKeyWindow, "responder", String(describing: host.firstResponder.map { type(of: $0) }))
        if app.canUndoTrash { app.undoTrash() }
        exit(1)
    }
    func wait(_ why: String, _ condition: () -> Bool) async {
        for _ in 0..<160 {
            if condition() { return }
            await delay(25)
        }
        fail(why)
    }
    func key(_ code: UInt16, _ text: String, command: Bool = false) {
        guard NSApp.isActive, NSApp.keyWindow === host else { fail("lost key window") }
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: command ? .command : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { fail("key synthesis") }
            NSApp.sendEvent(event)
        }
    }
    app.player.isMuted = true
    NSApp.activate()
    host.makeKeyAndOrderFront(nil)
    app.open([dir])
    await wait("initial playback") { app.phase == .ready && app.canTrash }
    await delay(350)
    if full {
        host.toggleFullScreen(nil)
        await wait("full screen") { delegate.fullScreenFooter.isFullScreen }
    } else {
        NSApp.activate()
        host.makeKeyAndOrderFront(nil)
    }
    await wait("active player") { NSApp.isActive && host.isKeyWindow }
    let style = player.controlsStyle
    // Reproduce the disappearing first responder of the 3.1.0 AVKit panel,
    // then exercise today's player with the sidebar open in Review Mode.
    for review in [false, true] {
        player.controlsStyle = review ? style : .floating
        delegate.fullScreenFooter.setPinned(review)
        if review { app.startReview() }
        await wait("ready to remove") { app.canTrash && app.phase == .ready && !app.isPaused }
        await delay(180)
        guard app.activeFile?.resolvingSymlinksInPath() == files[0], app.visibleVideoCount == 3,
              app.openError == nil, !app.canUndoTrash else { fail("unexpected selection") }
        if review {
            ReviewKey.trash.run(app)
        } else {
            host.makeFirstResponder(player)
            guard host.firstResponder !== host, !(host.firstResponder is NSText) else { fail("focus transport") }
            key(51, "\u{8}", command: true)
        }
        await wait("next video") { app.activeFile?.resolvingSymlinksInPath() == files[1] && app.phase == .ready && !app.isPaused }
        guard !FileManager.default.fileExists(atPath: files[0].path), app.canUndoTrash else { fail("trash") }
        key(49, " ")
        await wait("Space") { app.isPaused }
        key(125, "\u{F701}")
        await wait("Down") { app.activeFile?.resolvingSymlinksInPath() == files[2] && app.phase == .ready }
        key(6, "z", command: true)
        await wait("Undo") { app.activeFile?.resolvingSymlinksInPath() == files[0] && app.phase == .ready && !app.canUndoTrash }
        guard FileManager.default.fileExists(atPath: files[0].path) else { fail("restore") }
        print("PASS Trash, Space, Down and Undo without a click. Review", review)
    }
    delegate.fullScreenFooter.setPinned(false)
    delegate.fullScreenFooter.resetSidebar()
    await delay(300)
    delegate.fullScreenFooter.focusSearch()
    await wait("explicit search focus") { host.firstResponder is NSText }
    key(49, " ")
    await wait("search receives Space") { app.sidebarQuery == " " }
    print("PASS explicit search still receives text")
    if full {
        host.toggleFullScreen(nil)
        await wait("leave full screen") { !delegate.fullScreenFooter.isFullScreen }
    }
    await app.shutdown()
    exit(0)
}
