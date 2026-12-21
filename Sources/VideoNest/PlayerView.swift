// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit
import Combine
import SwiftUI

struct PlayerView: View {
    @ObservedObject var playback: Playback
    @ObservedObject private var audioTracks: AudioTrackSelection
    @ObservedObject private var subtitles: SubtitlePlayback
    let playerView: AVPlayerView
    @ObservedObject var fullScreenFooter: FullScreenFooter
    let home: GraphiteModel
    let homeAction: (HomeAction) -> Void
    let chooseFiles: () -> Void
    let chooseFolder: () -> Void
    let rotateVideo: (Int) -> Void
    let saveRepairedCopy: () -> Void
    @AppStorage("sidebarPinned") private var pinned = false
    @State private var controlPosition: UnitPoint?
    @State private var dropTargeted = false
    @State private var dropPreview = ""
    @AppStorage(PlayerPreferences.keepBottomBarVisible) private var keepBottomBarVisible = false
    @State private var showTrackOptions = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    init(playback: Playback, playerView: AVPlayerView, fullScreenFooter: FullScreenFooter,
         chooseFiles: @escaping () -> Void, chooseFolder: @escaping () -> Void,
         rotateVideo: @escaping (Int) -> Void,
         saveRepairedCopy: @escaping () -> Void = {},
         home: GraphiteModel = GraphiteModel(), homeAction: @escaping (HomeAction) -> Void = { _ in }) {
        self.home = home
        self.homeAction = homeAction
        self.playback = playback
        audioTracks = playback.audioTracks
        subtitles = playback.subtitles
        self.playerView = playerView
        self.fullScreenFooter = fullScreenFooter
        self.chooseFiles = chooseFiles
        self.chooseFolder = chooseFolder
        self.rotateVideo = rotateVideo
        self.saveRepairedCopy = saveRepairedCopy
    }

    @discardableResult
    func install(in window: NSWindow) -> NSHostingView<PlayerView> {
        // A root NSHostingView can replace AppKit's window limits when the message changes.
        // Keep the window's own content view and let the player follow its bounds.
        if let view = playerView as? ZoomablePlayerView { view.watchBridge.connect(view, to: playback) }
        let host = window.contentView!
        let content = NSHostingView(rootView: self)
        content.sizingOptions = []
        content.frame = host.bounds
        content.autoresizingMask = [.width, .height]
        content.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: content))
        host.addSubview(content)
        window.minSize = NSSize(width: 440, height: 300)
        return content
    }

    private var showingHome: Bool {
        playback.workspace == .player && !playback.showsDuplicates && playback.isHome
    }

    var body: some View {
        // Keep the drop target and sheets mounted. An empty Home has no
        // player to display, but Home over an open queue keeps its live surface.
        ZStack {
            if showingHome, playback.queue == nil, playback.browser.root == nil, playback.phase == .empty {
                Color.black
            } else {
                playerPane
            }
        }
        .allowsHitTesting(!showingHome)
        .accessibilityHidden(showingHome)
        .disabled(showingHome)
        .overlay {
            if showingHome {
                HomePresentation(model: home, playback: playback, targeted: dropTargeted) { action in
                    switch action {
                    case .files: chooseFiles()
                    case .folder: chooseFolder()
                    default: homeAction(action)
                    }
                }
            }
        }
        .disabled(playback.fileOperation)
        .overlay {
            if playback.fileOperation {
                ProgressView("Moving recording…").padding(20).glassEffect()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard playback.workspace == .player else { return false }
            return playback.receiveFiles(urls, droppedIn: playback.isHome ? home.section : nil)
        } isTargeted: { dragging in
            dropTargeted = dragging
            if dragging { dropPreview = HomeDropPlan.dragPreview(in: playback.isHome ? home.section : nil) }
        }
        .overlay {
            if dropTargeted {
                Rectangle().strokeBorder(.black.opacity(0.78), lineWidth: 5)
                    .overlay { Rectangle().strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: 3) }
                    .overlay {
                        Text(dropPreview).font(.headline).multilineTextAlignment(.center)
                            .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }.allowsHitTesting(false)
            }
        }
        .modifier(HomeDropChoice(playback: playback))
        .alert("VideoNest", isPresented: Binding(
            get: { playback.openError != nil },
            set: { if !$0 { playback.openError = nil } }
        )) {
            if playback.undoFailed {
                Button("Discard Undo", role: .destructive) { playback.discardUndo() }
            }
            Button("OK", role: .cancel) { playback.openError = nil }
        } message: {
            Text(playback.openError ?? "")
        }
        .sheet(isPresented: $playback.showsHealth) {
            HealthView(playback: playback)
        }
        .allowsHitTesting(!playback.showsDuplicates)
        .accessibilityHidden(playback.showsDuplicates)
        .overlay {
            if playback.showsDuplicates {
                DuplicateView(playback: playback)
            }
        }
        .allowsHitTesting(playback.workspace == .player)
        .accessibilityHidden(playback.workspace != .player)
        .overlay {
            if playback.workspace != .player {
                workspace.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .modifier(KeptConfirmation(playback: playback))
        .sheet(item: $playback.projectSetup) { setup in
            ProjectSetupView(model: setup).interactiveDismissDisabled()
        }
        .sheet(isPresented: $playback.showsSceneShelf) {
            SceneShelf(playback: playback)
        }
        .sheet(isPresented: $playback.showsExportQueue) { NLEExportQueueView() }
        .sheet(isPresented: $playback.showsLibrary) {
            ArchiveLibraryView { playback.open($0, expandSingle: false) }
        }
        .sheet(isPresented: $playback.showsInspector) {
            FileInspector(playback: playback)
        }
        .onChange(of: pinned, initial: true) { fullScreenFooter.setPinned(pinned) }
        .onChange(of: playback.browser.root) {
            if playback.browser.preview != nil { fullScreenFooter.revealSidebar() }
        }
        .onChange(of: playback.reviewing) {
            if playback.reviewing { fullScreenFooter.revealSidebar() }
        }
        .onChange(of: playback.reviewPassEnded) {
            if playback.reviewPassEnded { fullScreenFooter.revealSidebar() }
        }
        .onChange(of: playback.hasSidebar) { if pinned { fullScreenFooter.setPinned(true) } }
        .onChange(of: keepBottomBarVisible, initial: true) {
            fullScreenFooter.setBottomBarPinned(keepBottomBarVisible)
        }
        .onChange(of: voiceOverEnabled, initial: true) {
            fullScreenFooter.setVoiceOverEnabled(voiceOverEnabled)
        }
        .onChange(of: showTrackOptions) {
            fullScreenFooter.setInteraction(.tracks, active: showTrackOptions)
        }
    }

    @ViewBuilder private var workspace: some View {
        switch playback.workspace {
        case .visual:
            VisualReviewView(playback: playback, close: {
                playback.visualReturnID = nil
                playback.workspace = .player
            }, openVideo: playback.inspectVisual, cleanup: { playback.enterWorkspace(.cleanup) })
        case .cleanup:
            ReviewCleanupView(playback: playback) {
                if !playback.fileOperation { playback.workspace = playback.cleanupOrigin }
            }
        case .editor:
            if let editor = playback.clipEditor {
                ClipEditorView(editor: editor, close: playback.endEditing)
                    .id(ObjectIdentifier(editor))
            }
        case .studio:
            if let camera = playback.studioPlayer {
                StudioView(camera: camera, close: playback.endEditing)
            }
        case .player: EmptyView()
        }
    }

    private var floatingSidebarWidth: CGFloat {
        (fullScreenFooter.isSidebarVisible || playback.queue == nil) && playback.hasSidebar ? ThumbnailList.floatingWidth : 0
    }

    @ViewBuilder private var allowUnplayable: some View {
        if playback.failureChoiceRequired, let file = playback.activeFile, !MediaQueue.isCamera(file) {
            let ticket = playback.reviewGeneration
            Button("Allow file actions on \(file.lastPathComponent)") {
                playback.allowFileAction(file, generation: ticket)
            }.buttonStyle(.bordered).help(file.path)
        }
    }

    private var localPresentation: PresentedFrame? {
        guard playback.needsDisplayReceipt, !playback.externalReview, let url = playback.activeFile else { return nil }
        let ticket = playback.reviewGeneration
        return { [weak playback] window in playback?.acknowledgePicture(url, generation: ticket, external: false, window: window) }
    }

    private var playerPane: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                // Keep one stable NSView for hit testing the shared sidebar and footer.
                PlayerSurface(view: playerView)
                    .opacity(playback.cameraActive ? 0 : 1)
                    .allowsHitTesting(!playback.cameraActive)
                    .accessibilityHidden(playback.cameraActive)
                if let direct = playback.engine.hevc {
                    HEVCView(session: direct, presented: localPresentation)
                        .id(ObjectIdentifier(direct))
                } else if let camera = playback.camera, camera.current != nil {
                    IntegratedCameraView(player: camera, controlsVisible: playback.workspace == .player && fullScreenFooter.isVisible)
                } else {
                switch playback.phase {
                case .empty:
                    if playback.reviewing && playback.reviewPassEnded {
                        reviewCompletion.padding(.leading, floatingSidebarWidth)
                    } else if playback.noMoreMatches {
                        VStack(spacing: 12) {
                            Text("No more matching files").font(.title2)
                            Button("Clear All Filters", action: playback.clearAllFilters)
                        }.padding(.leading, floatingSidebarWidth)
                    } else { emptyState.padding(.leading, floatingSidebarWidth) }
                case .loading:
                    WatchOpeningIndicator().id(playback.reviewGeneration)
                case .converting:
                    VStack(spacing: 14) {
                        ProgressView("Preparing playback…")
                        Button("Cancel", action: playback.cancelPreparation).buttonStyle(.bordered)
                    }.padding(20)
                case .cancelled:
                    VStack(spacing: 12) {
                        Text("Preparation canceled.")
                        allowUnplayable
                        Button("Try Again", action: playback.retryPreparation).buttonStyle(.bordered)
                    }.padding(20)
                case .ready:
                    if playback.preparing {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Preparing full timeline…")
                            Button("Cancel", action: playback.cancelPreparation).buttonStyle(.borderless)
                        }
                        .font(.callout).padding(10).background(.regularMaterial, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, floatingSidebarWidth).padding(12)
                    }
                    if playback.engine.reviewingWithoutAudio {
                        Label("Reviewing Without Audio", systemImage: "speaker.slash")
                            .font(.callout).padding(10).background(.regularMaterial, in: Capsule())
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(12).allowsHitTesting(false)
                    }
                    if let file = playback.queue?.current, MediaQueue.isAudio(file) {
                        Image(systemName: "music.note").font(.system(size: 56))
                            .foregroundStyle(.secondary).accessibilityHidden(true).allowsHitTesting(false)
                    }
                case .failed(let reason):
                    VStack(spacing: 12) {
                        allowUnplayable
                        Image(systemName: "exclamationmark.triangle").font(.title2).accessibilityHidden(true)
                        // Let the message wrap at the available width during window sizing.
                        Text(reason).multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                        if let file = playback.activeFile, !MediaQueue.isCamera(file), !MediaQueue.isAudio(file) {
                            Button("Video Health Check…") {
                                playback.quickReview.cancel()
                                playback.showsHealth = true
                            }.buttonStyle(.bordered)
                        }
                        if playback.engine.canReviewWithoutAudio {
                            Button("Review Without Audio", action: playback.engine.reviewWithoutAudio)
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(12)
                    .padding(.leading, floatingSidebarWidth)
                    .padding(.bottom, 52)
                }
                }
            }
            .overlay(alignment: .topTrailing) {
                if !playback.cameraActive { QuickReviewBadge(controller: playback.quickReview).padding(10) }
            }
            .overlay(alignment: .top) {
                if playback.duplicates.returning && fullScreenFooter.isVisible {
                    Button {
                        playback.quickReview.cancel()
                        playback.showsDuplicates = true
                    } label: {
                        Label("Back to Duplicates", systemImage: "chevron.backward")
                    }.buttonStyle(.glass).padding(.top, 12).padding(.leading, floatingSidebarWidth)
                } else if let hint = playback.reviewHint {
                    Text(hint).font(.callout).multilineTextAlignment(.center).lineLimit(2).truncationMode(.middle)
                        .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.top, 12).padding(.leading, floatingSidebarWidth)
                        .allowsHitTesting(false)
                } else if let message = playback.undoMessage {
                    HStack {
                        Text(message).lineLimit(2).truncationMode(.middle)
                        Button("Undo  ⌘Z", action: playback.undoTrash)
                            .controlSize(.small).fixedSize().help(playback.undoTitle)
                    }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.top, 12).padding(.leading, floatingSidebarWidth)
                } else if fullScreenFooter.isVisible, !fullScreenFooter.isBottomBarVisible,
                          let summary = playback.repairSummary {
                    Button(action: saveRepairedCopy) {
                        Label(summary.recoveryTitle, systemImage: "bandage")
                            .font(.callout.weight(.medium)).padding(9)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Review the repair and save a separate copy. The original stays unchanged.")
                    .accessibilityHint("Review and save a repaired copy")
                    .padding(.top, 12).padding(.leading, floatingSidebarWidth)
                }
            }
            .overlay {
                if playback.workspace == .player && playback.phase == .ready {
                    let transport = PlayerTransport(playback: playback)
                    PlayerControls(transport: transport, playerView: playerView, footer: fullScreenFooter,
                                   sidebarWidth: floatingSidebarWidth, subtitles: subtitles.text,
                                   placement: $controlPosition)
                        .id(transport.identity)
                }
            }
            .environment(\.colorScheme, .dark)
            .clipped()
            .overlay(alignment: .topLeading) {
                if playback.workspace == .player && playback.hasSidebar {
                    let visible = fullScreenFooter.isSidebarVisible || playback.queue == nil
                    GeometryReader { geometry in
                        let bottomClearance: CGFloat = playback.queue == nil ? 0 : 52
                        ThumbnailList(playback: playback,
                                      onInteraction: fullScreenFooter.setSidebarEditing, loadsImages: visible, focusRequest: fullScreenFooter.focusRequest)
                            .frame(height: max(0, geometry.size.height - bottomClearance))
                            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                                fullScreenFooter.sidebarSize = $0
                            }
                            .visualEffect { content, geometry in
                                content.offset(x: visible ? 0 : -geometry.size.width)
                            }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: visible)
                            .allowsHitTesting(visible)
                            .accessibilityHidden(!visible)
                    }
                    .environment(\.colorScheme, .dark)
                    .clipped()
                    // Sliding offscreen alone leaves Search in the keyboard focus loop.
                    .disabled(!visible)
                    .onDisappear { fullScreenFooter.resetSidebar() }
                }
            }
            .overlay(alignment: .bottom) {
                if playback.workspace == .player, let queue = playback.queue {
                    let visible = fullScreenFooter.isBottomBarVisible
                    footer(for: queue)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            fullScreenFooter.overlayHeight = $0
                        }
                        .visualEffect { content, geometry in
                            content.offset(y: visible ? 0 : geometry.size.height)
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: visible)
                        .clipped()
                        .disabled(!visible)
                        .allowsHitTesting(visible)
                        .accessibilityHidden(!visible)
                        .onDisappear { fullScreenFooter.resetBottomBar() }
                }
            }
        }
    }

    private func footer(for queue: MediaQueue) -> some View {
        HStack(spacing: 12) {
            Button(action: playback.presentHome) {
                Label("Home", systemImage: "house").labelStyle(.iconOnly)
            }.disabled(!playback.canPresentHome).help("Home (⇧⌘H)")
            Button(action: chooseFiles) {
                Label("Open…", systemImage: "folder").labelStyle(.iconOnly)
            }.help("Open a file or folder")
            Button(action: fullScreenFooter.toggleSidebar) {
                Image(systemName: fullScreenFooter.isSidebarVisible ? "sidebar.left.fill" : "sidebar.left")
                    .foregroundStyle(fullScreenFooter.isSidebarVisible ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
            }
            .accessibilityLabel(fullScreenFooter.isSidebarVisible ? "Hide Thumbnails" : "Show Thumbnails")
            .help(fullScreenFooter.isSidebarVisible ? "Hide Thumbnails" : "Show Thumbnails")
            if let camera = playback.camera, camera.current != nil {
                Menu { CameraViewMenu(player: camera) } label: {
                    Label("360°", systemImage: "location.north.circle.fill")
                        .foregroundStyle(EditSurfaceStyle.overlayAccent)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("360° View and Bookmarks")
                .help("Change view, add a bookmark or export the current view")
            } else if !playback.cameraActive {
            if audioTracks.options.count > 1 || hasSubtitleOptions || showTrackOptions {
                Button { showTrackOptions.toggle() } label: {
                    Image(systemName: hasSubtitleOptions ? "captions.bubble" : "speaker.wave.2")
                        .foregroundStyle(showTrackOptions ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
                }
                .accessibilityLabel("Audio and Subtitles")
                .help("Choose audio and subtitle tracks")
                .guideOverlay(showTrackOptions ? "player-switch-languages-and-sync-subtitles" : "")
                .popover(isPresented: $showTrackOptions, arrowEdge: .bottom) { trackOptions }
            }
            HStack(spacing: 8) {
                rotationButton("Rotate Counterclockwise 90°", icon: "rotate.left", shortcut: "⇧⌘R", turn: -1)
                rotationButton("Rotate Clockwise 90°", icon: "rotate.right", shortcut: "⌘R", turn: 1)
            }
            .disabled(!playback.hasVideo)
            }
            if let summary = playback.repairSummary {
                Button(action: saveRepairedCopy) {
                    ViewThatFits(in: .horizontal) {
                        Label(summary.recoveryTitle + " · Save Repaired Copy…", systemImage: "bandage")
                        Label("Save Repaired Copy…", systemImage: "bandage")
                        Image(systemName: "bandage").frame(width: 24)
                    }
                    .font(.callout.weight(.medium))
                    .frame(minHeight: 22)
                    .contentShape(Rectangle())
                }
                .layoutPriority(-0.5)
                .accessibilityLabel(summary.recoveryTitle + ". Save Repaired Copy…")
                .help(summary.recoveryTitle + ". Save a separate copy without changing the original.")
            }
            if fullScreenFooter.isFullScreen, playback.activeFile != nil {
                Text(queue.current.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(queue.current.lastPathComponent)
                    .frame(maxWidth: .infinity)
                    .layoutPriority(-1)
            } else {
                Spacer()
            }
            Button { playback.move(-1) } label: { Image(systemName: "chevron.up") }
                .disabled(!playback.canMove(-1))
                .help("Previous File (↑)").accessibilityLabel("Previous File")
            Text("\(playback.visiblePosition.map(String.init) ?? "–") / \(playback.visibleFiles.count)")
                .monospacedDigit().foregroundStyle(.secondary)
                .accessibilityLabel("File \(playback.visiblePosition.map(String.init) ?? "none") of \(playback.visibleFiles.count)")
            Button { playback.move(1) } label: { Image(systemName: "chevron.down") }
                .disabled(!playback.canMove(1))
                .help("Next File (↓)").accessibilityLabel("Next File")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 12).padding(.bottom, 8)
        .environment(\.colorScheme, .dark)
    }

    private func rotationButton(_ title: String, icon: String, shortcut: String, turn: Int) -> some View {
        Button {
            rotateVideo(turn)
        } label: {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .frame(minWidth: 24, minHeight: 22)
                .contentShape(Rectangle())
        }
        .help("\(title) (\(shortcut))")
    }

    private var hasSubtitleOptions: Bool {
        !subtitles.options.isEmpty
    }

    private var trackOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if audioTracks.options.count > 1 {
                Picker("Audio Track", selection: Binding(get: { audioTracks.selection }, set: audioTracks.select)) {
                    Text("Automatic").tag(nil as Int?)
                    ForEach(audioTracks.options) { option in
                        Text(option.title).tag(Optional(option.id))
                    }
                }
            }
            if hasSubtitleOptions {
                Picker("Subtitles", selection: Binding(get: { subtitles.selection }, set: subtitles.select)) {
                    ForEach(subtitles.options) { option in
                        Text(option.title).tag(option.id)
                    }
                }
                Stepper(value: Binding(get: { subtitles.delay }, set: subtitles.setDelay),
                        in: -60...60, step: 0.25) {
                    Text("Delay \(subtitles.delay, format: .number.precision(.fractionLength(2))) s")
                        .monospacedDigit()
                }.disabled(!subtitles.selection.supportsDelay)
                Button("Reset Delay") { subtitles.setDelay(0) }
                    .disabled(subtitles.delay == 0)
            }
        }
        .frame(width: 290).padding(14)
    }

    private var reviewCompletion: some View {
        VStack(spacing: 10) {
            Text(playback.reviewEndTitle).font(.title2.weight(.semibold))
            Text(playback.reviewFolderName).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            if floatingSidebarWidth == 0 || playback.browser.preview != nil {
                ScrollView {
                    ReviewGroups(playback: playback, releaseFocus: {})
                }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 215)
            }
            Button("Done", action: playback.endReview).amberPrimary()
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 240).padding(.horizontal, 12).padding(.bottom, 50)
    }

    @ViewBuilder private var emptyState: some View {
        if playback.browser.root != nil {
            VStack(spacing: 14) {
                Image(systemName: "play.rectangle").font(.system(size: 44, weight: .light)).accessibilityHidden(true)
                Text("Choose a file or subfolder").font(.title2.weight(.semibold))
                Text("Use ⌘↑ to go up one level.").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Home", action: playback.presentHome).buttonStyle(.glass)
                    Button("Open Files…", action: chooseFiles).amberPrimary()
                    Button("Open Folder…", action: chooseFolder).buttonStyle(.glass)
                }
                .padding(.top, 5)
                if playback.canUndoTrash {
                    Button(playback.undoTitle, action: playback.undoTrash)
                        .buttonStyle(.borderless)
                }
            }.padding(24)
        }
    }
}

@MainActor
final class FullScreenFooter: ObservableObject {
    static let edgeWidth: CGFloat = 24
    @Published private(set) var isFullScreen = false
    // Transport activity is independent of the two edge-triggered overlays.
    @Published private(set) var isVisible = true
    @Published private(set) var isBottomBarVisible = false
    @Published private(set) var isSidebarVisible = false
    private let activity = PassthroughSubject<Void, Never>()
    private var inactivity: AnyCancellable?
    enum Interaction { case tracks, position, volume, routes, speed, moving, trackpad, contextMenu }
    private var interactions = Set<Interaction>()
    var transportFrame = CGRect.zero
    private var voiceOverEnabled = false
    var overlayHeight: CGFloat = 0
    private(set) var pointerOverBottomBar = false
    private var bottomBarHide: Task<Void, Never>?
    private var bottomBarPinned = false
    var sidebarSize: CGSize = .zero
    private(set) var pointerOverSidebar = false
    private var sidebarHide: Task<Void, Never>?
    private var sidebarEditing = false
    @Published private(set) var focusRequest = 0
    private var pinned = false

    func focusSearch() {
        sidebarHide?.cancel()
        isSidebarVisible = true
        focusRequest += 1
    }

    func setPinned(_ value: Bool) {
        pinned = value
        if pinned {
            sidebarHide?.cancel()
            isSidebarVisible = true
        } else if !pointerOverSidebar { scheduleSidebarHide() }
    }

    init(mouseButtonDown: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }) {
        inactivity = activity.debounce(for: .seconds(3), scheduler: RunLoop.main).sink { [weak self] in
            if let self, !self.voiceOverEnabled, self.interactions.isEmpty, !mouseButtonDown() {
                self.isVisible = false
            }
        }
    }

    func setFullScreen(_ value: Bool) {
        isFullScreen = value
        show()
    }

    func show() {
        if !isVisible { isVisible = true }
        activity.send()
    }

    func setBottomBarPinned(_ pinned: Bool) {
        bottomBarPinned = pinned
        refreshBottomBar()
    }

    // VoiceOver can move focus without generating pointer or keyboard events.
    func setVoiceOverEnabled(_ enabled: Bool) {
        guard voiceOverEnabled != enabled else { return }
        voiceOverEnabled = enabled
        refreshBottomBar()
        if enabled {
            sidebarHide?.cancel()
            sidebarHide = nil
        } else if isSidebarVisible && !pointerOverSidebar {
            scheduleSidebarHide()
        }
        show()
    }

    func setInteraction(_ interaction: Interaction, active: Bool) {
        if active {
            guard interactions.insert(interaction).inserted else { return }
        } else {
            guard interactions.remove(interaction) != nil else { return }
        }
        if interaction == .tracks { refreshBottomBar() }
        show()
    }

    static func distanceFromBottom(_ point: CGPoint, in bounds: CGRect, flipped: Bool) -> CGFloat? {
        // A flipped view's bottom edge is maxY, excluded by CGRect.contains.
        let distance = flipped ? bounds.maxY - point.y : point.y - bounds.minY
        guard point.x >= bounds.minX, point.x < bounds.maxX,
              distance >= 0, distance < bounds.height else { return nil }
        return distance
    }

    func updateBottomBarPointer(distance: CGFloat?) {
        let isOver: Bool
        if let distance, overlayHeight > 0, !interactions.contains(.moving) {
            isOver = distance < (isBottomBarVisible ? overlayHeight : Self.edgeWidth)
        } else {
            isOver = false
        }
        guard isOver != pointerOverBottomBar else { return }
        pointerOverBottomBar = isOver
        refreshBottomBar()
    }

    private var keepBottomBar: Bool {
        pointerOverBottomBar || bottomBarPinned || voiceOverEnabled || interactions.contains(.tracks)
    }

    private func refreshBottomBar() {
        bottomBarHide?.cancel()
        bottomBarHide = nil
        if keepBottomBar {
            if !isBottomBarVisible { isBottomBarVisible = true }
        } else if isBottomBarVisible {
            bottomBarHide = Self.afterLeavingEdge { [weak self] in self?.isBottomBarVisible = false }
        }
    }

    func resetBottomBar() {
        overlayHeight = 0
        pointerOverBottomBar = false
        bottomBarHide?.cancel()
        bottomBarHide = nil
        isBottomBarVisible = keepBottomBar
    }

    func pointerLeftWindow() {
        updateSidebarPointer(isAtEdge: false, isInsideSidebar: false)
        updateBottomBarPointer(distance: nil)
    }

    func updateSidebarPointer(isAtEdge: Bool, isInsideSidebar: Bool) {
        guard !interactions.contains(.moving) else { return }
        let isOver = isAtEdge || (isSidebarVisible && isInsideSidebar)
        guard isOver != pointerOverSidebar else { return }
        pointerOverSidebar = isOver
        if isOver {
            sidebarHide?.cancel()
            sidebarHide = nil
            isSidebarVisible = true
        } else {
            scheduleSidebarHide()
        }
    }

    func revealSidebar() {
        sidebarHide?.cancel()
        isSidebarVisible = true
        if !pointerOverSidebar { scheduleSidebarHide() }
    }

    func toggleSidebar() {
        sidebarHide?.cancel()
        sidebarHide = nil
        isSidebarVisible.toggle()
        if isSidebarVisible && !pointerOverSidebar { scheduleSidebarHide() }
    }

    func setSidebarEditing(_ editing: Bool) {
        sidebarEditing = editing
        if editing {
            sidebarHide?.cancel()
            sidebarHide = nil
        } else if !pointerOverSidebar, isSidebarVisible {
            scheduleSidebarHide()
        }
    }

    func resetSidebar() {
        sidebarSize = .zero
        sidebarHide?.cancel()
        sidebarHide = nil
        pointerOverSidebar = false
        sidebarEditing = false
        if isSidebarVisible { isSidebarVisible = false }
    }

    private func scheduleSidebarHide() {
        guard !voiceOverEnabled, !sidebarEditing, !pinned else { return }
        sidebarHide?.cancel()
        sidebarHide = Self.afterLeavingEdge { [weak self] in self?.isSidebarVisible = false }
    }

    private static func afterLeavingEdge(_ hide: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task {
            let delay = UserDefaults.standard.integer(forKey: "player.edgeDelayMS")
            do { try await Task.sleep(for: .milliseconds([500, 1000, 2000, 3000].contains(delay) ? delay : 1000)) }
            catch { return }
            guard !Task.isCancelled else { return }
            hide()
        }
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let view: AVPlayerView

    func makeNSView(context: Context) -> AVPlayerView { view }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}
