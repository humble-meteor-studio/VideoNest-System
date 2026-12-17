// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import UniformTypeIdentifiers

@MainActor private final class MenuProbe: NSObject {
    var count = 0

    @objc func began(_ note: Notification) {
        guard let menu = note.object as? NSMenu, menu.item(withTitle: "Video") != nil else { return }
        count += 1
        menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.1,
                     inModes: [.common, .eventTracking, .default])
    }

    var ended = 0
    @objc func finished(_ note: Notification) {
        guard let menu = note.object as? NSMenu, menu.item(withTitle: "Video") != nil else { return }
        ended += 1
    }
}

@MainActor func smokeBridge(_ playback: Playback, _ host: NSWindow) async {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["VN_BRIDGE_FOLDER"], let dir = env["VIDEONEST_REGRESSION_DIR"],
          let app = NSApp.delegate as? VideoNestApp else { exit(2) }
    let clips = URL(fileURLWithPath: path, isDirectory: true)
    let session = URL(fileURLWithPath: dir, isDirectory: true)
    guard clips.deletingLastPathComponent().lastPathComponent.hasPrefix("vn-menu."),
          clips.deletingLastPathComponent() == session.deletingLastPathComponent() else { exit(3) }
    host.alphaValue = 0.02
    NSApp.activate()
    host.makeKeyAndOrderFront(nil)
    playback.player.isMuted = true
    DispatchQueue.global().asyncAfter(deadline: .now() + 55) { exit(7) }
    func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
    func check(_ ok: Bool, _ why: String) {
        if !ok { log("FAIL \(why) · \(playback.phase) · key: \(host.isKeyWindow)"); exit(1) }
    }
    func settle(_ ms: Int = 200) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func wait(_ why: String, _ predicate: () -> Bool) async {
        for _ in 0..<250 {
            if predicate() { return }
            await settle(30)
        }
        check(false, why)
    }
    let player = app.playerView
    let footer = app.fullScreenFooter
    func mouse(_ type: NSEvent.EventType, _ at: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: player.convert(at, to: nil), modifierFlags: flags,
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func checkSurface() {
        let p = CGPoint(x: player.bounds.midX, y: player.bounds.midY)
        let event = mouse(.rightMouseDown, p)
        if !app.isVideoMenuEvent(event), let hostView = host.contentView {
            var hit = hostView.hitTest(hostView.superview!.convert(event.locationInWindow, from: nil))
            while let view = hit { log("hit: \(type(of: view))"); hit = view.superview }
        }
        check(app.isVideoMenuEvent(event), "right-click on video")
        check(app.isVideoMenuEvent(mouse(.leftMouseDown, p, .control)), "Control-click")
        check(!app.isVideoMenuEvent(mouse(.leftMouseDown, p)), "ordinary clicks bypass menu")
        check(!app.isVideoMenuEvent(mouse(.rightMouseDown, .init(x: -1, y: p.y))), "window border")
        let frame = footer.transportFrame
        let y = player.isFlipped ? frame.midY : player.bounds.maxY - frame.midY
        check(!frame.isEmpty && !app.isVideoMenuEvent(mouse(.rightMouseDown, .init(x: frame.midX, y: y))), "transport")
    }
    func menu() -> NSMenu {
        guard let menu = app.makeVideoContextMenu() else { check(false, "menu absent"); exit(1) }
        return menu
    }
    func item(_ name: String, in menu: NSMenu) -> NSMenuItem {
        guard let found = menu.items.first(where: { $0.title.hasPrefix(name) }) else {
            check(false, "missing \(name) in \(menu.items.map(\.title))"); exit(1)
        }
        return found
    }
    func run(_ name: String, in menu: NSMenu) {
        let action = item(name, in: menu)
        check(action.isEnabled, "disabled \(name)")
        menu.performActionForItem(at: menu.index(of: action))
    }
    func open(_ name: String) async {
        let names = name == "native.mp4" ? [name, "tracks.mp4"] : [name]
        playback.open(names.map { clips.appendingPathComponent($0) }, expandSingle: false)
        await settle(180)
        if !host.isKeyWindow { NSApp.activate(); host.makeKeyAndOrderFront(nil) }
        await wait("open \(name)") { playback.activeFile?.lastPathComponent == name && playback.hasVideo && host.isKeyWindow }
        footer.show()
        await settle(350)
    }
    if env["VN_OPEN_PANEL"] == "1" {
        func openPanel(_ title: String) {
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let menu = NSApp.mainMenu!.items.compactMap(\.submenu).first { $0.title == "File" }!
                    menu.performActionForItem(at: menu.indexOfItem(withTitle: title))
                }
            }
        }
        let fileMenu = NSApp.mainMenu!.items.compactMap(\.submenu).first { $0.title == "File" }!
        let folderItem = item("Open Folder…", in: fileMenu)
        check(folderItem.keyEquivalent == "o" && folderItem.keyEquivalentModifierMask == [.command, .option],
              "Open Folder shortcut")
        await wait("ready to open") { host.isKeyWindow && NSApp.isActive }
        openPanel("Open Folder…")
        await wait("folder panel") { app.panel != nil && host.attachedSheet != nil }
        guard let picker = app.panel else { exit(4) }
        check(!picker.canChooseFiles && picker.canChooseDirectories && !picker.allowsMultipleSelection, "folder picker")
        check(!app.validateMenuItem(folderItem), "duplicate open panels")
        picker.cancel(nil)
        await wait("dismiss folder panel") { app.panel == nil && host.isKeyWindow }
        openPanel("Open…")
        await wait("media panel") { app.panel != nil && host.attachedSheet != nil }
        guard let mixed = app.panel else { exit(4) }
        check(mixed.canChooseFiles && mixed.canChooseDirectories && mixed.allowsMultipleSelection &&
              mixed.allowedContentTypes.contains(.folder) && mixed.allowedContentTypes.contains(.mpeg4Movie),
              "mixed media picker")
        mixed.cancel(nil)
        await wait("dismiss media panel") { app.panel == nil && host.isKeyWindow }
        check(playback.activeFile == nil, "cancel keeps empty state")
        log("PASS Open Folder shortcut and sheet, mixed picker types, cancel and focus")
    }
    await open("native.mp4")
    checkSurface()
    let center = CGPoint(x: player.bounds.midX, y: player.bounds.midY)
    let side = CGPoint(x: 18, y: center.y)
    check(app.isVideoMenuEvent(mouse(.rightMouseDown, side)), "video edges")
    footer.setPinned(true)
    footer.setBottomBarPinned(true)
    await settle(300)
    check(!app.isVideoMenuEvent(mouse(.rightMouseDown, side)), "sidebar")
    check(!app.isVideoMenuEvent(mouse(.rightMouseDown, .init(x: center.x, y: player.isFlipped ? player.bounds.maxY - 5 : 5))), "footer")
    footer.setPinned(false)
    footer.resetSidebar()
    footer.setBottomBarPinned(false)
    await settle()
    log("PASS right-click, Control-click and edge exclusions")
    if playback.isPaused { playback.togglePlaying(); await settle() }
    let probe = MenuProbe()
    NotificationCenter.default.addObserver(probe, selector: #selector(MenuProbe.began(_:)),
                                           name: NSMenu.didBeginTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(probe, selector: #selector(MenuProbe.finished(_:)),
                                           name: NSMenu.didEndTrackingNotification, object: nil)
    NSApp.postEvent(mouse(.rightMouseUp, center), atStart: true)
    NSApp.postEvent(mouse(.rightMouseDown, center), atStart: true)
    await wait("secondary-click popup") { probe.count == 1 && probe.ended == 1 }
    await settle(400)
    log("PASS secondary click")
    check(app.isVideoMenuEvent(mouse(.leftMouseDown, center, .control)), "Control-click after dismissal")
    NSApp.postEvent(mouse(.leftMouseUp, center, .control), atStart: true)
    NSApp.postEvent(mouse(.leftMouseDown, center, .control), atStart: true)
    await wait("Control-click popup") { probe.count == 2 && probe.ended == 2 }
    await settle()
    NotificationCenter.default.removeObserver(probe)
    log("PASS native popup tracking, dismissal and focus")
    let ordinary = menu()
    for title in ["Pause", "Skip Back", "Skip Forward", "Playback Speed", "Audio", "Subtitles", "Video", "Frame", "Quick Review",
                  "Start Review", "Find Duplicates", "Show in Finder", "Show File Information", "Copy File Name",
                  "Copy File Path", "Rename", "Move to Folder", "Video Health Check", "Archive Video", "Move to Trash"] {
        _ = item(title, in: ordinary)
    }
    check(!playback.isPaused, "opening a menu paused playback")
    run("Pause", in: ordinary)
    await wait("pause") { playback.isPaused }
    _ = item("Play", in: menu())
    _ = item("Next Frame", in: menu())
    run("Rotate Clockwise", in: item("Video", in: menu()).submenu!)
    await settle()
    check(!player.pictureOrientation.isIdentity, "rotation")
    log("PASS native controls, file actions, subtitles, pause and rotation")
    run("Rename", in: menu())
    await wait("rename sheet") { host.attachedSheet != nil }
    check(!app.isVideoMenuEvent(mouse(.rightMouseDown, center)), "modal click")
    host.endSheet(host.attachedSheet!, returnCode: .alertSecondButtonReturn)
    await wait("rename cancelled") { host.attachedSheet == nil && host.isKeyWindow }
    check(playback.activeFile?.lastPathComponent == "native.mp4", "cancel changed file")
    log("PASS rename dialog, modal exclusion, cancellation and focus")
    if env["VN_MENU_FULLSCREEN"] == "1" {
        run("Enter Full Screen", in: menu())
        await wait("enter full screen") { footer.isFullScreen && host.isKeyWindow }
        footer.show()
        await settle(400)
        checkSurface()
        let p = CGPoint(x: player.bounds.midX, y: player.bounds.midY)
        NotificationCenter.default.addObserver(probe, selector: #selector(MenuProbe.began(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(probe, selector: #selector(MenuProbe.finished(_:)),
                                               name: NSMenu.didEndTrackingNotification, object: nil)
        NSApp.postEvent(mouse(.rightMouseUp, p), atStart: true)
        NSApp.postEvent(mouse(.rightMouseDown, p), atStart: true)
        await wait("full screen popup") { probe.count == 3 && probe.ended == 3 }
        NotificationCenter.default.removeObserver(probe)
        run("Exit Full Screen", in: menu())
        await wait("exit full screen") { !footer.isFullScreen && host.isKeyWindow }
        check(playback.isPaused, "popup resumed playback")
        log("PASS full screen entry, popup, dismissal, exit and focus")
    }
    let stale = menu()
    await open("tracks.mp4")
    run("Rotate Clockwise", in: item("Video", in: stale).submenu!)
    await settle()
    check(player.pictureOrientation.isIdentity, "stale command crossed file boundary")
    check(item("Audio", in: menu()).submenu!.items.count >= 3, "audio options")
    log("PASS stale menu rejected and multiple audio tracks")
    playback.startReview()
    await wait("review") { playback.reviewing && playback.hasVideo && !playback.preparingReviews }
    let review = menu()
    for name in ["Keep", "Review Again", "Remove Later", "Skip"] { _ = item(name, in: review) }
    playback.endReview()
    await settle()
    playback.duplicates.returning = true
    _ = item("Back to Duplicates", in: menu())
    playback.duplicates.returning = false
    playback.showsDuplicates = true
    check(!app.isVideoMenuEvent(mouse(.rightMouseDown, center)), "duplicate surface")
    playback.showsDuplicates = false
    await settle()
    log("PASS Review and Duplicate Review boundary")
    await open("direct.mkv")
    checkSurface()
    check(playback.engine.hevc != nil && menu().item(withTitle: "Playback Speed") == nil, "HEVC-specific menu")
    _ = item("Video", in: menu())
    log("PASS direct HEVC menu")
    await open("silent.mkv")
    check(menu().item(withTitle: "Audio") == nil, "audio controls for a silent clip")
    log("PASS silent MKV hides unavailable audio commands")
    if let lens = try? FileManager.default.contentsOfDirectory(at: clips.appendingPathComponent("camera"),
                        includingPropertiesForKeys: nil).first(where: { $0.lastPathComponent.contains("_00_") }) {
        host.makeKeyAndOrderFront(nil)
        playback.open([lens])
        await wait("360 playback") { playback.hasVideo && playback.cameraActive && playback.camera?.image != nil }
        footer.show()
        await wait("360 presentation ready") { playback.camera?.canBookmark == true }
        await settle(450)
        checkSurface()
        let camera = menu()
        for name in ["Reset View", "Add 360° Bookmark", "360° View"] { _ = item(name, in: camera) }
        check(camera.item(withTitle: "Rename…") == nil && camera.item(withTitle: "Playback Speed") == nil, "camera file boundaries")
        log("PASS 360° menu and gesture routing")
    }
    await playback.shutdown()
    try! Data("OK".utf8).write(to: session.appendingPathComponent("complete"), options: .withoutOverwriting)
    exit(0)
}
