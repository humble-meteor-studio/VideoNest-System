// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AppKit
import AVKit
import Combine
import SwiftUI

@main
@MainActor
final class VideoNestApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    let playback = Playback()
    let home = GraphiteModel()
    private var homeObservation: AnyCancellable?
    let playerView = ZoomablePlayerView()
    private(set) var window: NSWindow!
    private var inputMonitor: Any?
    private var reviewPresentation: AnyCancellable?
    private var originalReviewFrame: NSRect?
    let fullScreenFooter = FullScreenFooter()
    private lazy var trackpad = TrackpadScrubber(footer: fullScreenFooter)
    private var cursorObservation: AnyCancellable?
    private var lastPointerLocation: NSPoint?
    private(set) var cursorHidden = false
    private var heldArrow: (key: UInt16, id: UUID)?
    private var frameRepeat: Task<Void, Never>?
    private(set) var panel: NSOpenPanel?
    private var frameExportTask: Task<Void, Never>?
    private let repairUI = RepairUI()
    private lazy var aboutWindow = VideoNestAboutWindow()
    private lazy var settingsWindow = makeSettingsWindow()
    private weak var cameraMenuItem: NSMenuItem?
    let cameraMarks = NSMenu(title: "360° Bookmarks")
    let audioMenu = NSMenu(title: "Audio Track")
    let subtitleMenu = NSMenu(title: "Subtitles")
    private var selectionObservation: AnyCancellable?
    private var displayObservation: AnyCancellable?
    private let localReceipt = DisplayReceipt()
    private var pendingFiles: [URL] = []


    static func main() {
        let application = NSApplication.shared
        let delegate = VideoNestApp()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        PlayerPreferences.registerDefaults()
        playback.willRemoveCurrentItem = { [weak self] in
            // A focused transport button can disappear with its item. Give the
            // window focus before AppKit picks the next field in the key loop.
            guard let self, self.window.isKeyWindow, self.window.attachedSheet == nil,
                  NSApp.modalWindow == nil, !self.editingText else { return }
            self.window.makeFirstResponder(nil)
        }
        playerView.player = playback.player
        playback.displayReady = playerView.isReadyForDisplay
        displayObservation = playerView.publisher(for: \.isReadyForDisplay, options: [.new])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // Read the current value in case the item changed again before delivery.
                let ready = self.playerView.isReadyForDisplay
                if self.playback.displayReady != ready { self.playback.displayReady = ready }
            }
        playerView.controlsStyle = .none
        playerView.allowsVideoFrameAnalysis = false
        playerView.addGestureRecognizer(NSMagnificationGestureRecognizer(target: self, action: #selector(pinch(_:))))

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "VideoNest"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = .fullScreenPrimary
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        cursorObservation = fullScreenFooter.$isVisible.removeDuplicates().sink { [weak self] visible in
            if !visible { self?.hideCursorIfAppropriate() }
        }
        let activityEvents: NSEvent.EventTypeMask = [
            .keyDown, .keyUp, .flagsChanged, .scrollWheel, .mouseMoved, .mouseEntered, .mouseExited,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseUp, .rightMouseUp, .otherMouseUp,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .magnify
        ]
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: activityEvents) { [weak self] event in
            guard let self else { return event }
            if self.playback.workspace != .player {
                if (event.window === self.window || VideoDisplays.shared.ownsPanel(event.window)),
                   event.window?.isKeyWindow == true, !(event.window?.firstResponder is NSTextView),
                   event.window?.attachedSheet == nil, self.window.attachedSheet == nil,
                   event.type == .keyDown, NSApp.modalWindow == nil, !self.editingText {
                    if self.playback.clipEditor?.shortcut?(event) == true { return nil }
                    if event.keyCode == 53, let cancel = self.playback.studioPlayer?.cancelStudio {
                        if !event.isARepeat { cancel() }
                        return nil
                    }
                }
                return event
            }
            if event.window === self.window, self.playback.showsDuplicates {
                if event.type == .keyDown, self.window.attachedSheet == nil, NSApp.modalWindow == nil,
                   !self.editingText, self.playback.duplicates.shortcut?(event) == true { return nil }
                return event
            }
            if self.playback.isHome {
                if event.window === self.window, event.type == .keyDown, self.handleHomeKey(event) { return nil }
                return event
            }
            if self.isVideoMenuEvent(event) {
                self.trackpad.finish()
                self.stopFrameRepeat()
                self.restoreCursor()
                if let menu = self.makeVideoContextMenu(), let host = self.window.contentView {
                    self.fullScreenFooter.setInteraction(.contextMenu, active: true)
                    defer { self.fullScreenFooter.setInteraction(.contextMenu, active: false) }
                    NSMenu.popUpContextMenu(menu, with: event, for: host)
                }
                // A Control-click must never fall through to a 360° inspection
                // click or to the double-click full-screen handler.
                return nil
            }
            if event.window === self.window {
                switch event.type {
                case .mouseMoved, .mouseEntered, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                    self.updateOverlayPointer(event)
                case .mouseExited:
                    let point = self.playerView.convert(self.window.mouseLocationOutsideOfEventStream, from: nil)
                    if self.distanceFromBottom(point) == nil {
                        self.fullScreenFooter.pointerLeftWindow()
                    }
                default: break
                }
                self.notePlayerActivity(event)
                if event.type == .keyDown || event.type == .leftMouseDown || event.type == .magnify ||
                    self.window.attachedSheet != nil || self.playback.fileOperation || self.playback.openError != nil {
                    self.trackpad.finish()
                }
            }
            if event.type == .keyUp, event.keyCode == self.heldArrow?.key {
                self.stopFrameRepeat()
                return nil
            }
            guard event.window === self.window, self.window.attachedSheet == nil, !self.playback.fileOperation, NSApp.modalWindow == nil,
                  self.playback.openError == nil else { return event }
            switch event.type {
            case .leftMouseDown:
                guard !self.playback.cameraActive, event.clickCount == 2, self.playback.hasVideo,
                      !self.isFooterClick(event),
                      !self.isSidebarEvent(event),
                      self.playerView.isVideoClick(at: event.locationInWindow) else { return event }
                self.window.toggleFullScreen(nil)
                return nil
            case .scrollWheel:
                let point = self.playerView.convert(event.locationInWindow, from: nil)
                let bounds = self.playerView.bounds
                let overPanel = self.isTransportPoint(point)
                let canScrub = NSEvent.pressedMouseButtons == 0 &&
                    event.modifierFlags.intersection([.control, .command]).isEmpty &&
                    bounds.contains(point) && !self.isSidebarEvent(event) &&
                    (overPanel || (!self.isFooterClick(event) && !self.playback.cameraActive && self.magnification <= 1))
                if self.trackpad.scroll(event, playback: self.playback, allowed: canScrub) { return nil }
                guard !self.isFooterClick(event) else { return event }
                if let direct = self.playback.engine.hevc, direct.zoom > 1, event.hasPreciseScrollingDeltas,
                   !self.isSidebarEvent(event) {
                    direct.pan.x += event.scrollingDeltaX
                    direct.pan.y -= event.scrollingDeltaY
                    return nil
                }
                return !self.playback.cameraActive && self.playback.hasVideo && !self.isSidebarEvent(event) && self.playerView.pan(with: event) ? nil : event
            case .keyDown:
                if self.editingText { return event }
                return self.handleKey(event) ? nil : event
            default:
                return event
            }
        }
        PlayerView(playback: playback, playerView: playerView, fullScreenFooter: fullScreenFooter,
                   chooseFiles: { [weak self] in self?.chooseFiles() },
                   chooseFolder: { [weak self] in self?.chooseFolder() },
                   rotateVideo: { [weak self] in self?.rotateVideo(by: $0) },
                   saveRepairedCopy: { [weak self] in self?.saveRepairedCopy() },
                   home: home, homeAction: { [weak self] in self?.performHome($0) })
            .install(in: window)
        window.center()
        playback.requiresDisplayReceipt = true
        VideoDisplays.shared.attach(window, to: playback)
        reviewPresentation = playback.$showsDuplicates.combineLatest(playback.$workspace)
            .map { $0 || $1 != .player }.removeDuplicates()
            // @Published emits before the new value is stored. A synchronous
            // window resize can lay out the previous workspace during that send.
            .receive(on: RunLoop.main).sink { [weak self] visible in
            self?.setDuplicateLayout(visible)
        }
        installMenu()
        homeObservation = playback.$homePresented.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main).sink { [weak self] presented in
                guard let self, self.playback.homePresented == presented else { return }
                self.trackpad.finish()
                if presented && !self.playback.isPaused { self.playback.togglePlaying() }
                self.stopFrameRepeat()
                self.restoreCursor()
                self.window.title = presented ? "VideoNest" : self.playback.activeFile?.lastPathComponent ?? "VideoNest"
                if presented {
                    self.window.makeFirstResponder(nil)
                    if self.playback.reviewing { self.home.section = .review }
                } else if self.playback.workspace == .player {
                    self.window.makeFirstResponder(self.playerView)
                }
            }
        selectionObservation = playback.objectWillChange.receive(on: RunLoop.main).map { [weak self] _ in
            self?.notePresentation()
            return self?.playback.activeFile
        }.removeDuplicates().sink { [weak self] file in
            self?.trackpad.finish()
            self?.stopFrameRepeat()
            self?.cameraMenuItem?.isHidden = file.map(MediaQueue.isCamera) != true
            if file != nil { self?.fullScreenFooter.show() }
            self?.window.title = self?.playback.homePresented == true ? "VideoNest" : file?.lastPathComponent ?? "VideoNest"
            self?.playerView.magnification = 1
            self?.playerView.resetOrientation()
        }
        window.makeKeyAndOrderFront(nil)
        if playback.hasPendingMove { playback.checkPendingMove() }
        #if BRIDGE_TEST
        Task { await smokeBridge(playback, window) }
        #endif
        if !pendingFiles.isEmpty {
            playback.receiveFiles(pendingFiles)
            pendingFiles.removeAll()
        }
        if SequenceDependencies.shared.needsProtectionChoice {
            let alert = NSAlert()
            alert.messageText = "Protect media from earlier VideoNest profiles?"
            alert.informativeText = "Before moving or deleting files, check registered Studio projects and queued exports from earlier profiles, including 9.0, 10.0, 10.1 and 10.2 test profiles. This check is read-only. Nothing is imported. You can change this in Settings → Media Protection."
            alert.addButton(withTitle: "Include Earlier Profiles")
            alert.addButton(withTitle: "Current Profile Only")
            alert.beginSheetModal(for: window) { response in
                UserDefaults.standard.set(response == .alertFirstButtonReturn, forKey: SequenceDependencies.legacyKey)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let window else {
            pendingFiles += urls
            return
        }
        window.makeKeyAndOrderFront(nil)
        guard playback.workspace == .player, !playback.showsDuplicates, panel == nil, window.attachedSheet == nil else {
            playback.openError = "Finish the current task before opening other files."
            return
        }
        playback.receiveFiles(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return false
    }

    private func setDuplicateLayout(_ visible: Bool) {
        if visible {
            stopFrameRepeat()
            trackpad.finish()
            restoreCursor()
            fullScreenFooter.pointerLeftWindow()
            let frame = window.frame
            window.minSize = NSSize(width: 880, height: 626)
            if !window.styleMask.contains(.fullScreen), let bounds = window.screen?.visibleFrame,
               frame.width < 1020 || frame.height < 720 {
                let w = min(bounds.width, max(frame.width, 1080))
                let h = min(bounds.height, max(frame.height, 780))
                originalReviewFrame = frame
                window.setFrame(NSRect(x: min(bounds.maxX - w, max(bounds.minX, frame.midX - w / 2)),
                                       y: min(bounds.maxY - h, max(bounds.minY, frame.midY - h / 2)),
                                       width: w, height: h), display: true)
            }
            window.makeFirstResponder(nil)
        } else if window.minSize.width == 880 {
            window.minSize = NSSize(width: 440, height: 300)
            if let originalReviewFrame, !window.styleMask.contains(.fullScreen) {
                window.setFrame(originalReviewFrame, display: true)
            }
            originalReviewFrame = nil
            fullScreenFooter.show()
            window.makeFirstResponder(playerView)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        fullScreenFooter.show()
    }

    func windowDidResignKey(_ notification: Notification) {
        trackpad.finish()
        stopFrameRepeat()
        restoreCursor()
        fullScreenFooter.pointerLeftWindow()
    }

    // Use the actual hit view as well as the shared panel geometry. A SwiftUI
    // button above the video must remain a button even during an animation.
    func isVideoMenuEvent(_ event: NSEvent) -> Bool {
        guard event.type == .rightMouseDown ||
                (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
              event.window === window, !playback.showsDuplicates,
              window.attachedSheet == nil, NSApp.modalWindow == nil, panel == nil,
              !playback.fileOperation, playback.openError == nil, playback.hasVideo,
              !isSidebarEvent(event), !isFooterClick(event),
              let host = window.contentView, let parent = host.superview else { return false }
        let location = event.locationInWindow
        guard playerView.bounds.contains(playerView.convert(location, from: nil)) else { return false }
        var view = host.hitTest(parent.convert(location, from: nil))
        while let hit = view, hit !== host {
            if hit is NSControl { return false }
            if playback.cameraActive ? hit is Canvas : hit === playerView { return true }
            view = hit.superview
        }
        return false
    }

    private func isFooterClick(_ event: NSEvent) -> Bool {
        let point = playerView.convert(event.locationInWindow, from: nil)
        guard let distance = distanceFromBottom(point) else { return false }
        return isTransportPoint(point) || (fullScreenFooter.isBottomBarVisible && distance < fullScreenFooter.overlayHeight)
    }

    private func distanceFromBottom(_ point: CGPoint) -> CGFloat? {
        FullScreenFooter.distanceFromBottom(point, in: playerView.bounds, flipped: playerView.isFlipped)
    }

    private func isTransportPoint(_ point: CGPoint) -> Bool {
        let bounds = playerView.bounds
        let y = playerView.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y
        return fullScreenFooter.isVisible && fullScreenFooter.transportFrame.contains(CGPoint(x: point.x - bounds.minX, y: y))
    }

    private func isSidebarEvent(_ event: NSEvent) -> Bool {
        fullScreenFooter.isSidebarVisible && sidebarBounds.contains(playerView.convert(event.locationInWindow, from: nil))
    }

    private var sidebarBounds: CGRect {
        let size = fullScreenFooter.sidebarSize
        let bounds = playerView.bounds
        let origin = NSPoint(x: bounds.minX, y: playerView.isFlipped ? bounds.minY : bounds.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }

    private func updateOverlayPointer(_ event: NSEvent) {
        let point = playerView.convert(event.locationInWindow, from: nil)
        let area = sidebarBounds
        fullScreenFooter.updateSidebarPointer(
            isAtEdge: area.contains(point) && point.x - area.minX < FullScreenFooter.edgeWidth && !isTransportPoint(point),
            isInsideSidebar: area.contains(point)
        )
        fullScreenFooter.updateBottomBarPointer(distance: distanceFromBottom(point))
    }

    func windowDidEnterFullScreen(_ notification: Notification) { fullScreenFooter.setFullScreen(true) }

    func windowWillExitFullScreen(_ notification: Notification) { restoreCursor() }

    func windowDidExitFullScreen(_ notification: Notification) {
        lastPointerLocation = nil
        fullScreenFooter.setFullScreen(false)
    }

    func applicationDidResignActive(_ notification: Notification) { restoreCursor() }

    private var closingDraft: EditDraft?

    private func readyToClose() -> Bool {
        guard playback.projectSetup == nil, playback.clipEditor?.projectSetup == nil, !playback.fileOperation, !repairUI.isPresenting else { return false }
        guard playback.editingVideo else { return true }
        guard window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        if let editor = playback.clipEditor, editor.busy == nil, !editor.openingProject,
           editor.projects.allSatisfy({ $0.busy == nil }) {
            for project in editor.projects where project.audioDrafts.count > 0 {
                guard project.allowCloseWithDrafts() else { return false }
            }
            if editor.dirty {
                editor.stop()
                let alert = NSAlert()
                alert.messageText = editor.projects.count > 1
                    ? "Discard unsaved edits in all open projects and close?" : "Discard unsaved edits and close?"
                alert.informativeText = "Your original files will stay unchanged. Discarding removes this session’s recovery draft."
                alert.addButton(withTitle: "Keep Editing").keyEquivalent = "\r"
                alert.addButton(withTitle: "Discard Edits").hasDestructiveAction = true
                guard alert.runModal() == .alertSecondButtonReturn,
                      playback.clipEditor === editor, editor.busy == nil else { return false }
                editor.projects.forEach { $0.shutdown(discard: true) }
                closingDraft = editor.draft
                editor.draft.discard()
            }
            playback.endEditing(nil)
            return true
        }
        let alert = NSAlert()
        alert.messageText = "Finish editing before closing"
        alert.informativeText = "Finish or cancel the current operation and return to the player."
        alert.beginSheetModal(for: window)
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { readyToClose() }

    private var pendingDisplayTicket: UUID?
    private weak var pendingDisplayItem: AVPlayerItem?
    private var pendingDisplayFile: URL?
    private func notePresentation() {
        guard playback.needsDisplayReceipt, !playback.externalReview, playback.hasVideo,
              !playback.cameraActive, playback.engine.hevc == nil, playerView.isReadyForDisplay,
              let file = playback.activeFile, let item = playback.player.currentItem else {
            pendingDisplayTicket = nil
            localReceipt.cancel()
            return
        }
        let ticket = playback.reviewGeneration
        guard pendingDisplayTicket != ticket || pendingDisplayItem !== item || pendingDisplayFile != file else { return }
        pendingDisplayFile = file
        pendingDisplayItem = item
        pendingDisplayTicket = ticket
        localReceipt.awaitFrame(in: playerView, item: item, layer: { [weak self] in self?.playerView.currentVideoLayer }, valid: { [weak self, weak item] in
            guard let self, let item else { return false }
            let valid = self.playback.player.currentItem === item && self.playback.reviewGeneration == ticket &&
                self.playerView.isReadyForDisplay && item.status == .readyToPlay
            if !valid { self.pendingDisplayTicket = nil }
            return valid
        }, presented: { [weak self] window in
            self?.pendingDisplayTicket = nil
            self?.playback.acknowledgePicture(file, generation: ticket, external: false, window: window)
        })
    }

    func windowWillClose(_ notification: Notification) {
        localReceipt.cancel()
        VideoDisplays.shared.stop()
        stopFrameRepeat()
        restoreCursor()
        frameExportTask?.cancel()
        playback.close()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        stopFrameRepeat()
        restoreCursor()
        guard readyToClose() else { return .terminateCancel }
        // The last window may already be gone when the final write finishes.
        // Report a new failure here instead of presenting a SwiftUI sheet.
        let reportWriteFailure = playback.reviews.storageError == nil
        playback.reviews.onError = nil
        Task {
            async let thumbnails: Void = ThumbnailLoader.shared.shutdown()
            await closingDraft?.flush()
            closingDraft = nil
            await playback.shutdown()
            await thumbnails
            if reportWriteFailure, let error = playback.reviews.storageError {
                let alert = NSAlert()
                alert.messageText = "Some review changes could not be saved"
                alert.informativeText = error
                alert.addButton(withTitle: "Quit VideoNest")
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func restoreCursor() {
        guard cursorHidden else { return }
        NSCursor.setHiddenUntilMouseMoves(false)
        cursorHidden = false
    }

    private func notePlayerActivity(_ event: NSEvent) {
        switch event.type {
        case .mouseEntered, .mouseExited:
            // Moving or rebuilding an overlay can change tracking areas with the pointer at rest.
            return
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let location = event.locationInWindow
            guard location != lastPointerLocation else { return }
            lastPointerLocation = location
            restoreCursor()
        default: break
        }
        fullScreenFooter.show()
    }

    private func hideCursorIfAppropriate() {
        guard !playback.isHome, playback.workspace == .player, !playback.showsDuplicates, fullScreenFooter.isFullScreen, NSApp.isActive, window.isKeyWindow, window.attachedSheet == nil,
              !fullScreenFooter.pointerOverSidebar, !fullScreenFooter.pointerOverBottomBar else { return }
        lastPointerLocation = window.mouseLocationOutsideOfEventStream
        NSCursor.setHiddenUntilMouseMoves(true)
        cursorHidden = true
    }

    func applicationWillTerminate(_ notification: Notification) {
        VideoDisplays.shared.stopWatchingAudio()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    }

    @objc private func chooseFiles() { presentOpenPanel(folderOnly: false) }
    @objc private func chooseFolder() { presentOpenPanel(folderOnly: true) }

    @objc private func chooseProject() { presentProjectPicker() }
    @objc private func recoverProject() {
        guard panel == nil, window.attachedSheet == nil, playback.workspace == .player,
              playback.canStartProject else { return }
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 420),
                            styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "Recover Edit"
        sheet.contentViewController = NSHostingController(rootView:
            RecoveryBrowser(store: NLEDocumentStore(directory: ReviewStore.storageDirectory)) { [weak self, weak sheet] url in
                guard let self, let sheet else { return }
                self.window.endSheet(sheet)
                if let url { self.playback.beginProject(url) }
            })
        window.beginSheet(sheet)
    }

    private func presentProjectPicker(template: Bool = false) {
        guard panel == nil, window.attachedSheet == nil, playback.workspace == .player else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: EditProject.ext) ?? .data]
        picker.prompt = "Open Project"
        if template {
            picker.title = "Use Layout from Project"
            picker.prompt = "Use Layout"
            picker.message = "Choose a .vnedit project or saved layout to reuse its sequence settings and tracks. Media and edits stay in the original."
        }
        panel = picker
        picker.beginSheetModal(for: window) { [weak self] response in
            self?.panel = nil
            if response == .OK, let url = picker.url {
                if template { self?.playback.beginProjectLaunch(.template(url)) }
                else { self?.playback.beginProject(url) }
            }
        }
    }

    private func presentOpenPanel(folderOnly: Bool) {
        guard panel == nil, window.attachedSheet == nil, !playback.fileOperation, !playback.showsDuplicates else { return }
        window.makeKeyAndOrderFront(nil)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = !folderOnly
        panel.allowsMultipleSelection = !folderOnly
        if !folderOnly {
            // Keep folders selectable alongside the supported media types in ⌘O.
            let extensions = MediaQueue.supportedExtensions.union(["insv"])
            panel.allowedContentTypes = [.folder] + extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        }
        panel.prompt = folderOnly ? "Open Folder" : "Open"
        self.panel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            self?.panel = nil
            if response == .OK { self?.playback.receiveFiles(panel.urls) }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "o" {
            if window.isKeyWindow, !event.isARepeat, !playback.browser.loading { chooseProject() }
            return true
        }
        if modifiers == .command {
            switch event.keyCode {
            case 126:
                if !event.isARepeat { parentFolder() }
                return true
            case 125:
                if !event.isARepeat { enterFolder() }
                return true
            case 51:
                if !event.isARepeat { trash() }
                return true
            default:
                break
            }
            if event.charactersIgnoringModifiers == "[" {
                if !event.isARepeat { backFolder() }
                return true
            }
            if event.charactersIgnoringModifiers == "]" {
                if !event.isARepeat { forwardFolder() }
                return true
            }
            if event.charactersIgnoringModifiers == "z" {
                if !event.isARepeat { undoTrash() }
                return true
            }
        }
        if modifiers == .command || modifiers == [.command, .shift] {
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoomIn(); return true
            case "-": zoomOut(); return true
            case "0" where modifiers == .command: resetZoom(); return true
            default: break
            }
        }
        guard modifiers.isEmpty, playback.queue != nil || (playback.reviewing && playback.canUndoTrash) else { return false }
        switch event.keyCode {
        case 53 where playback.visualReturnID == playback.queueID:
            visualReview()
        case 126: previous()
        case 125: next()
        case 123: horizontalArrow(-1, event: event)
        case 124: horizontalArrow(1, event: event)
        case 49:
            if !event.isARepeat { togglePlaying() }
        default:
            if playback.reviewing, let key = event.charactersIgnoringModifiers.flatMap(ArchiveShortcut.normalized),
               key != ArchiveShortcut.current, let action = ReviewKey.allCases.first(where: { $0.key == key }) {
                if !event.isARepeat { action.run(playback) }
                return true
            }
            if event.charactersIgnoringModifiers?.lowercased() == "e", ArchiveShortcut.current != "e",
               playback.canEditVideo {
                if !event.isARepeat { editVideo() }
                return true
            }
            guard playback.canArchive, let characters = event.charactersIgnoringModifiers,
                  ArchiveShortcut.normalized(characters) == ArchiveShortcut.current else { return false }
            if !event.isARepeat { archive() }
        }
        return true
    }

    @objc func editVideo() { playback.beginEditing() }
    @objc func addSceneToEdit() {
        guard playback.canEditVideo, !playback.cameraActive, let url = playback.activeFile else { return }
        playback.addToEdit(url: url, seconds: PlayerTransport(playback: playback).currentTime)
    }
    @objc func openSceneCollection() { playback.showSceneShelf() }
    @objc func showExportQueue() { playback.showsExportQueue = true }
    @objc func visualReview() {
        playback.visualReturnID = nil
        playback.enterWorkspace(.visual)
    }
    @objc func cleanupReview() { playback.enterWorkspace(.cleanup) }

    @objc private func previous() { playback.move(-1) }
    @objc private func next() { playback.move(1) }
    @objc private func togglePlaying() { playback.togglePlaying() }
    @objc private func stepBackward() { playback.stepFrame(-1) }
    @objc private func stepForward() { playback.stepFrame(1) }
    @objc private func skipBackward() { skip(byDirection: -1) }
    @objc private func skipForward() { skip(byDirection: 1) }

    private func skip(byDirection direction: Int) {
        playback.skip(Double(direction * PlayerPreferences.skipSeconds))
    }

    private func horizontalArrow(_ direction: Int, event: NSEvent) {
        if PlayerTransport(playback: playback).usesTimedSkip {
            stopFrameRepeat()
            skip(byDirection: direction)
            return
        }
        guard !event.isARepeat, playback.canStepFrame(direction) else { return }
        stopFrameRepeat()
        playback.stepFrame(direction)
        let hold = UUID()
        heldArrow = (event.keyCode, hold)
        frameRepeat = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(300))
                while let self, self.heldArrow?.id == hold {
                    if !self.playback.isPaused {
                        self.stopFrameRepeat()
                        return
                    }
                    self.playback.stepFrame(direction, whileHeld: { [weak self] in self?.heldArrow?.id == hold })
                    try await Task.sleep(for: .milliseconds(55))
                }
            } catch {
                return
            }
        }
    }

    private func stopFrameRepeat() {
        heldArrow = nil
        frameRepeat?.cancel()
        frameRepeat = nil
    }
    @objc func archive() { playback.archiveCurrent() }
    @objc func trash() { playback.trashCurrent() }
    @objc func undoTrash() { playback.undoTrash() }
    @objc func zoomIn() { if let camera = playback.camera { camera.zoom(0.8) } else { setZoom(magnification * 1.25) } }
    @objc func zoomOut() { if let camera = playback.camera { camera.zoom(1.25) } else { setZoom(magnification / 1.25) } }
    @objc func resetZoom() { if let camera = playback.camera { camera.reset() } else { setZoom(1) } }
    @objc func rotateClockwise() { rotateVideo(by: 1) }
    @objc func rotateCounterclockwise() { rotateVideo(by: -1) }
    @objc func mirrorVideo() {
        guard playback.hasVideo else { return }
        playerView.toggleMirror()
        playback.engine.hevc?.orientation = playerView.pictureOrientation
    }

    private func rotateVideo(by turn: Int) {
        guard playback.hasVideo else { return }
        playerView.rotate(by: turn)
        playback.engine.hevc?.orientation = playerView.pictureOrientation
    }

    @objc func saveRepairedCopy() {
        guard window.attachedSheet == nil, !repairUI.isPresenting, frameExportTask == nil,
              let summary = playback.repairSummary else { return }
        trackpad.finish()
        stopFrameRepeat()
        restoreCursor()
        repairUI.present(summary, in: window)
    }

    @objc func copyPicture() { exportPicture(save: false) }
    @objc func savePicture() { exportPicture(save: true) }

    private func exportPicture(save: Bool) {
        guard playback.hasVideo, frameExportTask == nil, window.attachedSheet == nil else { return }
        if let camera = playback.camera {
            guard camera.canExport else { return }
            if save { camera.exportPNG(.capture) } else { camera.copyFrame() }
            return
        }
        let filename = playback.queue?.current.deletingPathExtension().lastPathComponent ?? "VideoNest"
        let orientation = playerView.pictureOrientation
        frameExportTask = Task { [weak self] in
            guard let self else { return }
            defer { self.frameExportTask = nil }
            let image = await self.playback.captureFrame()
            guard !Task.isCancelled else { return }
            guard let image else {
                self.playback.openError = "Could not capture the frame."
                return
            }
            if save {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.png]
                panel.nameFieldStringValue = "\(filename) – frame.png"
                let includeOrientation = NSButton(checkboxWithTitle: "Include rotation and mirroring",
                                                  target: nil, action: nil)
                includeOrientation.state = .on
                panel.accessoryView = includeOrientation
                if await panel.beginSheetModal(for: self.window) == .OK, let url = panel.url {
                    guard let data = FrameExport.png(image, orientation: includeOrientation.state == .on ? orientation : .identity) else {
                        self.playback.openError = "Could not convert the frame to PNG."
                        return
                    }
                    do { try data.write(to: url, options: .atomic) }
                    catch { self.playback.openError = "Could not save the frame. " + error.localizedDescription }
                }
            } else if let data = FrameExport.png(image, orientation: orientation) {
                let clipboard = NSPasteboard.general
                clipboard.clearContents()
                clipboard.setData(data, forType: .png)
            } else {
                self.playback.openError = "Could not copy the frame."
            }
        }
    }

    @objc private func pinch(_ gesture: NSMagnificationGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        let zoom = magnification * (1 + gesture.magnification)
        gesture.magnification = 0
        guard playback.hasVideo else { return }
        if playback.engine.hevc != nil { setZoom(zoom); return }
        playerView.setMagnification(min(64, max(1, zoom)), centeredAt: gesture.location(in: playerView))
        playerView.updateVideoOrientation()
    }

    private var magnification: CGFloat { playback.engine.hevc?.zoom ?? playerView.magnification }

    private func setZoom(_ zoom: CGFloat) {
        guard playback.hasVideo else { return }
        if let direct = playback.engine.hevc { direct.zoom = min(64, max(1, zoom)); return }
        playerView.magnification = min(64, max(1, zoom))
        playerView.updateVideoOrientation()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(openUserGuide) { return true }
        if item.action == #selector(newProject), let editor = playback.clipEditor,
           let current = editor.sequenceEditor {
            return playback.workspace == .editor && panel == nil && window.attachedSheet == nil &&
                !editor.openingProject && editor.projectSetup == nil && editor.busy == nil && current.busy == nil
        }
        guard playback.workspace == .player, !playback.showsDuplicates else { return false }
        guard !playback.fileOperation else { return false }
        if item.action == #selector(showAbout) || item.action == #selector(showSettings) { return true }
        if playback.openingFromHome { return false }
        if item.action == #selector(toggleHome) {
            item.title = playback.homePresented ? "Back to Player" : "Home"
            return (playback.canPresentHome || playback.homePresented) && panel == nil && window.attachedSheet == nil
        }
        if item.action == #selector(newProject) || item.action == #selector(chooseProject) || item.action == #selector(recoverProject) {
            return !playback.browser.loading && panel == nil && window.attachedSheet == nil
        }
        if item.action == #selector(chooseFiles) || item.action == #selector(chooseFolder) {
            return panel == nil && window.attachedSheet == nil
        }
        if playback.isHome {
            if item.action == #selector(undoTrash) {
                item.title = playback.undoTitle
                return playback.canUndoTrash && !editingText && window.attachedSheet == nil
            }
            return [#selector(showLibrary), #selector(openSceneCollection), #selector(showExportQueue),
                    #selector(checkVideoHealth)].contains(item.action) && panel == nil && window.attachedSheet == nil
        }
        if item.action == #selector(skipBackward) || item.action == #selector(skipForward) {
            let direction = item.action == #selector(skipBackward) ? "Back" : "Forward"
            let seconds = PlayerPreferences.skipSeconds
            item.title = "Skip \(direction) \(seconds) \(seconds == 1 ? "Second" : "Seconds")"
            return window.isKeyWindow && window.attachedSheet == nil &&
                PlayerTransport(playback: playback).canSkip
        }
        guard window.isKeyWindow, window.attachedSheet == nil else { return false }
        switch item.action {
        case #selector(addSceneToEdit): return playback.canEditVideo && !playback.cameraActive && !editingText
        case #selector(openSceneCollection): return !playback.browser.loading && !editingText
        case #selector(showExportQueue): return window.attachedSheet == nil && !editingText
        case #selector(editVideo):
            item.title = playback.cameraActive ? "360 Studio…" : "Edit Video…"
            return playback.canEditVideo && !editingText
        case #selector(visualReview): return playback.queue != nil || playback.browser.preview != nil
        case #selector(cleanupReview): return !playback.preparingReviews && !playback.browser.loading
        case #selector(previous): return playback.canMove(-1)
        case #selector(next): return playback.canMove(1)
        case #selector(archive):
            item.subtitle = "Shortcut: " + ArchiveShortcut.label(for: ArchiveShortcut.current)
            return playback.canArchive && playback.openError == nil && !editingText
        case #selector(checkVideoHealth): return !repairUI.isPresenting
        case #selector(findDuplicates): return playback.canFindDuplicates
        case #selector(quickReview):
            item.title = playback.quickReview.menuTitle
            return playback.quickReview.isRunning || (playback.hasVideo && playback.visiblePosition != nil)
        case #selector(toggleReview):
            item.title = playback.reviewing ? "End Review" : "Start Review"
            return playback.reviewing || canStartReview
        case #selector(resumeReview):
            item.title = playback.canResumeReview ? playback.resumeReviewTitle : "Resume Last Session"
            return playback.canResumeReview && !playback.browser.loading
        case #selector(reviewPass(_:)):
            return canStartReview
        case #selector(reviewSkipped):
            item.title = "Review Skipped (\(playback.skippedCount))"
            return canUseReviewActions && playback.skippedCount > 0 && !playback.preparingReviews
        case #selector(toggleSamples):
            item.state = playback.reviewSamples ? .on : .off
            return canUseReviewActions
        case #selector(reviewAction(_:)):
            let action = ReviewKey.allCases[item.tag]
            // Plain shortcuts are routed by handleKey so typing in a field,
            // holding a key or recording a shortcut cannot trigger a decision.
            let name = action == .undo && playback.canUndoTrash ? playback.undoTitle : action.title
            item.title = action.shortcutLabel.isEmpty ? name : "\(name)    ·    \(action.shortcutLabel)"
            return canUseReviewActions && action.isEnabled(playback)
        case #selector(findFile): return playback.hasSidebar
        case #selector(parentFolder): return playback.browser.parent != nil && !editingText
        case #selector(enterFolder): return playback.markedFolder != nil && !editingText
        case #selector(backFolder): return !playback.browser.back.isEmpty && !editingText
        case #selector(forwardFolder): return !playback.browser.forward.isEmpty && !editingText
        case #selector(trash):
            item.subtitle = playback.reviewing && !ReviewKey.trash.key.isEmpty
                ? "Review shortcut: " + ReviewKey.trash.shortcutLabel : nil
            return playback.canTrash && !editingText
        case #selector(undoTrash):
            item.title = playback.undoTitle
            return playback.canUndoTrash && !editingText
        case #selector(togglePlaying): return playback.phase == .ready
        case #selector(stepBackward): return playback.canStepFrame(-1)
        case #selector(stepForward): return playback.canStepFrame(1)
        case #selector(zoomIn): return playback.hasVideo && (playback.cameraActive || magnification < 64)
        case #selector(zoomOut), #selector(resetZoom): return playback.hasVideo && (playback.cameraActive || magnification > 1)
        case #selector(rotateClockwise), #selector(rotateCounterclockwise): return playback.hasVideo && !playback.cameraActive
        case #selector(showFileInspector): return playback.activeFile != nil
        case #selector(adjustSubtitleTiming):
            guard playback.subtitles.selection.supportsDelay else { return false }
            switch item.tag {
            case -1: return playback.subtitles.delay > -60
            case 1: return playback.subtitles.delay < 60
            default: return playback.subtitles.delay != 0
            }
        case #selector(saveRepairedCopy):
            return playback.repairSummary != nil && !repairUI.isPresenting && frameExportTask == nil
        case #selector(copyPicture), #selector(savePicture): return playback.hasVideo && frameExportTask == nil && (!playback.cameraActive || playback.camera?.canExport == true)
        case #selector(mirrorVideo):
            item.state = playerView.isMirrored ? .on : .off
            return playback.hasVideo && !playback.cameraActive
        case #selector(toggleRememberView):
            item.state = playback.camera?.rememberView == true ? .on : .off
            return playback.camera?.lockDirection == false
        case #selector(toggleLockDirection):
            item.state = playback.camera?.lockDirection == true ? .on : .off
            return playback.camera?.current != nil
        case #selector(toggleSmoothing):
            item.state = playback.camera?.smoothing == nil ? .off : .on
            return playback.camera?.canSmooth == true
        case #selector(cameraMode(_:)):
            item.state = playback.camera?.mode == ViewMode.allCases[item.tag] ? .on : .off
            return playback.cameraActive && playback.hasVideo && !editingText
        case #selector(bookmark):
            return playback.camera?.canBookmark == true && !editingText
        case #selector(chooseTour(_:)):
            return playback.camera?.canRate == true && !editingText
        case #selector(contactSheet): return playback.camera?.canExport == true
        case #selector(checkPendingMove): return playback.hasPendingMove
        case #selector(previousRated): return playback.reviewing && playback.progressTarget != nil
        default: return true
        }
    }

    @objc func previousRated() { playback.previousRatedVideo() }
    @objc private func checkPendingMove() { playback.checkPendingMove() }
    @objc private func importPreview() { playback.importPreview() }
    @objc func cameraMode(_ item: NSMenuItem) {
        playback.camera?.setMode(ViewMode.allCases[item.tag])
    }
    @objc private func chooseTour(_ item: NSMenuItem) {
        playback.camera?.playConfiguredSamples(item.tag == 0 ? .guided : .pan)
    }
    @objc private func contactSheet() { playback.camera?.exportPNG(.sheet) }
    private var guideTopic: String {
        if settingsWindow.window?.isKeyWindow == true { return "settings" }
        if playback.projectSetup != nil || playback.clipEditor?.projectSetup != nil { return "media" }
        if playback.showsExportQueue { return "queue" }
        if playback.showsSceneShelf { return "sources" }
        if playback.showsHealth { return "health" }
        if playback.showsDuplicates { return "duplicates" }
        if playback.showsLibrary { return "library" }
        switch playback.workspace {
        case .visual, .cleanup: return "review"
        case .studio: return "panorama"
        case .editor:
            guard let sequence = playback.clipEditor?.sequenceEditor else { return "quick" }
            if sequence.showLibrary { return "sources" }
            if sequence.composing { return "inspector" }
            let desk = sequence.initialWorkspace ?? .edit
            return desk == .media ? "sources" : desk.rawValue.lowercased()
        case .player:
            if playback.isHome {
                switch home.section {
                case .watch: return "player"
                case .cleanUp: return "duplicates"
                case .review: return "review"
                case .quickEdit: return "first-trim"
                case .studio: return "first-movie"
                }
            }
            if playback.cameraActive { return "panorama" }
            return playback.reviewing ? "review" : "player"
        }
    }

    @objc private func openUserGuide(_ sender: NSMenuItem) {
        let topic = sender.tag == 1 ? guideTopic : "index"
        if let page = Bundle.main.url(forResource: topic, withExtension: "html", subdirectory: "UserGuide"),
           NSWorkspace.shared.open(page) { return }
        let alert = NSAlert()
        alert.messageText = "Could not open the VideoNest User Guide"
        alert.informativeText = "Check that the guide is included in this build and that a browser can open local HTML files."
        alert.runModal()
    }

    @objc private func showCameraHelp() {
        let alert = NSAlert()
        alert.messageText = "Viewing a 360° recording"
        alert.informativeText = """
        Open a folder or either ONE R original. Keep both matching 5.7K AVC lens files (00 and 10) together. The 11 preview is optional.

        Drag or scroll to look around. Pinch to zoom. Use ⌘1–4 to change views and ⌘0 to reset. Click a detail in an overview to inspect it in pause. Use ⌘D to bookmark a frame and viewing direction.

        One recording counts as one video. Archive moves the entire group after confirmation. Use ⌘Z to undo. If a file is missing, check Needs Attention and retry after copying finishes.
        """
        alert.runModal()
    }
    @objc func toggleRememberView() { playback.camera?.toggleRememberView() }
    @objc func toggleLockDirection() { playback.camera?.toggleLockDirection() }
    @objc private func toggleSmoothing() { playback.camera?.toggleMotion() }
    @objc private func goToMark(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let mark = playback.camera?.bookmarks.first(where: { $0.id == id }) else { return }
        playback.camera?.jump(to: mark)
    }
    @objc func bookmark() { playback.camera?.addBookmark() }
    @objc func quickReview() { playback.quickReview.toggle(playback) }
    @objc func checkVideoHealth() {
        playback.quickReview.cancel()
        playback.showsHealth = true
    }
    @objc func findDuplicates() {
        playback.quickReview.cancel()
        playback.showsDuplicates = true
    }
    @objc private func showLibrary() {
        playback.quickReview.cancel()
        playback.showsLibrary = true
    }
    private var editingText: Bool {
        window.firstResponder is NSText || window.firstResponder is NSTextField
    }

    private var canUseReviewActions: Bool {
        playback.reviewing && playback.browser.preview == nil && !playback.browser.loading && !editingText
    }

    private var canStartReview: Bool {
        guard !playback.browser.loading else { return false }
        return playback.browser.preview == nil ? playback.totalVideoCount > 0 : playback.browser.matches.totalVideoCount > 0
    }

    @objc func toggleReview() {
        if playback.reviewing { playback.endReview() }
        else { beginReview(nil) }
    }

    private func beginReview(_ status: ReviewStatus?) {
        fullScreenFooter.revealSidebar()
        playback.startReview(status)
    }

    @objc private func reviewPass(_ item: NSMenuItem) {
        beginReview(item.representedObject as? ReviewStatus)
    }

    @objc private func resumeReview() {
        fullScreenFooter.revealSidebar()
        playback.resumeReview()
    }

    @objc private func reviewSkipped() {
        fullScreenFooter.revealSidebar()
        playback.showSkipped()
    }

    @objc private func toggleSamples() {
        playback.setReviewSamples(!playback.reviewSamples)
    }

    @objc func reviewAction(_ item: NSMenuItem) {
        let action = ReviewKey.allCases[item.tag]
        guard canUseReviewActions, action.isEnabled(playback) else { return }
        action.run(playback)
    }

    private func navigate(_ url: URL?, _ direction: FolderBrowser.Direction = .visit) {
        guard let url else { return }
        fullScreenFooter.revealSidebar()
        playback.browse(url, direction: direction)
    }

    @objc private func parentFolder() { navigate(playback.browser.parent) }
    @objc private func enterFolder() { navigate(playback.markedFolder) }
    @objc private func backFolder() { navigate(playback.browser.back.last, .back) }
    @objc private func forwardFolder() { navigate(playback.browser.forward.last, .forward) }

    @objc private func findFile() { fullScreenFooter.focusSearch() }

    private func installMenu() {
        let main = NSMenu()
        let app = addMenu("VideoNest", to: main)
        addItem("About VideoNest", #selector(showAbout), "", to: app)
        app.addItem(.separator())
        addItem("Settings…", #selector(showSettings), ",", to: app)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide VideoNest", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)),
                                     keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit VideoNest", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = addMenu("File", to: main)
        addItem("Home", #selector(toggleHome), "h", modifiers: [.command, .shift], to: file)
        addItem("New Project…", #selector(newProject), "n", to: file)
        addItem("Open…", #selector(chooseFiles), "o", to: file)
        addItem("Open Edit Project…", #selector(chooseProject), "o", modifiers: [.command, .shift], to: file)
        addItem("Recover Edit…", #selector(recoverProject), "", to: file)
        addItem("Open Folder…", #selector(chooseFolder), "o", modifiers: [.command, .option], to: file)
        addItem("Archive Library…", #selector(showLibrary), "", to: file)
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(.separator())
        addItem("Save Frame as PNG…", #selector(savePicture), "s", modifiers: [.command, .shift], to: file)
        addItem("Video Health Check…", #selector(checkVideoHealth), "", to: file)
        addItem("Save Repaired Copy…", #selector(saveRepairedCopy), "", to: file)
        addItem("Archive Video", #selector(archive), "", to: file)
        addItem("Move to Trash", #selector(trash), "\u{8}", to: file)

        let edit = addMenu("Edit", to: main)
        addItem("Edit Video…", #selector(editVideo), "", to: edit)
        addItem("Add to Edit…", #selector(addSceneToEdit), "", to: edit)
        addItem("Scene Collection…", #selector(openSceneCollection), "", to: edit)
        addItem("Export Queue…", #selector(showExportQueue), "", to: edit)
        addItem("Find File…", #selector(findFile), "f", to: edit)
        addItem("Undo File Move", #selector(undoTrash), "z", to: edit)
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        addItem("Copy Frame", #selector(copyPicture), "c", modifiers: [.command, .shift], to: edit)

        let playback = addMenu("Playback", to: main)
        addItem("Play or Pause", #selector(togglePlaying), " ", modifiers: [], to: playback)
        playback.addItem(.separator())
        addItem("Previous File", #selector(previous), "\u{F700}", modifiers: [], to: playback)
        addItem("Next File", #selector(next), "\u{F701}", modifiers: [], to: playback)
        addItem("Previous Frame", #selector(stepBackward), "\u{F702}", modifiers: [], to: playback)
        addItem("Next Frame", #selector(stepForward), "\u{F703}", modifiers: [], to: playback)
        addItem("Skip Back", #selector(skipBackward), "", to: playback)
        addItem("Skip Forward", #selector(skipForward), "", to: playback)
        playback.addItem(.separator())
        for tracks in [audioMenu, subtitleMenu] {
            tracks.delegate = self
            let item = NSMenuItem(title: tracks.title, action: nil, keyEquivalent: "")
            item.submenu = tracks
            playback.addItem(item)
        }

        let review = addMenu("Review", to: main)
        addItem("Visual Review…", #selector(visualReview), "g", modifiers: [.command, .shift], to: review)
        addItem("Review Cleanup & History…", #selector(cleanupReview), "", to: review)
        review.addItem(.separator())
        addItem("Start Review", #selector(toggleReview), "", to: review)
        addItem("Resume Last Session", #selector(resumeReview), "", to: review)
        review.addItem(.separator())
        for (name, status): (String, ReviewStatus?) in [
            ("Review All Videos", nil), ("Continue Unreviewed", .unreviewed),
            ("Videos Marked “Review Again”", .again), ("Videos Marked “Remove Later”", .removeLater)
        ] {
            addItem(name, #selector(reviewPass(_:)), "", to: review)
            review.items.last?.representedObject = status
        }
        addItem("Previous Rated Video", #selector(previousRated), "", to: review)
        addItem("Review Skipped", #selector(reviewSkipped), "", to: review)
        addItem("Play Samples for Each Video", #selector(toggleSamples), "", to: review)
        review.addItem(.separator())
        for (index, key) in ReviewKey.allCases.enumerated() where key != .trash {
            addItem(key.title, #selector(reviewAction(_:)), "", to: review)
            review.items.last?.tag = index
        }
        review.addItem(.separator())
        addItem("Find Duplicates…", #selector(findDuplicates), "", to: review)
        addItem("Import Preview Data…", #selector(importPreview), "", to: review)
        addItem("Check Interrupted Move…", #selector(checkPendingMove), "", to: review)
        addItem("Quick Review", #selector(quickReview), "", to: playback)
        let view = addMenu("View", to: main)
        addMenu("Displays", to: view).delegate = VideoDisplays.shared
        view.addItem(.separator())
        addItem("Enclosing Folder", #selector(parentFolder), "\u{F700}", to: view)
        addItem("Open Selected Folder", #selector(enterFolder), "\u{F701}", to: view)
        addItem("Back to Previous Folder", #selector(backFolder), "[", to: view)
        addItem("Forward to Next Folder", #selector(forwardFolder), "]", to: view)
        view.addItem(.separator())
        addItem("Show File Information…", #selector(showFileInspector), "i", to: view)
        view.addItem(.separator())
        addItem("Zoom In", #selector(zoomIn), "+", to: view)
        addItem("Zoom Out", #selector(zoomOut), "-", to: view)
        addItem("Reset Zoom", #selector(resetZoom), "0", to: view)
        view.addItem(.separator())
        let tools = addMenu("360° View", to: view)
        cameraMenuItem = view.items.last
        cameraMenuItem?.isHidden = true
        for (i, mode) in ViewMode.allCases.enumerated() {
            addItem(mode.title, #selector(cameraMode(_:)), String(i + 1), to: tools)
            tools.items.last?.tag = i
        }
        tools.addItem(.separator())
        addItem("Add 360° Bookmark", #selector(bookmark), "d", to: tools)
        cameraMarks.delegate = self
        let marks = tools.addItem(withTitle: cameraMarks.title, action: nil, keyEquivalent: "")
        marks.submenu = cameraMarks
        addItem("Remember View", #selector(toggleRememberView), "", to: tools)
        addItem("Lock Direction", #selector(toggleLockDirection), "", to: tools)
        addItem("Motion Smoothing (Experimental)", #selector(toggleSmoothing), "", to: tools)
        tools.addItem(.separator())
        for (i, title) in ["Guided Tour", "Slow Pan"].enumerated() {
            addItem(title, #selector(chooseTour(_:)), "", to: tools)
            tools.items.last?.tag = i
        }
        addItem("360° Contact Sheet…", #selector(contactSheet), "", to: tools)
        view.addItem(.separator())
        addItem("Rotate Clockwise 90°", #selector(rotateClockwise), "r", to: view)
        addItem("Rotate Counterclockwise 90°", #selector(rotateCounterclockwise), "r", modifiers: [.command, .shift], to: view)
        addItem("Flip Horizontally", #selector(mirrorVideo), "m", modifiers: [.command, .shift], to: view)
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
                                      keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]

        let windows = addMenu("Window", to: main)
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(.separator())
        windows.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        let help = addMenu("Help", to: main)
        addItem("Help for This Workspace", #selector(openUserGuide), "?", to: help)
        help.items.last?.tag = 1
        addItem("VideoNest User Guide", #selector(openUserGuide), "", to: help)
        help.addItem(.separator())
        addItem("Viewing 360° Recordings", #selector(showCameraHelp), "", to: help)
        NSApp.helpMenu = help
        NSApp.windowsMenu = windows
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard !playback.isHome else { return }
        if menu === cameraMarks {
            for mark in playback.camera?.bookmarks ?? [] {
                addItem(mark.title, #selector(goToMark(_:)), "", to: menu)
                menu.items.last?.representedObject = mark.id
            }
            if menu.items.isEmpty { menu.addItem(withTitle: "No Bookmarks", action: nil, keyEquivalent: "") }
            return
        }
        if menu === audioMenu, !playback.audioTracks.options.isEmpty {
            addTrack("Automatic", value: nil, selected: playback.audioTracks.selection == nil,
                     action: #selector(chooseAudioTrack(_:)), to: menu)
            for track in playback.audioTracks.options {
                addTrack(track.title, value: track.id, selected: playback.audioTracks.selection == track.id,
                         action: #selector(chooseAudioTrack(_:)), to: menu)
            }
        } else if menu === subtitleMenu, !playback.subtitles.options.isEmpty {
            for option in playback.subtitles.options {
                addTrack(option.title, value: option.id, selected: playback.subtitles.selection == option.id,
                         action: #selector(chooseSubtitleTrack(_:)), to: menu)
            }
            if playback.subtitles.selection.supportsDelay {
                menu.addItem(.separator())
                for (title, step) in [("Show Subtitles 0.25 s Earlier", -1), ("Show Subtitles 0.25 s Later", 1),
                                      ("Reset Subtitle Delay", 0)] {
                    let item = menu.addItem(withTitle: title, action: #selector(adjustSubtitleTiming(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = step
                }
            }
        } else {
            let item = NSMenuItem(title: menu === audioMenu ? "No Audio Tracks" : "No Subtitle Tracks",
                                  action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
    }

    private func addTrack(_ title: String, value: Any?, selected: Bool, action: Selector, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.state = selected ? .on : .off
    }

    @objc private func chooseAudioTrack(_ item: NSMenuItem) {
        playback.audioTracks.select(item.representedObject as? Int)
    }

    @objc private func chooseSubtitleTrack(_ item: NSMenuItem) {
        guard let selection = item.representedObject as? SubtitlePlayback.Selection,
              playback.subtitles.options.contains(where: { $0.id == selection }) else { return }
        playback.subtitles.select(selection)
    }

    @objc private func adjustSubtitleTiming(_ item: NSMenuItem) {
        playback.subtitles.setDelay(item.tag == 0 ? 0 : playback.subtitles.delay + Double(item.tag) * 0.25)
    }

    @objc private func showSettings() {
        settingsWindow.showWindow(nil)
        settingsWindow.window?.makeKeyAndOrderFront(nil)
    }

    private func makeSettingsWindow() -> NSWindowController {
        let window = NSWindow(contentViewController: NSHostingController(rootView: PlayerSettings(playback: playback)))
        window.title = "VideoNest Settings"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.contentMinSize = NSSize(width: 760, height: 480)
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1200, height: 850)
        window.setContentSize(NSSize(width: min(974, max(760, visible.width - 80)),
                                     height: min(706, max(480, visible.height - 100))))
        window.setFrameAutosaveName("VideoNest.Settings.65")
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.center()
        return NSWindowController(window: window)
    }

    @objc func showFileInspector() {
        playback.showsInspector = true
    }

    @objc private func showAbout() {
        aboutWindow.showWindow(nil)
        aboutWindow.window?.makeKeyAndOrderFront(nil)
    }

    private func addMenu(_ title: String, to parent: NSMenu) -> NSMenu {
        let item = NSMenuItem()
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        parent.addItem(item)
        return submenu
    }

    private func addItem(_ title: String, _ action: Selector, _ key: String, modifiers: NSEvent.ModifierFlags = .command,
                         to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
    }
}

extension VideoNestApp {
    @objc func newProject() {
        guard panel == nil, window.attachedSheet == nil else { return }
        if playback.workspace == .editor { playback.clipEditor?.requestProject() }
        else if playback.workspace == .player { playback.requestProject() }
    }

    @objc func toggleHome() {
        if playback.homePresented { playback.dismissHome() }
        else { playback.presentHome() }
    }

    func handleHomeKey(_ event: NSEvent) -> Bool {
        guard window.isKeyWindow, window.attachedSheet == nil, panel == nil, !editingText,
              NSApp.modalWindow == nil, playback.openError == nil,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        if event.keyCode == 53 {
            if !event.isARepeat {
                if playback.openingFromHome { playback.cancelHomeOpen() }
                else { playback.dismissHome() }
            }
            return true
        }
        guard !playback.openingFromHome else { return false }
        switch event.keyCode {
        case 125, 126:
            let sections = HomeSection.allCases
            let index = sections.firstIndex(of: home.section) ?? 0
            let next = index + (event.keyCode == 125 ? 1 : -1)
            if sections.indices.contains(next) { home.section = sections[next] }
            return true
        case 36, 76:
            if !event.isARepeat { performHome(home.primaryAction) }
            return true
        default: return false
        }
    }

    func performHome(_ action: HomeAction) {
        guard playback.isHome, playback.workspace == .player, !playback.showsDuplicates,
              !playback.fileOperation, panel == nil, window.attachedSheet == nil, playback.openError == nil,
              !playback.openingFromHome || action == .cancelOpen else { return }
        switch action {
        case .cancelOpen: playback.cancelHomeOpen()
        case .files: chooseFiles()
        case .folder: chooseFolder()
        case .openProject: chooseProject()
        case .newProject: newProject()
        case .browsePresets: playback.requestProject(browsePresets: true)
        case .recover: recoverProject()
        case .template: presentProjectPicker(template: true)
        case .back: playback.dismissHome()
        case .startReview: pickHomeSource(.review)
        case .resumeReview:
            if let folder = home.review?.url { playback.openFromHome(folder, action: .resume) }
        case .duplicates: pickHomeSource(.duplicates)
        case .health: checkVideoHealth()
        case .quickEdit: pickHomeSource(.quickEdit)
        case .project(let url): playback.beginProject(url)
        case .forget(let url): forgetProjects([url])
        case .clearRecent: forgetProjects(nil)
        case .library: showLibrary()
        case .scenes: openSceneCollection()
        case .settings: showSettings()
        }
    }

    private func forgetProjects(_ urls: [URL]?) {
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        do {
            if let urls { for url in urls { try store.removeRecent(url) } }
            else { try store.clearRecent() }
        } catch {
            playback.openError = "Could not update recent projects. " + error.localizedDescription
        }
        home.refreshID = UUID()
    }

    private func pickHomeSource(_ intent: Playback.HomeIntent) {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = intent != .quickEdit
        picker.canChooseFiles = intent == .quickEdit
        switch intent {
        case .quickEdit:
            picker.allowedContentTypes = MediaQueue.videoExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
            picker.prompt = "Edit Video"
        case .duplicates:
            picker.message = "Choose a folder. You can include subfolders before starting the scan."
            picker.prompt = "Choose Folder"
        case .review: picker.prompt = "Start Review"
        case .resume: return
        }
        panel = picker
        picker.beginSheetModal(for: window) { [weak self] response in
            self?.panel = nil
            if response == .OK, let url = picker.url { self?.playback.openFromHome(url, action: intent) }
        }
    }
}
