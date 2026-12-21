// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Combine
import SwiftUI
import CoreGraphics
import CoreAudio

enum DisplayRole: String, Codable, CaseIterable {
    case video = "Clean Video Output"
    case comparison = "Duplicate Comparison"
    case a = "Comparison A"
    case b = "Comparison B"
    case timeline = "Full Screen Timeline"
    case media = "Media"
    case source = "Source"
    case inspector = "Inspector"
    case effects = "Effects"
    case color = "Color & Scopes"
    case mixer = "Audio Mixer"
    case metadata = "File Information"

    var interactive: Bool {
        switch self {
        case .video, .comparison, .a, .b, .metadata: false
        default: true
        }
    }
}

extension NSScreen {
    var vnID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var vnIdentifier: String? {
        guard vnID != 0, let uuid = CGDisplayCreateUUIDFromDisplayID(vnID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

@MainActor private final class DisplayChoice: NSMenuItem {
    let run: () -> Void
    init(_ title: String, _ action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func choose() { run() }
}

@MainActor
final class VideoDisplays: NSObject, ObservableObject, NSMenuDelegate, NSWindowDelegate {
    static let shared = VideoDisplays()
    @Published private(set) var detached: DisplayRole?
    @Published private(set) var screens: [NSScreen] = []
    @Published private(set) var assignments = [CGDirectDisplayID: DisplayRole]()
    private var outputs = [CGDirectDisplayID: NSWindow]()
    private var outputIDs = [CGDirectDisplayID: String]()
    private var configuration = UUID()
    private var observations = Set<AnyCancellable>()
    private weak var main: NSWindow?
    private weak var playback: Playback?
    weak var comparison: DuplicateComparisonPlayer?
    private var badges = [NSWindow]()
    private var removeBadges: Task<Void, Never>?
    private var migrating = false
    private var monitorDevice: AudioDeviceID?
    private var routeObserver: AudioObjectPropertyListenerBlock?
    private var routeAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var defaultDevice: AudioDeviceID? {
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &routeAddress, 0, nil,
                                         &size, &device) == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }

    private func watchAudioChanges() {
        guard routeObserver == nil else { return }
        monitorDevice = defaultDevice
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.routeObserver != nil else { return }
                self.audioRouteChanged(to: self.defaultDevice)
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &routeAddress, .main, changed) == noErr {
            routeObserver = changed
        }
    }

    // Device notifications can be repeated or briefly report no destination.
    // Never auto-resume over speakers when headphones disappear.
    func audioRouteChanged(to device: AudioDeviceID?) {
        guard monitorDevice != device else { return }
        monitorDevice = device
        guard let playback else { return }
        if !outputs.isEmpty {
            pauseForRouteChange("Output changed. " + monitorOutput)
        } else if playback.workspace == .player, !playback.homePresented, !playback.showsDuplicates,
                  !playback.editingVideo, playback.activeFile != nil,
                  playback.phase == .ready || playback.phase == .loading || playback.phase == .converting {
            playback.outputChanged(device == nil ? "Audio output disconnected. Playback paused." :
                "Output changed. Playback paused. " + monitorOutput)
        }
    }

    // A disconnected HDMI sink can disappear from AppKit before the Core Audio
    // notification. Pause synchronously while the active output is still known.
    private func pauseForRouteChange(_ message: String) {
        guard let playback, !outputs.isEmpty else { return }
        if let studio {
            studio.player.pause()
            studio.viewer.pause()
            studio.notice = message
        } else if let editor = playback.clipEditor {
            editor.stop()
            editor.outputPreview?.pause()
            editor.error = message
        } else if playback.showsDuplicates {
            if comparison?.playing == true { comparison?.togglePlayback() }
            playback.duplicates.notice = message
        } else {
            playback.outputChanged(message)
        }
    }

    private func interruptOutputs() {
        pauseForRouteChange("Display changed. Check the audio output before resuming.")
        stop()
    }

    private func matches(_ window: NSWindow, id: CGDirectDisplayID) -> Bool {
        guard let screen = window.screen, screen.vnID == id, id != controlID,
              let expected = outputIDs[id], expected == screen.vnIdentifier,
              CGDisplayIsActive(id) != 0, CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay else { return false }
        return true
    }

    // Recheck the live window even between an AppKit move and its notification.
    func reviewWindow(external: Bool) -> NSWindow? {
        if external {
            guard let id = assignments.first(where: { $0.value == .video })?.key,
                  let window = outputs[id], matches(window, id: id),
                  window.isVisible, window.occlusionState.contains(.visible) else { return nil }
            return window
        }
        guard let main, main.isVisible, main.screen != nil, main.occlusionState.contains(.visible) else { return nil }
        return main
    }

    func stopWatchingAudio() {
        if let routeObserver {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &routeAddress, .main, routeObserver)
            self.routeObserver = nil
        }
    }
    private var editorObserver: AnyCancellable?
    var controlID: CGDirectDisplayID? { main?.screen?.vnID }
    private var studio: SequenceEditor? { playback?.clipEditor?.sequenceEditor }
    private var duplicates: Bool { playback?.showsDuplicates == true }
    private var others: [NSScreen] { screens.filter { $0.vnID != controlID } }
    private var mode: String {
        if duplicates { return "Duplicates" }
        if studio != nil { return "Studio" }
        if playback?.editingVideo == true { return "Edit" }
        return playback?.reviewing == true ? "Review" : "Watch"
    }

    func attach(_ window: NSWindow, to playback: Playback) {
        self.main = window
        self.playback = playback
        watchAudioChanges()
        observeScreens()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.observeScreens() }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)
            .sink { [weak self] event in
                guard let self, !self.migrating, let window = event.object as? NSWindow else { return }
                if window === self.main {
                    self.objectWillChange.send()
                    if let id = self.controlID, self.outputs[id] != nil { self.interruptOutputs() }
                    else if self.playback?.externalReview == false { self.playback?.setExternalReview(false) }
                } else if let id = self.outputs.first(where: { $0.value === window })?.key,
                          !self.matches(window, id: id) { self.interruptOutputs() }
            }.store(in: &observations)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)
            .sink { [weak self] _ in self?.interruptOutputs() }.store(in: &observations)
        playback.$workspace.removeDuplicates().combineLatest(playback.$showsDuplicates.removeDuplicates(), playback.$homePresented.removeDuplicates())
            .dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.stop()
                self.editorObserver = self.playback?.clipEditor?.$sequenceEditor.dropFirst()
                    .receive(on: RunLoop.main).sink { [weak self] _ in self?.stop() }
            }.store(in: &observations)
    }

    private func observeScreens() {
        // AppKit reports the logical desktop. Exclude mirrored sinks even during display negotiation.
        let current = NSScreen.screens.filter { $0.vnID != 0 && CGDisplayMirrorsDisplay($0.vnID) == kCGNullDirectDisplay }
        configuration = UUID()
        screens = current
        guard !outputs.isEmpty else { ensureVisible(); return }
        // A reconfiguration can reassign an ID. Do not trust a moved window on a new sink.
        interruptOutputs()
        ensureVisible()
    }

    private func ensureVisible() {
        guard let main, let fallback = screens.first else { return }
        for window in [main, main.attachedSheet].compactMap({ $0 }) where !window.styleMask.contains(.fullScreen) {
            let top = CGRect(x: window.frame.minX, y: window.frame.maxY - 30, width: window.frame.width, height: 30)
            if !screens.contains(where: { $0.visibleFrame.intersection(top).width > 80 }) {
                window.setFrame(window.constrainFrameRect(window.frame, to: fallback), display: true)
            }
        }
    }

    // Stopping a clean feed is never a layout request. An unrelated panel
    // with an attached sheet must neither veto the stop nor lose its draft.
    func stopVideoOutput() {
        let feeds = assignments.filter { !$0.value.interactive }
        guard !feeds.isEmpty else { return }
        for id in feeds.keys {
            guard let window = outputs.removeValue(forKey: id) else { continue }
            outputIDs[id] = nil
            window.delegate = nil
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        assignments = assignments.filter { $0.value.interactive }
        if playback?.externalReview == true { playback?.setExternalReview(false) }
    }

    func stop() {
        guard !outputs.isEmpty else { return }
        migrating = true
        defer { migrating = false }
        let previous = outputs
        let wasKey = previous.values.contains(where: { $0.isKeyWindow })
        let wasReview = assignments.values.contains(.video) && playback?.workspace == .player
        outputs = [:]
        outputIDs = [:]
        assignments = [:]
        detached = nil
        for window in previous.values {
            window.delegate = nil
            if window.attachedSheet != nil, let fallback = main?.screen {
                // Preserve pending recording and sheet state. Redock when the sheet has closed.
                window.setFrame(window.constrainFrameRect(main?.frame ?? fallback.visibleFrame, to: fallback), display: true)
                window.delegate = self
                deferredWindows.append(window)
                continue
            }
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        if wasReview || playback?.externalReview == true { playback?.setExternalReview(false) }
        if wasKey { main?.makeKey() }
    }
    private var deferredWindows: [NSWindow] = []

    func windowDidEndSheet(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, deferredWindows.contains(window) else { return }
        window.delegate = nil
        window.close()
        deferredWindows.removeAll { $0 === window }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        stop()
        return false
    }

    func ownsPanel(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return outputs.values.contains(window) && window.canBecomeKey
    }

    private var choices: [DisplayRole] {
        if duplicates { return [.comparison, .a, .b] }
        if studio != nil { return [.video, .timeline, .media, .source, .inspector, .effects, .color, .mixer] }
        if playback?.editingVideo == true { return [.video] }
        return [.video, .metadata]
    }

    func apply(_ roles: [CGDirectDisplayID: DisplayRole]) {
        guard let playback, let controlID, roles[controlID] == nil,
              Set(roles.keys).isSubset(of: Set(others.map(\.vnID))),
              Set(roles.values).count == roles.count,
              roles.values.allSatisfy(choices.contains),
              roles.values.filter(\.interactive).count <= 1,
              deferredWindows.isEmpty, outputs.values.allSatisfy({ $0.attachedSheet == nil }) else { return }
        stop()
        migrating = true
        defer { migrating = false }
        let destinations = others
        for screen in destinations where roles[screen.vnID] != nil {
            guard let uuid = screen.vnIdentifier,
                  screens.filter({ $0.vnIdentifier == uuid }).count == 1 else { return }
            outputIDs[screen.vnID] = uuid
        }
        for screen in destinations {
            guard let role = roles[screen.vnID] else { continue }
            let panel = role.interactive
            let rect = panel ? screen.visibleFrame : screen.frame
            let output = NSWindow(contentRect: rect, styleMask: panel ? [.titled,.resizable,.closable] : .borderless,
                                  backing: .buffered, defer: false)
            output.title = "VideoNest · " + role.rawValue
            output.isReleasedWhenClosed = false
            output.tabbingMode = .disallowed
            output.collectionBehavior = [.fullScreenAuxiliary]
            output.backgroundColor = .black
            output.isOpaque = true
            output.hasShadow = panel
            output.isExcludedFromWindowsMenu = !panel
            output.ignoresMouseEvents = !panel
            if !panel { output.level = .floating }
            output.setFrame(rect, display: false)
            output.delegate = self
            outputs[screen.vnID] = output
            // Order a black receiver first. AppKit may constrain or relocate
            // the window during setup, when move notifications are suppressed.
            output.orderFront(nil)
            guard matches(output, id: screen.vnID) else { interruptOutputs(); return }
            let view = DisplayContent(playback: playback, role: role, comparison: comparison)
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            output.contentView = host
            guard matches(output, id: screen.vnID) else { interruptOutputs(); return }
        }
        if !outputs.isEmpty { watchAudioChanges() }
        assignments = roles
        if roles.values.contains(.video), playback.workspace == .player { playback.setExternalReview(true) }
        detached = roles.values.first(where: \.interactive)
    }

    private func setControl(_ screen: NSScreen) {
        guard let main, !main.styleMask.contains(.fullScreen), main.attachedSheet == nil else { return }
        let target = screen.visibleFrame
        let size = CGSize(width: min(target.width, main.frame.width), height: min(target.height, main.frame.height))
        var previous = assignments
        if let old = controlID, let role = previous.removeValue(forKey: screen.vnID) { previous[old] = role }
        stop()
        main.setFrame(NSRect(x: target.midX - size.width / 2, y: target.midY - size.height / 2,
                             width: size.width, height: size.height), display: true)
        main.makeKeyAndOrderFront(nil)
        if screen.vnID == controlID { apply(previous) }
    }

    private var layoutKey: String? {
        let ids = screens.compactMap(\.vnIdentifier)
        guard Set(ids).count == screens.count, let id = main?.screen?.vnIdentifier else { return nil }
        return "VideoNest.Displays.9." + mode + "." + id + "." + ids.sorted().joined(separator: ".")
    }
    private func save() {
        guard let layoutKey else { return }
        var result = [String:String]()
        for screen in others {
            if let key = screen.vnIdentifier, let role = assignments[screen.vnID] { result[key] = role.rawValue }
        }
        UserDefaults.standard.set(result, forKey: layoutKey)
    }

    private func restore() {
        guard let layoutKey, let saved = UserDefaults.standard.dictionary(forKey: layoutKey) as? [String:String] else { return }
        var result = [CGDirectDisplayID: DisplayRole]()
        for screen in others {
            if let id = screen.vnIdentifier, let name = saved[id], let role = DisplayRole(rawValue: name) { result[screen.vnID] = role }
        }
        guard result.count == saved.count else { return }
        apply(result)
    }

    static let badgeDurationKey = "displayIdentifySeconds"
    static var badgeDuration: Int {
        let duration = UserDefaults.standard.integer(forKey: badgeDurationKey)
        return [2, 5, 10].contains(duration) ? duration : 2
    }

    func identify() {
        removeBadges?.cancel()
        badges.forEach { $0.orderOut(nil) }
        badges = screens.enumerated().map { index, screen in
            let rect = CGRect(x: screen.frame.midX - 60, y: screen.frame.midY - 60, width: 120, height: 120)
            let badge = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            badge.isReleasedWhenClosed = false
            badge.backgroundColor = .black.withAlphaComponent(0.85)
            badge.level = .popUpMenu
            badge.ignoresMouseEvents = true
            badge.contentView = NSHostingView(rootView: Text(String(index+1)).font(.system(size: 72, weight: .bold)).foregroundStyle(.white))
            badge.orderFront(nil)
            return badge
        }
        let duration = Self.badgeDuration
        removeBadges = Task {
            try? await Task.sleep(for: .seconds(duration))
            if Task.isCancelled { return }
            badges.forEach { $0.orderOut(nil) }
            badges.removeAll()
        }
    }

    /// Read the actual device without changing system routing or master layout.
    private var monitorOutput: String { "Audio · " + systemOutputDescription }
    var systemOutputDescription: String {
        let missing = "No active system output"
        guard let device = defaultDevice else { return missing }
        var address = routeAddress
        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let name else { return missing }
        let title = name.takeRetainedValue() as String
        address.mSelector = kAudioDevicePropertyStreamConfiguration
        address.mScope = kAudioDevicePropertyScopeOutput
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return title }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, memory) == noErr else { return title }
        let streams = UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
        let count = streams.reduce(0) { $0 + Int($1.mNumberChannels) }
        return "\(title) · \(count) device channels"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let available = duplicates || playback?.editingVideo == true || (playback?.isHome == false && playback?.workspace == .player)
        let active = available && !others.isEmpty
        let pair = others.prefix(2).map(\.vnID)
        let mainRole: DisplayRole = duplicates ? .comparison : .video

        let menuConfiguration = configuration
        func add(_ title: String, to target: NSMenu, enabled: Bool = true, checked: Bool = false,
                 _ action: @escaping () -> Void) {
            let item = DisplayChoice(title) {
                guard self.configuration == menuConfiguration else { return }
                action()
            }
            item.state = checked ? .on : .off
            item.isEnabled = enabled
            target.addItem(item)
        }

        for (index, screen) in screens.enumerated() {
            let id = screen.vnID
            let role = controlID == id ? "Controls" : assignments[id]?.rawValue ?? "Available"
            let item = NSMenuItem(title: "\(index+1)   \(screen.localizedName)   ·   \(role)", action: nil, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "display", accessibilityDescription: role)
            item.isEnabled = false
            menu.addItem(item)
        }
        add(monitorOutput, to: menu, enabled: false) {}
        menu.addItem(.separator())
        add("Single Display", to: menu, checked: assignments.isEmpty) { self.stop() }
        add("Dual Display · " + mainRole.rawValue, to: menu, enabled: active, checked: assignments.count == 1) {
            if let id = pair.first { self.apply([id: mainRole]) }
        }
        let tripleAllowed = duplicates || studio != nil || choices.contains(.metadata)
        if tripleAllowed {
            add(pair.count == 2 ? "Triple Display" : "Triple Display · needs three displays", to: menu,
                enabled: available && pair.count == 2, checked: assignments.count == 2) {
                guard pair.count == 2 else { return }
                self.apply(self.duplicates ? [pair[0]: .a, pair[1]: .b] :
                            [pair[0]: .video, pair[1]: self.studio == nil ? .metadata : .inspector])
            }
        }
        if !active { add(others.isEmpty ? "Connect an extended display" : "Open media or a project", to: menu, enabled: false) {} }
        if active, let id = pair.first {
            for role in choices where role != mainRole {
                add(role.rawValue, to: menu, checked: assignments[id] == role) { self.apply([id: role]) }
            }
        }
        menu.addItem(.separator())
        let config = NSMenu()
        config.autoenablesItems = false
        let parent = NSMenuItem(title: "Configure Displays", action: nil, keyEquivalent: "")
        parent.submenu = config
        menu.addItem(parent)
        add("Identify Displays", to: config) { self.identify() }
        if pair.count == 2 && assignments.count == 2 {
            add("Swap Output Displays", to: config) {
                guard let first = self.assignments[pair[0]], let second = self.assignments[pair[1]] else { return }
                self.apply([pair[0]: second, pair[1]: first])
            }
        }
        for (index, screen) in screens.enumerated() {
            let id = screen.vnID
            let label = "\(index+1) · \(screen.localizedName)"
            let details = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.autoenablesItems = false
            config.addItem(details)
            details.submenu = sub
            let gamut = screen.colorSpace?.localizedName ?? "System color"
            let range = screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 ? "EDR capable" : "SDR"
            add("\(Int(screen.frame.width)) × \(Int(screen.frame.height)) pt · \(gamut) · \(range)", to: sub, enabled: false) {}
            add("Move Controls Here", to: sub, enabled: main?.styleMask.contains(.fullScreen) == false, checked: id == controlID) {
                self.setControl(screen)
            }
            if id == controlID || !available { continue }
            for role in choices {
                add(role.rawValue, to: sub, checked: assignments[id] == role) {
                    var next = self.assignments.filter { $0.value != role && !(role.interactive && $0.value.interactive) }
                    if next[id] == nil && next.count == 2 { next.removeAll() }
                    next[id] = role
                    self.apply(next)
                }
            }
            add("Disconnect Role", to: sub, enabled: assignments[id] != nil) {
                self.apply(self.assignments.filter { $0.key != id })
            }
        }
        add("Save Display Layout", to: menu, enabled: active && layoutKey != nil) { self.save() }
        add("Restore Saved Layout", to: menu, enabled: active && layoutKey.flatMap { UserDefaults.standard.object(forKey: $0) } != nil) { self.restore() }
        add("Restore Default Layout", to: menu) {
            if let key = self.layoutKey { UserDefaults.standard.removeObject(forKey: key) }
            self.stop()
        }
        add("Bring All Windows Back", to: menu) { self.stop(); self.ensureVisible() }
        add("Stop Video Output", to: menu, enabled: assignments.values.contains(where: { !$0.interactive })) {
            self.stopVideoOutput()
        }
    }
}

struct DisplayPicker: View {
    let compact: Bool
    var body: some View {
        Button {
            let menu = NSMenu(title: "Displays")
            menu.delegate = VideoDisplays.shared
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } label: {
            if compact { Image(systemName: "display.2") }
            else { Label("Displays", systemImage: "display.2") }
        }
        .buttonStyle(.plain).foregroundStyle(EditSurfaceStyle.icon)
        .accessibilityLabel("Displays").help("Displays").fixedSize()
    }
}
