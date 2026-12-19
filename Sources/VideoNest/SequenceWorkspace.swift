// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceRecents: View {
    let editor: ClipEditor
    @State private var recent = [URL]()
    @State private var drafts = [URL]()
    @State private var draftTitles = [URL: String]()
    var body: some View {
        Group {
            if !drafts.isEmpty {
                Menu("Recover Multitrack Draft") {
                    ForEach(drafts, id: \.self) { url in
                        Button(draftTitles[url] ?? url.lastPathComponent) { editor.recoverSequence(url) }.help(url.path)
                    }
                }
            }
            if !recent.isEmpty {
                Menu("Recent Multitrack Projects") {
                    ForEach(recent, id: \.self) { url in
                        Button(url.lastPathComponent) { editor.recoverSequence(url) }.help(url.path)
                    }
                }
            }
            Text("Save Project now uses ⌘S. Export moved to ⌘E.")
        }.task {
            let store = editor.sequenceStore
            let lists = await Task.detached { ((try? store.recent()) ?? [], (try? store.drafts()) ?? []) }.value
            recent = lists.0
            drafts = lists.1
            for url in lists.1 {
                if Task.isCancelled { return }
                draftTitles[url] = await Task.detached {
                    guard let project = try? store.inspect(url).project else { return "Unreadable · " + url.lastPathComponent }
                    let name = (project.sequences.first { $0.id == project.activeSequenceID } ?? project.sequences.first)?.name ?? "Untitled"
                    let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    return name + " · " + (date?.formatted() ?? "Draft")
                }.value
            }
        }
    }
}

struct SequenceWorkspace: View {
    @ObservedObject var editor: ClipEditor
    @ObservedObject var model: SequenceEditor
    // Only the monitor and the timeline need updates for every decoded frame.
    let player: NLEPlayback
    let close: () -> Void
    @State private var title = ""
    @AppStorage("Studio80.showMedia") private var savedMedia = true
    @AppStorage("Studio80.showInspector") private var savedInspector = true
    @AppStorage("Studio80.swapped") private var swapped = false
    @AppStorage("Studio80.libraryFraction") private var libraryFraction = 0.19
    @AppStorage("Studio80.inspectorFraction") private var inspectorFraction = 0.23
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showMedia = true
    @State private var collect = false
    @State private var tracks = false
    @State private var mixer = false
    @State private var initialized = false
    @State private var desk = StudioDesk.edit
    @State private var assembly = false
    @State private var manager = false
    @State private var namingVersion = false
    @State private var versionTitle = ""
    @State private var outputMode = NLEExportOptions.Mode.render

    private var specialPanel: Bool { desk == .color || desk == .effects || desk == .deliver }
    private func switchDesk(_ item: StudioDesk) {
        player.pause()
        model.viewer.pause()
        desk = item
        model.showLibrary = item == .media
        model.composing = false
        model.mode = item == .cut ? .quick : .precision
        temporarySidebar = nil
        sidebarsHidden = false
        mixer = item == .audio
        showMedia = item == .edit && savedMedia
        model.showInspector = item == .edit && savedInspector
    }
    @State private var syncAudio = false
    @State private var guideMusic = false
    @State private var ducking = false
    @State private var recording = false
    @State private var titles = false
    @State private var grading = false
    @State private var queue = false
    @State private var proxies = false
    @State private var sequenceSettings = false
    @State private var sidebarsHidden = false
    private enum Sidebar { case media, inspector, mixer, closed }
    @State private var sidebarSlots = 2
    @State private var temporarySidebar: Sidebar?

    private var sequence: NLESequence { model.sequence }
    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { area in header(width: area.size.width) }
                .frame(height: 48).background(EditSurfaceStyle.toolbar)
            StudioStrip(desk: model.showLibrary ? .media : desk, choose: switchDesk) {
                player.pause()
                model.viewer.pause()
                assembly = true
            }.disabled(model.busy != nil || editor.openingProject)
            if model.guideVisible {
                StudioGuide(model: model) { action in
                    player.pause()
                    model.viewer.pause()
                    switch action {
                    case .media: model.chooseMedia()
                    case .cut: switchDesk(.cut)
                    case .motion:
                        switchDesk(.edit)
                        panel(.inspector).wrappedValue = true
                        model.motionExpanded = true
                    case .look: switchDesk(.effects)
                    case .color: switchDesk(.color)
                    case .titles: titles = true
                    case .music: guideMusic = true
                    case .mix: ducking = true
                    case .save: model.save(asNew: false)
                    case .export: model.reviewExport()
                    }
                }
                .disabled(model.busy != nil || editor.openingProject)
            }
            if let warning = model.formatWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(EditSurfaceStyle.metadata)
                    .lineLimit(1).help(warning)
            }
            Divider()
            GeometryReader { area in
                let height = timelineExtent(available: area.size.height)
                VStack(spacing: 0) {
                    panels(area.size.width).frame(maxWidth: .infinity, maxHeight: .infinity)
                    if model.mode != .quick || desk == .cut {
                        timelineHandle(height, area.size.height)
                        timeline.frame(height: height)
                    } else if !model.showLibrary {
                        SequenceTimelineTools(model: model, compact: false).frame(height: 38)
                    }
                }
            }
            status
        }.background(EditSurfaceStyle.base).controlSize(.small)
        .sheet(isPresented: $ducking) { StudioDucking(model: model) }
        .sheet(isPresented: $collect) { NLEPortableView(model: model) }
        .sheet(isPresented: $tracks) { SequenceTracksView(model: model) }
        .sheet(isPresented: $guideMusic) { SequenceSyncView(model: model, startWithMusic: true) }
        .sheet(isPresented: $syncAudio) { SequenceSyncView(model: model) }
        .sheet(isPresented: $recording) { SequenceRecordingView(model: model) }
        .sheet(isPresented: $titles) { SequenceTitlesView(model: model) }
        .sheet(isPresented: $grading) { SequenceColorView(model: model) }
        .sheet(isPresented: $queue) { NLEExportQueueView() }
        .sheet(isPresented: $proxies) { SequenceProxyView(model: model) }
        .sheet(isPresented: $sequenceSettings) { SequenceSettingsView(model: model) }
        .sheet(isPresented: $assembly) { SequenceAssemblyView(model: model) }
        .sheet(isPresented: $manager) {
            ProjectManager(store: editor.sequenceStore, current: model.document?.revision.url, editor: editor) { editor.openManaged($0) }
        }
        .alert("Save Project Version", isPresented: $namingVersion) {
            TextField("Version name", text: $versionTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save Version") {
                var snapshot = model.project
                snapshot.playhead = player.position
                snapshot.activeSequenceID = sequence.id
                let store = editor.sequenceStore, name = versionTitle
                Task {
                    do {
                        _ = try await Task.detached { [snapshot] in try store.saveVersion(snapshot, name: name) }.value
                        model.notice = "Version saved in Project Manager."
                    } catch { model.report(error) }
                }
            }.disabled(versionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text("Save a local snapshot of your edits. Media stays in place.") }
        .modifier(EditSystemAppearance())
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let target = model.initialDelivery { outputMode = target }
            let previousMode = model.mode
            switchDesk(model.initialWorkspace ?? .edit)
            if let state = model.studioPanelState {
                showMedia = state.media
                model.showInspector = state.inspector
                sidebarsHidden = state.hidden
                mixer = state.mixer
                if previousMode == .trim && model.selected != nil { model.mode = .trim }
            }
        }
        .onDisappear {
            model.studioPanelState = (showMedia, model.showInspector, sidebarsHidden, mixer)
        }
        .onChange(of: desk) { _, value in model.workspaceChoice = value.rawValue }
        .onChange(of: model.deliveryChoice) { _, _ in
            if let choice = model.initialDelivery, outputMode != choice { outputMode = choice }
        }
        .onChange(of: outputMode) { _, value in model.deliveryChoice = value.rawValue }
        .onChange(of: model.showLibrary) { _, shown in
            if !shown && desk == .media { switchDesk(.edit) }
        }
        .onGeometryChange(for: Int.self) { area in
            area.size.width >= 1_120 ? 2 : area.size.width >= 960 ? 1 : 0
        } action: { count in
            sidebarSlots = count
            temporarySidebar = nil
        }
        .onChange(of: model.mode) { _, value in
            if value != .precision { model.composing = false }
            if value == .quick && desk != .cut { switchDesk(.cut) }
            if value != .quick && desk == .cut {
                desk = .edit
                showMedia = savedMedia
                model.showInspector = savedInspector
            }
        }
        // Entering Focus Trim may also select a clip at a cut in the same
        // transaction. Only a *subsequent* change of selection exits trim.
        .onChange(of: model.mode == .trim ? model.selection : nil) { prior, current in
            defer { model.enterTrimAtEnd = false }
            guard current != nil else { return }
            guard prior == nil, let clip = model.selected else {
                model.mode = .precision
                return
            }
            player.pause()
            model.inPoint = clip.start
            model.outPoint = clip.end
            model.focusStart = !model.enterTrimAtEnd
            player.seek(model.focusStart ? clip.start : max(clip.start, clip.end - model.tick))
        }
        .onChange(of: model.closeRequested) { _, requested in
            guard requested else { return }
            guard model.allowCloseWithDrafts() else { model.closeRequested = false; return }
            if !model.dirty { leave(false) }
        }
        .alert("Close this multitrack project?", isPresented: Binding(
            get: { model.closeRequested && model.dirty && model.audioDrafts.count == 0 }, set: { model.closeRequested = $0 })) {
                Button("Save and Close") {
                    Task { @MainActor in
                        guard editor.sequenceEditor === model, !model.closed else { return }
                        model.save(asNew: false) {
                            if editor.sequenceEditor === model && !model.dirty { leave(false) }
                        }
                    }
                }
                Button("Keep Editing", role: .cancel) {}
                Button("Discard Changes", role: .destructive) { leave(true) }
            } message: { Text("Save your changes or discard them to return. Your original media will remain unchanged.") }
        .alert("Edit", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
        .alert("Name Clip", isPresented: $model.renaming) {
            TextField("Clip name", text: $title)
            Button("Cancel", role: .cancel) { title = "" }
            Button("Rename") {
                model.update { doc, i in
                    for row in doc.sequences[i].tracks.indices where !doc.sequences[i].tracks[row].locked {
                        for index in doc.sequences[i].tracks[row].clips.indices {
                            if model.selection.contains(doc.sequences[i].tracks[row].clips[index].id) {
                                doc.sequences[i].tracks[row].clips[index].name = title
                            }
                        }
                    }
                }
                title = ""
            }
        }
    }

    @State private var timelineHeight: CGFloat?
    @GestureState private var originalHeight: CGFloat?

    private func timelineExtent(available: CGFloat) -> CGFloat {
        let marks = !sequence.marks.isEmpty
        let count = sequence.tracks.count
        let normal = TimelineLayout.height(timelineHeight, available: available, tracks: count, marks: marks)
        guard timelineHeight == nil else { return normal }
        // Reserve room for the film on short displays. The minimum allows
        // 26-point rows, gaps, controls, ruler, pan slider and optional marks.
        let minimum = CGFloat(min(6, count)) * 28 + (marks ? 99 : 80)
        return min(normal, max(145, minimum, available - 286))
    }

    private func timelineHandle(_ height: CGFloat, _ available: CGFloat) -> some View {
        Capsule().fill(.secondary).frame(width: 56, height: 3)
            .frame(maxWidth: .infinity).frame(height: 10).background(.quaternary.opacity(0.35))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($originalHeight) { _, origin, _ in origin = origin ?? height }
                .onChanged { event in
                    timelineHeight = TimelineLayout.height((originalHeight ?? height) - event.translation.height,
                        available: available, tracks: sequence.tracks.count, marks: !sequence.marks.isEmpty)
                })
            .onTapGesture(count: 2) { timelineHeight = nil }
            .onHover { if $0 { NSCursor.resizeUpDown.set() } else { NSCursor.arrow.set() } }
            .help("Drag to resize the timeline. Double-click to reset.")
            .accessibilityLabel("Timeline height")
            .accessibilityValue("\(Int(height)) points")
            .accessibilityAdjustableAction { direction in
                timelineHeight = TimelineLayout.height(height + (direction == .increment ? 44 : -44),
                    available: available, tracks: sequence.tracks.count, marks: !sequence.marks.isEmpty)
            }
    }

    private var timeline: some View {
        NLETimelineView(model: model, manageTracks: { player.pause(); tracks = true },
                        project: model.project, sequence: sequence, player: player,
                        selection: $model.selection, seek: player.seek, edit: model.apply,
                        command: model.command, moveMark: model.moveMark, offline: model.offline,
                        moveClip: model.moveClip, dropSource: model.placeDropped,
                        trackAction: { id, action in
                            model.update { doc, i in try doc.sequences[i].changeTrack(id, action) }
                        },
                        roll: { id, delta in model.useTool(.roll(delta: delta), ids: [id]) },
                        editKey: { clip, result in
                            model.update { doc, i in
                                let edited = try result.get()
                                try TimelineKeys.apply(clip, edited: edited, to: &doc.sequences[i])
                            }
                        },
                        resize: { timelineHeight = $0 },
                        beginDrag: { player.pause() })
            .padding(.horizontal, 12)
    }

    private func leave(_ discard: Bool) { model.shutdown(discard: discard); close() }

    // Narrow windows have a temporary panel choice. The wide layout is never
    // overwritten by an automatic collapse or a narrow-window override.
    private var singleSidebar: Sidebar {
        if let temporarySidebar { return temporarySidebar }
        if desk == .audio && mixer { return .mixer }
        if sidebarSlots == 0 { return .closed }
        if mixer { return .mixer }
        if model.showInspector && model.mode == .precision { return .inspector }
        return showMedia ? .media : .closed
    }

    private var mediaPanel: Bool {
        !model.composing && (sidebarSlots == 2 ? showMedia : singleSidebar == .media)
    }
    private var mixerPanel: Bool {
        sidebarSlots == 2 ? mixer : singleSidebar == .mixer
    }
    private var inspectorPanel: Bool {
        model.mode == .precision && (sidebarSlots == 2 ? model.showInspector && !mixer : singleSidebar == .inspector)
    }
    private var hasSidebar: Bool { mediaPanel || mixerPanel || inspectorPanel || specialPanel }

    // Temporary focus collapses the columns in place, keeping the timeline,
    // panel settings and mixer drafts alive.

    @ViewBuilder private func panels(_ width: CGFloat) -> some View {
        if model.showLibrary {
            SequenceLibraryView(model: model)
        } else {
            let flip = swapped && desk == .edit
            HStack(spacing: 0) {
                sideColumn(media: !flip, left: true, width: width)
                if desk == .cut {
                    StudioCutPair(model: model, player: player, width: width)
                } else {
                    SequenceMonitors(model: model, player: player)
                }
                sideColumn(media: flip, left: false, width: width)
            }.animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: sidebarsHidden)
        }
    }

    @ViewBuilder private func sideColumn(media: Bool, left: Bool, width: CGFloat) -> some View {
        let visible = media ? mediaPanel : (specialPanel || mixerPanel || inspectorPanel)
        let fraction = media ? $libraryFraction : $inspectorFraction
        let minSize: CGFloat = media ? 204 : 280
        let maxFraction = media ? 0.29 : 0.34
        let size = min(max(minSize, width * fraction.wrappedValue), max(minSize, width * maxFraction))
        let fixedWidth = specialPanel ? max(316, width * 0.33) : width * 0.49
        let actualSize = !media && (specialPanel || mixerPanel) ? fixedWidth : size
        if visible {
            let grip = StudioPanelGrip(fraction: fraction, width: width, size: actualSize,
                                       limits: minSize...max(minSize, width * maxFraction), left: left,
                                       label: media ? "Media width" : "Inspector width")
            if !left && !sidebarsHidden {
                if desk == .edit && (media || !mixerPanel) { grip } else { Divider() }
            }
            Group {
                if media {
                    SequenceMediaPanel(model: model, player: player)
                } else if desk == .deliver {
                    StudioDeliveryPanel(model: model, mode: $outputMode) { player.pause(); queue = true }
                } else if specialPanel {
                    SequencePicturePanel(model: model, color: desk == .color).id(desk)
                } else if mixerPanel {
                    SequenceMixer(model: model, player: player, hidden: sidebarsHidden,
                                  close: { panel(.mixer).wrappedValue = false }, sync: { player.pause(); syncAudio = true },
                                  record: { player.pause(); recording = true })
                } else {
                    SequenceInspector(model: model)
                }
            }.background(EditSurfaceStyle.panel).sidebar(width: actualSize, hidden: sidebarsHidden)
            if left && !sidebarsHidden {
                if desk == .edit && (media || !mixerPanel) { grip } else { Divider() }
            }
        }
    }

    private var layoutMenu: some View {
        Menu {
            Toggle("Media", isOn: panel(.media)).disabled(model.composing)
            Toggle("Inspector", isOn: panel(.inspector)).disabled(model.mode != .precision)
            Toggle("Swap Media and Inspector", isOn: $swapped).disabled(desk != .edit)
            Button(sidebarsHidden ? "Exit Focus" : "Focus Viewer", action: toggleSidebars)
            Divider()
            Button("Restore Default Layout") {
                savedMedia = true; savedInspector = true; swapped = false
                libraryFraction = 0.19; inspectorFraction = 0.23
                timelineHeight = nil; sidebarsHidden = false; temporarySidebar = nil
                if desk == .edit { showMedia = true; model.showInspector = true; mixer = false }
            }
        } label: { Label("Layout", systemImage: "rectangle.split.3x1") }
        .menuStyle(.borderlessButton).tint(EditSurfaceStyle.icon).fixedSize().help("Layout and focus")
    }

    private func panel(_ side: Sidebar) -> Binding<Bool> {
        Binding(get: {
            guard !sidebarsHidden else { return false }
            switch side {
            case .media: return mediaPanel
            case .mixer: return mixerPanel
            case .inspector: return inspectorPanel
            case .closed: return false
            }
        }, set: { value in
            if value { sidebarsHidden = false }
            if (value && specialPanel && side != .media) || (desk == .audio && (side == .mixer && !value || side == .inspector && value)) {
                desk = .edit
                mixer = false
            }
            guard sidebarSlots == 2 else {
                temporarySidebar = value ? side : .closed
                return
            }
            switch side {
            case .media: showMedia = value; if desk == .edit { savedMedia = value }
            case .mixer: mixer = value
            case .inspector:
                if value { mixer = false }
                model.showInspector = value
                if desk == .edit { savedInspector = value }
            case .closed: break
            }
        })
    }

    private func toggleSidebars() {
        if hasSidebar { sidebarsHidden.toggle() }
        else { panel(model.composing ? .inspector : .media).wrappedValue = true }
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                let last = editor.otherProjects.isEmpty && editor.timeline == nil
                let home = editor.returnsHome && last
                let back = last ? editor.returnTitle : "Close Project"
                Button(back, systemImage: home ? "house" : "chevron.backward") { model.closeRequested = true }
                    .labelStyle(.iconOnly).disabled(model.busy != nil || editor.openingProject).help(back)
                if width >= 1080 {
                    Image(systemName: "play.rectangle.on.rectangle.fill").foregroundStyle(EditSurfaceStyle.icon)
                    Text("VideoNest").font(EditSurfaceStyle.title)
                }
                projectMenu
                if width >= 1150, let revision = model.document?.revision, !revision.isDraft {
                    let url = revision.url
                    Text(url.deletingPathExtension().lastPathComponent)
                        .font(EditSurfaceStyle.title).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 158, alignment: .leading).help(url.lastPathComponent)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                sequenceMenu.layoutPriority(1)
                ProjectSaveStatus(model: model, editor: editor)
            }
            Spacer(minLength: 0)
            layoutMenu
            panelControls(wide: width >= 1470)
            Button { model.reviewExport() } label: {
                Label("Export", systemImage: "square.and.arrow.up").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 29)
            }.amberPrimary(emphasized: desk != .deliver || model.showLibrary, inset: false)
                .controlSize(.regular).fixedSize()
                .disabled(!model.canReviewExport)
                .sheet(isPresented: $model.exportOptions, onDismiss: {
                    guard let id = model.relinkAfterExportReview else { return }
                    model.relinkAfterExportReview = nil
                    guard !model.closed, let source = model.indexed.sources[id] else { return }
                    model.chooseMedia(replacing: source)
                }) {
                    SequenceDelivery(model: model, initialMode: outputMode) {
                        model.exportOptions = false
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            if !model.closed { queue = true }
                        }
                    }
                }
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(EditSurfaceStyle.command)
    }

    private func panelControls(wide: Bool) -> some View {
        HStack(spacing: 4) {
            Group {
                Toggle("Media", systemImage: "sidebar.left", isOn: panel(.media))
                    .help("Media").disabled(model.composing)
                if model.mode == .precision {
                    Toggle("Dual Viewer", systemImage: "rectangle.split.2x1", isOn: $model.dual)
                        .help("Dual Viewer").disabled(model.composing)
                    Toggle("Composition", systemImage: "crop", isOn: $model.composing).help("Composition")
                }
            }.labelStyle(.iconOnly).toggleStyle(AmberPanelStyle())
            if wide {
                if model.mode == .precision {
                    Toggle("Inspector", isOn: panel(.inspector)).toggleStyle(AmberPanelStyle())
                }
                Toggle("Mixer", isOn: panel(.mixer)).toggleStyle(AmberPanelStyle()).help("Audio Mixer")
            } else {
                Group {
                    if model.mode == .precision {
                        Toggle("Inspector", systemImage: "sidebar.right", isOn: panel(.inspector)).help("Inspector")
                    }
                    Toggle("Audio Mixer", systemImage: "slider.vertical.3", isOn: panel(.mixer)).help("Audio Mixer")
                }.labelStyle(.iconOnly).toggleStyle(AmberPanelStyle())
            }
            let collapsed = sidebarsHidden || !hasSidebar
            let action = collapsed ? "Show Sidebars" : "Hide Sidebars"
            Button(action: toggleSidebars) {
                HStack(spacing: 4) {
                    Image(systemName: collapsed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    if wide { Text(action) }
                }
            }
            .help(action).accessibilityLabel(action)
        }.fixedSize().disabled(model.showLibrary)
    }

    private var sequenceMenu: some View {
        Menu {
            ForEach(model.project.sequences) { seq in
                Button(seq.name) { model.update { doc,_ in doc.activeSequenceID = seq.id } }
            }
            Divider()
            Button("New Sequence") {
                model.update { doc,i in
                    let new = NLESequence(name: "Sequence \(doc.sequences.count+1)", settings: doc.sequences[i].settings,
                                         tracks: doc.sequences[i].tracks.map { NLETrack(name: $0.name, kind: $0.kind) })
                    doc.sequences.append(new)
                    doc.activeSequenceID = new.id
                }
            }
            Button("Duplicate Sequence") { model.copySequence() }
            Button("Sequence Settings…") { player.pause(); sequenceSettings = true }
            Button("Tracks…") { player.pause(); tracks = true }
            if let previous = model.document?.previous {
                Button("Restore Previous Revision") { model.update { doc,_ in doc = previous } }
            }
        } label: {
            HStack(spacing: 4) {
                Text(sequence.name).font(EditSurfaceStyle.title).lineLimit(1).truncationMode(.middle)
                if model.dirty { Text("•").accessibilityLabel("Unsaved changes") }
            }
        }.menuStyle(.borderlessButton).tint(EditSurfaceStyle.text).frame(width: 166)
            .help(sequence.name + (model.dirty ? " · Unsaved changes" : ""))
    }

    private var projectMenu: some View {
        Menu("Project") {
            Toggle("Guided Edit", isOn: $model.guideVisible)
            Button("Append Media…") { model.chooseMedia() }.disabled(model.busy != nil)
            Divider()
            Button("Project Manager…") { player.pause(); model.viewer.pause(); manager = true }
            Button("Save Named Version…") { player.pause(); versionTitle = ""; namingVersion = true }
                .disabled(model.busy != nil || model.document?.revision.isDraft != false)
            Divider()
            Button("Preview Proxies…") { player.pause(); model.viewer.pause(); proxies = true }
            Button("Export Queue…") { player.pause(); queue = true }
            Divider()
            Toggle("Audio Mixer", isOn: panel(.mixer))
            Button("Titles and Subtitles…") { player.pause(); model.viewer.pause(); titles = true }
            Button("Color & Curves…") { player.pause(); model.viewer.pause(); grading = true }
            Button("Sync or Replace Audio…") { player.pause(); syncAudio = true }
            Button("Auto Duck Music…") { player.pause(); model.viewer.pause(); ducking = true }
            Button("Record Voice-over…") { player.pause(); recording = true }
            Divider()
            Toggle("Use Verified Proxies for Preview", isOn: Binding(get: { model.proxyEnabled }, set: {
                model.proxyEnabled = $0
                model.verify(at: player.position)
            }))
            Button("Media Library…") { player.pause(); model.showLibrary = true }
            if model.mode == .precision {
                Toggle("Inspector", isOn: panel(.inspector))
                Toggle("Composition", isOn: $model.composing)
            }
            Button("Collect Project Media…") { player.pause(); collect = true }
            Button("New Project…") { editor.requestProject() }
            Button("Open Another Project…") { editor.chooseProjectTab() }
            Button("New from Template…") { editor.chooseProjectTab(template: true) }
            Button("Save Layout as Template…") { editor.saveLayout() }
            Divider()
            Button("Save Project     ⌘S") { model.save(asNew: false) }
            Button("Save Project As…     ⇧⌘S") { model.save(asNew: true) }
            Divider()
            Button("Export…     ⌘E") { model.reviewExport() }.disabled(!model.canReviewExport)
            Button("Export Multitrack Cuts as OTIO…") { model.saveOTIO() }.disabled(!model.ready)
            Button("Export Video Cuts as EDL…") { model.saveEDL() }.disabled(!model.ready)
            Button("Export as Separate Clips…") { model.export(separate: true) }
                .disabled(!model.canReviewExport)
            Button("Export Options…     ⇧⌘E") { model.reviewExport() }.disabled(!model.canReviewExport)
        }.fixedSize()
    }

    private var status: some View {
        HStack {
            if model.mode == .trim {
                if let clip = model.selected {
                    let delta = model.focusStart ? model.inPoint - clip.start : (model.outPoint ?? clip.end) - clip.end
                    Text("\(model.focusStart ? "In" : "Out") · Δ \(delta / max(1, model.tick)) f · Tab switches edges")
                        .monospacedDigit()
                }
            } else if model.selection.count == 1, let clip = model.selected {
                Text(model.displayName(clip)).lineLimit(1).truncationMode(.middle).help(model.displayName(clip))
                let frames = clip.duration / model.tick
                Text(clip.duration.isMultiple(of: model.tick) ? "\(frames) frames" : EditSurfaceStyle.time(clip.duration))
                    .monospacedDigit().fixedSize()
            } else {
                Text(model.selection.isEmpty ? "Sequence · J K L" : "\(model.selection.count) clips selected")
            }
            SequenceFrameCounter(player: player, tick: model.tick)
            Spacer()
            if let active = model.running {
                ProgressView(value: model.progress).frame(width: 96)
                Button("Cancel Export") { Task { await active.cancel() } }
            } else if let status = model.busy { ProgressView().controlSize(.mini); Text(status) }
            else {
                let detail = [model.notice, model.audioSaveNote].compactMap { $0 }.joined(separator: " · ")
                Text(detail.isEmpty ? "Originals protected · ⌘S Save Project" : detail)
                    .help(detail.isEmpty ? "Save Project" : detail)
            }
        }.font(EditSurfaceStyle.metadata).lineLimit(1).foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(height: 28)
    }
}

private struct SequenceFrameCounter: View {
    @ObservedObject var player: NLEPlayback
    let tick: Int64

    var body: some View {
        Text("Frame \(player.position / tick)").monospacedDigit().fixedSize()
    }
}

private extension View {
    func sidebar(width: CGFloat, hidden: Bool) -> some View {
        frame(width: width).frame(width: hidden ? 0 : width).clipped()
            .disabled(hidden).allowsHitTesting(!hidden).accessibilityHidden(hidden)
    }
}

struct SequenceTimelineTools: View {
    @ObservedObject var model: SequenceEditor
    let compact: Bool
    @FocusState private var matchFocused: Bool
    private var player: NLEPlayback { model.player }
    private var sequence: NLESequence { model.sequence }
    @State private var markText = ""
    @State private var color = "yellow"
    @State private var attached = false
    @State private var showMarks = false


    var body: some View {
        HStack(spacing: 6) {
            Group {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo(redo: false) }
                    .disabled(!model.history.canUndo).help("Undo · ⌘Z")
                Button("Redo", systemImage: "arrow.uturn.forward") { model.undo(redo: true) }
                    .disabled(!model.history.canRedo).help("Redo · ⇧⌘Z")
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
            Divider().frame(height: 16)
            if model.mode == .trim {
                Button(model.focusStart ? "In •" : "Out •") { model.focusStart.toggle() }.help("Switch edge with Tab")
                Button("Earlier", systemImage: "chevron.left") { model.step(-1) }
                    .labelStyle(.iconOnly).help("Move the selected edge one frame earlier")
                Button("Later", systemImage: "chevron.right") { model.step(1) }
                    .labelStyle(.iconOnly).help("Move the selected edge one frame later")
                Button("Trim") {
                    if let clip = model.selected { model.apply(.trim(clip.id, from: model.inPoint, to: model.outPoint ?? clip.end)) }
                }
            } else {
                Button("In") { model.inPoint = player.position; model.outPoint = nil }.help("Mark In · I")
                Button("Out") { model.outPoint = min(sequence.duration, player.position+model.tick) }.help("Mark Out · O")
                Button("Mark") { showMarks = true }.popover(isPresented: $showMarks) { marks }
                Group {
                    Button("Split") { model.command("split") }.disabled(model.selection.isEmpty)
                        .help("Split · S")
                }
                if model.mode == .precision {
                    if compact {
                        Menu("More") {
                            Button("Match Frame     F") { model.matchFrame() }
                                .disabled(model.selection.count != 1 || model.composing)
                            SequenceEditTools(model: model)
                        }.fixedSize().focused($matchFocused)
                    } else {
                        SequenceEditTools(model: model).labelStyle(.iconOnly).fixedSize()
                        Button("Match Frame") { model.matchFrame() }
                            .disabled(model.selection.count != 1 || model.busy != nil || model.composing)
                            .focused($matchFocused)
                            .help("F · Show the selected frame in its original source")
                    }
                }
            }
        }.fixedSize()
            .onChange(of: compact) {
                guard matchFocused else { return }
                Task { @MainActor in
                    await Task.yield()
                    matchFocused = true
                }
            }
    }

    private var marks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ranges").font(.headline)
            TextField("Range name", text: $markText)
            Picker("Color", selection: $color) {
                ForEach(["yellow","blue","green","orange","pink","purple"], id: \.self) { Text($0.capitalized) }
            }
            Toggle("Attach to selected clip", isOn: $attached).disabled(model.selected == nil)
            Button("Add Range") {
                model.update { doc, i in
                    let part = attached ? model.selected : nil
                    let start = model.inPoint, end = model.outPoint ?? min(sequence.duration,player.position+model.tick)
                    guard end > start else { throw SequenceImport.Issue("Set In before Out.") }
                    let offset = part?.start ?? 0
                    doc.sequences[i].marks.append(.init(anchor: part.map { .clip($0.id) } ?? .sequence,
                        start: start-offset, end: end-offset, text: markText.isEmpty ? "Range" : markText, color: color))
                }
                showMarks = false
            }
            Button("Play Sequence Ranges") {
                showMarks = false
                player.play(ranges: model.regions, loop: model.looping)
            }.disabled(model.regions.isEmpty)
        }.padding().frame(width: 260)
    }

}
