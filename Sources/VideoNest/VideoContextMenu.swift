// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
#if SWIFT_PACKAGE
import Nest360
#endif

/// The menu tracks independently of the movie. A completion, file watcher or
/// automatic review advance must never retarget an action to the next file.
@MainActor
private struct VideoMenuTarget {
    weak var window: NSWindow?
    let url: URL
    let files: [URL: MediaSelection]
    let transport: PlayerTransport
    let reviewing: Bool
    let returning: Bool
    let session: UUID
    let recording: String?

    init?(_ app: VideoNestApp) {
        let playback = app.playback
        guard let url = playback.activeFile, playback.hasVideo else { return nil }
        window = app.window
        self.url = url
        var identities = [URL: MediaSelection]()
        let take = playback.queue?.currentTake
        for file in take?.members ?? [url] {
            guard let identity = try? MediaSelection(file) else { return nil }
            identities[file] = identity
        }
        files = identities
        transport = PlayerTransport(playback: playback)
        reviewing = playback.reviewing
        returning = playback.duplicates.returning
        session = playback.queueID
        recording = take?.version
        guard valid(app) else { return nil }
    }

    func valid(_ app: VideoNestApp) -> Bool {
        let playback = app.playback
        guard let window, app.window === window, window.isKeyWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil,
              playback.workspace == .player, !playback.showsDuplicates, !playback.fileOperation, playback.openError == nil,
              playback.reviewing == reviewing, playback.duplicates.returning == returning,
              playback.queueID == session, playback.activeFile == url, transport.isReady,
              playback.queue?.currentTake?.version == recording else { return false }
        if let selected = playback.selectedIdentity, selected != files[url] { return false }
        return files.allSatisfy { (try? MediaSelection($0.key)) == $0.value }
    }
}

@MainActor
private final class VideoMenuCommand: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func invoke(_ sender: NSMenuItem) { run() }
}

/// Only the popup displays these shortcuts. Keyboard handling stays in the
/// player and main menu (including custom Review and Archive bindings).
@MainActor
private final class VideoPopup: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}

@MainActor
private struct VideoMenu {
    let owner: VideoNestApp
    let target: VideoMenuTarget
    let menu: NSMenu

    init(_ owner: VideoNestApp, _ target: VideoMenuTarget, title: String = "Video") {
        self.owner = owner
        self.target = target
        menu = VideoPopup(title: title)
        menu.autoenablesItems = false
    }

    func divider() {
        if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
    }

    func action(_ title: String, _ icon: String? = nil, key: String = "", flags: NSEvent.ModifierFlags = [],
                checked: Bool = false, perform: @escaping (VideoNestApp) -> Void) {
        let guarded = VideoMenuCommand { [weak owner, target] in
            guard let owner, target.valid(owner) else { return }
            perform(owner)
        }
        let item = menu.addItem(withTitle: title, action: #selector(VideoMenuCommand.invoke(_:)), keyEquivalent: key)
        item.target = guarded
        item.representedObject = guarded // NSMenuItem.target is weak.
        item.keyEquivalentModifierMask = flags
        item.state = checked ? .on : .off
        if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
    }

    /// Use the same validation, command payload and dispatch as the menu bar.
    /// Keep a detached proxy so validation can update its title and state.
    func command(_ title: String, _ selector: Selector, _ icon: String? = nil,
                 key: String = "", flags: NSEvent.ModifierFlags = .command,
                 tag: Int = 0, payload: Any? = nil, checked: Bool = false) {
        let proxy = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        proxy.tag = tag
        proxy.representedObject = payload
        proxy.state = checked ? .on : .off
        guard owner.validateMenuItem(proxy) else { return }
        action(title, icon, key: key, flags: flags, checked: proxy.state == .on) { app in
            guard app.validateMenuItem(proxy) else { return }
            NSApp.sendAction(selector, to: app, from: proxy)
        }
    }

    func submenu(_ title: String, _ symbol: String, build: (VideoMenu) -> Void) {
        let child = VideoMenu(owner, target, title: title)
        build(child)
        guard child.menu.numberOfItems > 0 else { return }
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.submenu = child.menu
    }

    func appendTracksOrBookmarks(from source: NSMenu) {
        owner.menuNeedsUpdate(source)
        for option in source.items {
            if option.isSeparatorItem { divider(); continue }
            guard let selector = option.action else { continue }
            command(option.title, selector, tag: option.tag, payload: option.representedObject, checked: option.state == .on)
        }
    }
}

extension VideoNestApp {
    func makeVideoContextMenu() -> NSMenu? {
        guard let target = VideoMenuTarget(self) else { return nil }
        let root = VideoMenu(self, target)
        if target.returning {
            root.action("Back to Duplicates", "chevron.backward") { $0.findDuplicates() }
            root.divider()
        } else if target.reviewing {
            addReviewCommands(root)
            root.divider()
        }
        addTransportCommands(root)
        root.divider()
        addViewCommands(root)
        if !target.returning, playback.browser.preview == nil {
            root.divider()
            if !target.reviewing {
                root.command(playback.quickReview.menuTitle, #selector(quickReview), "play.rectangle.on.rectangle")
                root.command("Start Review", #selector(toggleReview), "checklist")
            }
            root.command("Find Duplicates…", #selector(findDuplicates), "square.on.square")
        }
        root.divider()
        addFileCommands(root)
        if root.menu.items.last?.isSeparatorItem == true { root.menu.removeItem(at: root.menu.numberOfItems - 1) }
        return root.menu
    }

    private func addReviewCommands(_ root: VideoMenu) {
        for (review, icon) in [(ReviewKey.keep, "checkmark"), (.again, "arrow.clockwise"),
                               (.remove, "clock"), (.skip, "forward.end"), (.reset, "xmark.circle")] {
            guard let tag = ReviewKey.allCases.firstIndex(of: review) else { continue }
            root.command(review.title, #selector(reviewAction(_:)), icon, key: review.key, flags: [], tag: tag)
        }
        root.command("Previous Rated Video", #selector(previousRated), "backward.end")
        root.command(playback.undoTitle, #selector(undoTrash), "arrow.uturn.backward", key: "z")
        root.command("End Review", #selector(toggleReview), "stop.circle")
    }

    private func addTransportCommands(_ root: VideoMenu) {
        let player = root.target.transport
        let playing = player.isPlaying
        let atEnd = playback.camera.map { $0.position >= $0.total - 1 }
            ?? (player.duration > 0 && player.currentTime >= player.duration)
        root.action(playing ? "Pause" : atEnd ? "Replay" : "Play",
                    playing ? "pause.fill" : atEnd ? "arrow.counterclockwise" : "play.fill", key: " ") { _ in
            if playing == player.isPlaying { player.togglePlaying() }
        }
        if player.canSkip {
            let seconds = PlayerPreferences.skipSeconds
            let interval = "\(seconds) \(seconds == 1 ? "Second" : "Seconds")"
            root.action("Skip Back \(interval)", "gobackward", key: "\u{F702}") { _ in
                player.skip(-Double(seconds))
            }
            root.action("Skip Forward \(interval)", "goforward", key: "\u{F703}") { _ in
                player.skip(Double(seconds))
            }
        } else if !playing, player.canStep(-1) || player.canStep(1) {
            for step in [-1, 1] where player.canStep(step) {
                root.action(step < 0 ? "Previous Frame" : "Next Frame", step < 0 ? "backward.end" : "forward.end",
                            key: step < 0 ? "\u{F702}" : "\u{F703}") { _ in player.step(step) }
            }
        }
        if player.supportsRate {
            root.submenu("Playback Speed", "speedometer") { speed in
                for rate in [Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2] {
                    speed.action(rate.formatted() + "×", checked: player.rate == rate) { _ in player.setRate(rate) }
                }
            }
        }
        if player.hasAudio || !playback.audioTracks.options.isEmpty {
            root.submenu("Audio", "speaker.wave.2") { audio in
                if player.hasAudio {
                    let muted = player.muted
                    audio.action(muted ? "Unmute" : "Mute", muted ? "speaker.wave.2" : "speaker.slash") { _ in
                        if player.muted == muted { player.toggleMute() }
                    }
                }
                if !playback.audioTracks.options.isEmpty {
                    audio.divider()
                    audio.appendTracksOrBookmarks(from: audioMenu)
                }
            }
        }
        if !playback.subtitles.options.isEmpty {
            root.submenu("Subtitles", "captions.bubble") { $0.appendTracksOrBookmarks(from: subtitleMenu) }
        }
    }

    private func addViewCommands(_ root: VideoMenu) {
        let full = window.styleMask.contains(.fullScreen)
        root.action(full ? "Exit Full Screen" : "Enter Full Screen",
                    full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    key: "f", flags: [.control, .command]) { app in
            if app.window.styleMask.contains(.fullScreen) == full { app.window.toggleFullScreen(nil) }
        }
        if let camera = playback.camera {
            root.command("Reset View", #selector(resetZoom), "location.north.circle", key: "0")
            root.command("Add 360° Bookmark", #selector(bookmark), "bookmark", key: "d")
            root.submenu("360° View", "globe") { view in
                for (i, mode) in ViewMode.allCases.enumerated() {
                    view.command(mode.title, #selector(cameraMode(_:)), mode.symbol, key: String(i + 1), tag: i)
                }
                view.divider()
                view.command("Lock Direction", #selector(toggleLockDirection), "lock")
                view.command("Remember View", #selector(toggleRememberView), "eye")
                if !camera.bookmarks.isEmpty {
                    view.submenu("360° Bookmarks", "bookmark") { $0.appendTracksOrBookmarks(from: cameraMarks) }
                }
            }
        } else {
            root.command("Reset Zoom", #selector(resetZoom), "arrow.counterclockwise", key: "0")
            root.submenu("Video", "rectangle.on.rectangle") { video in
                video.command("Zoom In", #selector(zoomIn), "plus.magnifyingglass", key: "+")
                video.command("Zoom Out", #selector(zoomOut), "minus.magnifyingglass", key: "-")
                video.divider()
                video.command("Rotate Clockwise 90°", #selector(rotateClockwise), "rotate.right", key: "r")
                video.command("Rotate Counterclockwise 90°", #selector(rotateCounterclockwise), "rotate.left",
                              key: "r", flags: [.shift, .command])
                video.command("Flip Horizontally", #selector(mirrorVideo), "arrow.left.and.right",
                              key: "m", flags: [.shift, .command])
            }
        }
        root.submenu("Frame", "photo") { frame in
            frame.command("Copy Frame", #selector(copyPicture), "doc.on.doc", key: "c", flags: [.command, .shift])
            frame.command("Save Frame as PNG…", #selector(savePicture), "square.and.arrow.down", key: "s", flags: [.command, .shift])
        }
    }

    private func addFileCommands(_ root: VideoMenu) {
        let target = root.target
        let url = target.url
        root.command(playback.cameraActive ? "360 Studio…" : "Edit Video…", #selector(editVideo), "scissors")
        if !playback.cameraActive {
            root.command("Add to Edit…", #selector(addSceneToEdit), "plus.rectangle.on.rectangle")
            root.command("Scene Collection…", #selector(openSceneCollection), "film.stack")
        }
        root.command("Visual Review…", #selector(visualReview), "square.grid.2x2", key: "g", flags: [.command, .shift])
        root.command("Show File Information…", #selector(showFileInspector), "info.circle", key: "i")
        root.action("Show in Finder", "folder") { _ in
            NSWorkspace.shared.activateFileViewerSelecting(Array(target.files.keys))
        }
        root.action("Copy File Path", "doc.on.clipboard") { _ in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
        }
        root.action("Copy File Name", "textformat") { _ in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.lastPathComponent, forType: .string)
        }
        if !playback.cameraActive {
            root.command("Video Health Check…", #selector(checkVideoHealth), "waveform.path.ecg")
            root.command("Save Repaired Copy…", #selector(saveRepairedCopy), "bandage")
        }
        guard !target.returning else { return }
        if !target.reviewing {
            root.command(playback.undoTitle, #selector(undoTrash), "arrow.uturn.backward", key: "z")
        }
        root.divider()
        if let file = playback.fileActionTarget {
            root.action("Rename…", "pencil") { $0.playback.presentRename(file, in: $0.window) }
            root.action("Move to Folder…", "folder.badge.plus") { $0.playback.presentMove(file, in: $0.window) }
        }
        root.command(playback.cameraActive ? "Archive Recording…" : "Archive Video",
                     #selector(archive), "archivebox", key: ArchiveShortcut.current, flags: [])
        root.divider()
        root.command(playback.cameraActive ? "Move Recording to Trash…" : "Move to Trash",
                     #selector(trash), "trash", key: "\u{8}")
    }
}
