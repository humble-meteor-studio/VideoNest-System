// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import UniformTypeIdentifiers

@MainActor private final class MenuProbe: NSObject {
    var count = 0
    var sawProjectSave = false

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
    func sendKey(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            NSApp.sendEvent(event)
        }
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
        let projectItem = item("Open Edit Project…", in: fileMenu)
        check(projectItem.keyEquivalent == "o" && projectItem.keyEquivalentModifierMask == [.command, .shift],
              "project shortcut")
        let bindings = fileMenu.items.filter {
            $0.keyEquivalent.lowercased() == "o" && $0.keyEquivalentModifierMask == [.command, .shift]
        }
        check(bindings.count == 1 && bindings.first === projectItem, "ambiguous project shortcut")
        await settle(300)
        check(host.isKeyWindow && NSApp.isActive, "before project shortcut")
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.command, .shift],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
                characters: "O", charactersIgnoringModifiers: "O", isARepeat: false, keyCode: 31)!
            NSApp.postEvent(event, atStart: false)
        }
        await wait("project panel") { app.panel != nil && host.attachedSheet != nil }
        guard let project = app.panel else { exit(4) }
        check(project.canChooseFiles && !project.canChooseDirectories && !project.allowsMultipleSelection &&
              project.allowedContentTypes.first?.preferredFilenameExtension == EditProject.ext, "project picker")
        project.cancel(nil)
        await wait("dismiss project panel") { app.panel == nil && host.isKeyWindow }
        log("PASS Open Edit Project shortcut, picker and focus")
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
        app.application(NSApp, open: [clips.appendingPathComponent("tracks.mp4")])
        await wait("Finder open with neighbours") {
            playback.activeFile?.lastPathComponent == "tracks.mp4" && playback.hasVideo &&
            playback.visibleFiles.contains { $0.lastPathComponent == "native.mp4" }
        }
        log("PASS application open selects the requested file with neighbours")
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
    let source = playback.activeFile
    run("Edit Video", in: menu())
    await wait("edit via contextual menu") { playback.clipEditor?.timeline != nil }
    guard let editor = playback.clipEditor else { exit(4) }
    await wait("Edit Video workspace mounted") { editor.shortcut != nil }
    editor.player.isMuted = true
    editor.expanded = true
    await settle(400)
    check(app.makeVideoContextMenu() == nil, "player menu during editing")
    let field = NSTextField(string: "")
    field.frame = NSRect(x: 24, y: 24, width: 220, height: 24)
    host.contentView!.addSubview(field)
    check(host.makeFirstResponder(field), "text field focus")
    for (code, text): (UInt16, String) in [(40, "k"), (1, "s"), (7, "x"), (0, "a")] {
        sendKey(code, text)
    }
    await settle()
    check(field.currentEditor()?.string == "ksxa" && !editor.dirty, "text entered as command")
    sendKey(51, "\u{7f}")
    check(field.currentEditor()?.string == "ksx", "Delete must edit text")
    host.makeFirstResponder(nil)
    field.removeFromSuperview()
    sendKey(51, "\u{8}", .command)
    await settle()
    check(playback.activeFile == source && FileManager.default.fileExists(atPath: source!.path)
          && !editor.dirty, "Command-Delete crossed Edit boundary")
    log("PASS Edit text field isolates K/S/X/A/Delete and Edit rejects Command-Delete")
    if env["VN_OPEN_PANEL"] == "1" {
        let probe = MenuProbe()
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard let panel = NSApp.modalWindow as? NSSavePanel else { return }
                probe.sawProjectSave = panel.allowedContentTypes.first?.preferredFilenameExtension == EditProject.ext
                panel.cancel(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        sendKey(1, "S", [.command, .shift])
        await wait("save project, cancel and regain focus") {
            probe.sawProjectSave && host.isKeyWindow && editor.busy == nil
        }
        timer.invalidate()
        check(!editor.dirty && editor.projectURL == nil, "cancelled save changed project")
        log("PASS Shift-Command-S opens only Save Project, cancel and focus")
    }
    editor.select(start: 1.25, end: 2.75)
    sendKey(46, "m")
    await wait("M stores the selection") { editor.timeline?.ranges.count == 1 }
    let projectFile = clips.appendingPathComponent("Test.vnedit")
    editor.saveProject(to: projectFile)
    await wait("project saved") { editor.projectURL == projectFile && !editor.dirty }
    for _ in 0..<2 {
        sendKey(6, "z", .command)
        await settle(180)
        await wait("undo project changes") { editor.busy == nil }
    }
    editor.saveProject(to: clips.appendingPathComponent("Clean.vnedit"))
    await wait("new project baseline") { editor.busy == nil && !editor.dirty }
    editor.seek(3)
    sendKey(1, "s")
    await settle(350)
    if editor.timeline?.clips.count != 2 {
        log("Split state: handler \(editor.shortcut != nil), workspace \(playback.workspace), clips \(editor.timeline?.clips.count ?? -1), error \(editor.error ?? "-"), busy \(editor.busy ?? "-"), sheet \(host.attachedSheet != nil)")
    }
    await wait("S splits and never skips") { editor.timeline?.clips.count == 2 }
    editor.focus = true
    await settle()
    sendKey(124, "\u{f703}")
    await wait("Focus Trim moves In") { editor.timeline?.start == 0.04 }
    sendKey(48, "\t")
    await settle()
    sendKey(123, "\u{f702}")
    await wait("Focus Trim moves Out") { editor.timeline?.end == 9.96 && editor.timeline?.start == 0.04 }
    sendKey(6, "z", .command)
    await wait("undo Out only") { editor.timeline?.end == 10 && editor.busy == nil }
    log("PASS Focus Trim keyboard In, Tab, Out and Undo")
    await settle()
    sendKey(53, "\u{1b}")
    await settle()
    check(!editor.focus && editor.expanded && editor.dirty, "Focus Trim return")
    sendKey(6, "z", .command)
    await wait("undo boundary") { editor.timeline?.start == 0 && editor.busy == nil }
    sendKey(6, "z", .command)
    await wait("undo split") { editor.timeline?.clips.count == 1 && editor.busy == nil }
    editor.seek(2)
    sendKey(34, "i")
    editor.seek(6)
    sendKey(31, "o")
    sendKey(51, "\u{7f}")
    await wait("Delete cuts the timeline") { editor.timeline?.duration == 6 && editor.busy == nil }
    check(playback.activeFile == source && FileManager.default.fileExists(atPath: source!.path), "Delete touched media")
    for _ in 0..<3 {
        sendKey(6, "z", .command)
        await settle(100)
        await wait("undo in Edit") { editor.busy == nil }
    }
    check(!editor.dirty, "undo edit did not return to original")
    sendKey(53, "\u{1b}")
    await wait("escape editor") { playback.workspace == .player && playback.isPaused }
    await settle()
    sendKey(14, "e")
    await wait("E reopens editor") { playback.clipEditor?.timeline != nil && playback.clipEditor?.shortcut != nil }
    guard let reopened = playback.clipEditor else { exit(4) }
    reopened.player.isMuted = true
    for start in [1.0, 4.0] {
        reopened.seek(start)
        sendKey(34, "i")
        reopened.seek(start + 1)
        sendKey(31, "o")
        sendKey(46, "m")
    }
    await wait("keyboard range sequence") { reopened.timeline?.ranges.map(\.start) == [1, 4] &&
        reopened.timeline?.ranges.map(\.end) == [2, 5] }
    reopened.previewOutput(.joined)
    await wait("joined preview") { reopened.outputPreview != nil && host.attachedSheet != nil }
    reopened.endOutputPreview()
    await wait("dismiss preview") { host.attachedSheet == nil && host.isKeyWindow }
    reopened.saveProject(to: clips.appendingPathComponent("Ranges.vnedit"))
    await wait("save marked ranges") { reopened.busy == nil && !reopened.dirty }
    log("PASS repeated I/O/M and joined export preview")
    await settle()
    sendKey(53, "\u{1b}")
    await wait("return after E") { playback.workspace == .player }
    await settle()
    playback.beginProject(projectFile)
    await wait("restore project in editor") {
        playback.clipEditor?.timeline?.ranges.count == 1 && playback.clipEditor?.shortcut != nil
    }
    check(playback.clipEditor?.timeline?.start == 1.25 && playback.clipEditor?.dirty == false, "clean restored project")
    await settle()
    sendKey(53, "\u{1b}")
    await wait("close restored project") { playback.workspace == .player && playback.activeFile == source }
    await settle()
    log("PASS M, project save and reopen with exact selection and original player queue")
    log("PASS Edit Video via context and E, focus return, I/O, split, Delete, undo and Escape")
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
    await wait("review target") { playback.canRate && playback.displayReady && host.isKeyWindow }
    let current = playback.activeFile!
    sendKey(40, "k")
    await wait("K is Keep") { playback.reviews.status(for: current) == .keep }
    check(FileManager.default.fileExists(atPath: current.path), "K moved file")
    playback.endReview()
    await settle()
    await open("native.mp4")
    playback.startReview()
    await wait("review again") { playback.reviewing && !playback.preparingReviews &&
        playback.canSkipReview && playback.displayReady && host.isKeyWindow }
    sendKey(1, "s")
    await wait("S is Skip") { playback.skippedCount == 1 }
    check(playback.clipEditor == nil, "S crossed into Edit")
    playback.endReview()
    await settle()
    log("PASS Review K and S isolated from Edit")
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
    await open("native.mp4")
    let defaults = UserDefaults.standard
    let settings = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    var custom = settings
    custom[PlayerPreferences.archiveShortcut] = "j"
    defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(custom, forName: UserDefaults.argumentDomain)
    await wait("armed archive") { playback.canArchive && playback.displayReady }
    let movie = playback.activeFile!
    let neighbour = clips.appendingPathComponent("tracks.mp4")
    sendKey(38, "j")
    sendKey(38, "j")
    await wait("archive once") { playback.canUndoTrash && playback.activeFile?.lastPathComponent == "tracks.mp4" }
    check(!FileManager.default.fileExists(atPath: movie.path) && FileManager.default.fileExists(atPath: neighbour.path),
          "rapid shortcut moved an unseen file")
    sendKey(6, "z", .command)
    await wait("undo archive") { host.isKeyWindow && FileManager.default.fileExists(atPath: movie.path) }
    defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
    defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
    log("PASS custom archive key rejects rapid repeat, Undo without refocus")
    await open("native.mp4")
    playback.beginEditing()
    await wait("edit for close") { playback.clipEditor?.timeline != nil && playback.clipEditor?.busy == nil }
    guard let closing = playback.clipEditor else { exit(4) }
    closing.select(start: 1, end: 3)
    await closing.draft.flush()
    check(closing.dirty && closing.draft.current != nil, "missing local checkpoint")
    func answerClose(_ response: NSApplication.ModalResponse) -> Bool {
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow != nil { NSApp.stopModal(withCode: response) }
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        return app.windowShouldClose(host)
    }
    check(!answerClose(.alertFirstButtonReturn) && playback.clipEditor === closing && closing.dirty,
          "Keep Editing lost the current edit")
    await settle()
    check(answerClose(.alertSecondButtonReturn) && playback.clipEditor == nil,
          "Discard must complete the original close request")
    await closing.draft.flush()
    check(closing.draft.current == nil, "discard left an active recovery draft")
    log("PASS cancelled close preserves edits, confirmed close retires draft and allows closing")
    await playback.shutdown()
    try! Data("OK".utf8).write(to: session.appendingPathComponent("complete"), options: .withoutOverwriting)
    exit(0)
}
