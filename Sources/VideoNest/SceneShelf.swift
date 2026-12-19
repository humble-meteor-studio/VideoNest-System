// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI

/// The sheet owns its preview. Browsing the collection never seeks, opens
/// or reorders the archive currently displayed underneath it.
struct SceneShelf: View {
    @ObservedObject var playback: Playback
    @State private var adding = false
    @State private var selection: UUID?
    @State private var problem: String?
    @State private var preparing: Task<Void, Never>?
    @State private var discard: UUID?
    @State private var undo: [SceneCollection] = []
    @State private var redo: [SceneCollection] = []
    @State private var preview: NLEProject?
    @State private var missing: [SceneCollection.Item] = []
    @State private var pendingAction = Transfer.preview
    private enum Transfer { case preview, edit, project }
    @State private var edited = false
    @State private var refresh = 0
    @State private var editRevision = 0
    @FocusState private var stripFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var collection: SceneCollection { playback.sceneCollection }
    private var index: Int? { collection.scenes.firstIndex { $0.id == selection } }

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 720)
        let height = min(656, max(536, screen.height - 70))
        let width = min(940, max(744, screen.width - 64))
        let short = collection.scenes.count <= 3
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if adding || !collection.scenes.isEmpty {
                    Image(systemName: "rectangle.on.rectangle").accessibilityHidden(true)
                }
                Text("Scene Collection").font(EditSurfaceStyle.title)
                Spacer()
                if !collection.scenes.isEmpty {
                    Text(collection.summary)
                    Divider().frame(height: 14)
                    Label(VisualTimeline.time(collection.duration, precise: true), systemImage: "clock")
                        .monospacedDigit().help("Combined duration of the selected intervals.")
                }
            }
            .padding(.horizontal, 16).frame(height: 44)
            Divider()
            inspector
                .padding(16)
                .background(EditSurfaceStyle.base)
                .disabled(preparing != nil)
            if !collection.scenes.isEmpty {
                Divider()
                sceneStrip(width: short ? (width - 56) / 3 : (width - 68) / 4,
                           height: min(short ? 144 : 120, max(80, (height - 390) * 0.54)))
                    .disabled(preparing != nil || adding || edited)
            }
            Divider()
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(EditSurfaceStyle.metadata).lineLimit(2).truncationMode(.middle)
                    .padding(.horizontal, 16).padding(.top, 8).help(problem)
            }
            footer
        }
        .font(EditSurfaceStyle.command)
        .frame(width: width, height: height)
        .background(EditSurfaceStyle.panel)
        .modifier(EditSystemAppearance())
        .sheet(item: $preview) { project in SceneScreening(project: project) }
        .alert("Missing or changed videos", isPresented: Binding(
            get: { !missing.isEmpty }, set: { if !$0 { missing = [] } }
        ), presenting: missing) { items in
            if let item = items.first(where: { $0.fingerprint != nil }) {
                Button("Relink \(item.name)…") { DispatchQueue.main.async { relink(item) } }
            }
            if let remaining = try? collection.skipping(Set(items.map(\.id))) {
                Button("Skip \(items.count) · Use \(remaining.summary)") { transfer(pendingAction, from: remaining) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { items in
            Text(items.prefix(4).map { $0.name + " · " + $0.url.path }.joined(separator: "\n")
                 + "\nSkipping affects this request only. Saved intervals and Keep stay unchanged.")
        }
        .onAppear {
            adding = playback.sceneInput != nil
            selection = collection.selected ?? collection.scenes.first?.id
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh += 1
        }
        .onDisappear { preparing?.cancel() }
        .interactiveDismissDisabled(edited || preparing != nil)
        .alert("Remove this scene from the collection?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }), presenting: discard) { id in
            Button("Remove Scene", role: .destructive) { change { $0.selected = id; try $0.remove(id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The original video will remain in place.") }
    }

    @ViewBuilder private var inspector: some View {
        if adding, let input = playback.sceneInput {
            SceneInspector(url: input.url, seconds: input.seconds, stop: playback.sceneEnd,
                           item: nil, number: nil, refresh: refresh, edited: $edited, save: save) {
                adding = false
                edited = false
                problem = nil
            }.id(input.url)
        } else if let index {
            let item = collection.scenes[index]
            SceneInspector(url: item.url, seconds: item.start, stop: item.end, item: item,
                           number: index + 1, refresh: refresh, edited: $edited, save: save, cancel: nil).id(item.id).id(editRevision)
        } else {
            ContentUnavailableView {
                Label("No saved scenes", systemImage: "rectangle.on.rectangle")
            } description: {
                Text("Choose Add to Edit in Player, Visual Review or Storyboard to save a scene.")
            } actions: {
                if playback.workspace == .player, playback.canEditVideo, !playback.cameraActive,
                   let url = playback.activeFile {
                    Button("Add Current Video", systemImage: "plus") {
                        playback.sceneInput = (url, max(0, PlayerTransport(playback: playback).currentTime))
                        playback.sceneEnd = nil
                        adding = true
                    }.amberPrimary()
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Close") { playback.showsSceneShelf = false }.keyboardShortcut(.cancelAction)
                .disabled(preparing != nil || edited)
            if playback.workspace == .player, !adding, let last = collection.lastSource,
               collection.scenes.last(where: { $0.url == last })?.available == true {
                Button("Resume Source", systemImage: "play.rectangle") { playback.resumeSceneSource() }
                    .disabled(edited || preparing != nil)
                    .help(last.lastPathComponent + "  " + VisualTimeline.time(collection.lastSeconds ?? 0, precise: true))
            }
            Spacer()
            if let preparing {
                ProgressView().controlSize(.small)
                Text("Checking sources…")
                Button("Cancel") { preparing.cancel() }
            } else if !collection.scenes.isEmpty {
                Group {
                    Button("Play All", systemImage: "play.fill") { transfer(.preview) }
                    Button("Open in Edit") { transfer(.edit) }
                    Button("Create Project…") { transfer(.project) }.amberPrimary()
                        .help("Use these named intervals in order, preserving overlaps and Keep ratings.")
                }.disabled(adding || edited)
            }
        }.padding(.horizontal, 16).frame(height: 52)
    }

    private func sceneStrip(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("Scene order").font(EditSurfaceStyle.command)
                Button("Undo", systemImage: "arrow.uturn.backward") { restore(forward: false) }
                    .keyboardShortcut("z").disabled(undo.isEmpty)
                Button("Redo", systemImage: "arrow.uturn.forward") { restore(forward: true) }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(redo.isEmpty)
                Spacer()
                Button("Move Earlier", systemImage: "arrow.left") { move(-1) }.disabled((index ?? 0) <= 0)
                Button("Move Later", systemImage: "arrow.right") { move(1) }
                    .disabled((index ?? collection.scenes.count) >= collection.scenes.count - 1)
                Divider().frame(height: 16)
                Button("Remove Scene", systemImage: "minus.circle") { discard = selection }
            }.controlSize(.small).padding(.horizontal, 16)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(collection.scenes.enumerated(), id: \.element.id) { i, scene in
                            SceneCard(item: scene, number: i + 1, width: width, height: height, refresh: refresh,
                                      selected: !adding && selection == scene.id) {
                                choose(i)
                            }.id(scene.id)
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 4)
                }
                .frame(height: height + 58)
                .focusable().focused($stripFocused)
                .accessibilityLabel("Scenes in timeline order")
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                    guard key.modifiers.intersection([.control, .command, .option, .shift]).isEmpty, let index else { return .ignored }
                    choose(index + (key.key == .leftArrow ? -1 : 1))
                    return .handled
                }
                .onChange(of: selection, initial: true) { if let selection { reader.scrollTo(selection) } }
                .onChange(of: index) { if let selection { reader.scrollTo(selection) } }
            }
        }.padding(.vertical, 8)
    }

    private func choose(_ index: Int) {
        guard collection.scenes.indices.contains(index), !adding, !edited, preparing == nil else { return }
        selection = collection.scenes[index].id
        stripFocused = true
        problem = nil
    }

    private func restore(forward: Bool) {
        guard let value = forward ? redo.last : undo.last else { return }
        let current = collection
        change(record: false) { try $0.restore(value) }
        guard problem == nil else { return }
        if forward { undo.append(current); redo.removeLast() }
        else { redo.append(current); undo.removeLast() }
    }

    private func change(record: Bool = true, _ apply: (inout SceneCollection) throws -> Void) {
        do {
            var next = collection
            try apply(&next)
            try next.save(directory: ReviewStore.storageDirectory)
            if record {
                undo.append(collection)
                if undo.count > 40 { undo.removeFirst() }
                redo.removeAll()
            }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                playback.sceneCollection = next
                selection = next.selected ?? next.scenes.first?.id
            }
            edited = false
            adding = false
            editRevision += 1
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func move(_ step: Int) {
        guard let index, let selection else { return }
        change { try $0.move(selection, to: index + step); $0.selected = selection }
    }

    private func save(_ source: VisualSource, _ name: String, _ range: ReviewRange) {
        guard source.ordinaryMovie, preparing == nil else { problem = "The original changed. Reopen it before saving."; return }
        preparing = Task {
            defer { preparing = nil }
            do {
                let hash = try await Self.fingerprint(source.url)
                try Task.checkCancellation()
                guard source.ordinaryMovie else { throw NLEImport.Failure.changed }
                change { next in
                    try next.setRange(range, url: source.url, name: name, fingerprint: hash)
                    if adding, let input = playback.sceneInput {
                        next.lastSource = input.url
                        next.lastSeconds = input.seconds
                    }
                }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    @concurrent private static func fingerprint(_ url: URL) async throws -> String {
        try NLEMedia.fingerprint(url)
    }

    private func relink(_ item: SceneCollection.Item) {
        let picker = NSOpenPanel()
        picker.prompt = "Verify Original"
        picker.message = "Locate the original for \(item.name) · \(item.url.path)"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        preparing = Task {
            defer { preparing = nil }
            do {
                let next = try await collection.relink(item.id, to: url)
                try Task.checkCancellation()
                change { $0 = next }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    @concurrent private static func missingItems(in selection: SceneCollection) async -> [SceneCollection.Item] {
        selection.scenes.filter { !Task.isCancelled && !$0.available }
    }

    private func transfer(_ action: Transfer, from source: SceneCollection? = nil) {
        let snapshot = source ?? collection
        problem = nil
        preparing = Task {
            defer { preparing = nil }
            do {
                let absent = await Self.missingItems(in: snapshot)
                try Task.checkCancellation()
                if !absent.isEmpty {
                    pendingAction = action
                    missing = absent
                    return
                }
                if action == .project {
                    playback.showsSceneShelf = false
                    DispatchQueue.main.async { playback.requestProject(scenes: snapshot) }
                    return
                }
                let project = try await snapshot.makeProject()
                try Task.checkCancellation()
                if action == .preview { preview = project }
                else { playback.openCollectedProject(project) }
            } catch is CancellationError {} catch {
                refresh += 1
                problem = error.localizedDescription
            }
        }
    }
}

/// Review plays the same linked A/V graph that Studio receives, without
/// installing an editor or seeking the underlying archive player.
private struct SceneScreening: View {
    let project: NLEProject
    @StateObject private var player = NLEPlayback()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let sequence = project.sequences[0]
        let step = max(1, sequence.settings.frameDuration ?? 1)
        let clip = sequence.tracks[0].clips.first { $0.start <= player.position && player.position < $0.end }
        VStack(spacing: 12) {
            HStack {
                Text(clip?.name ?? sequence.name).font(.headline).lineLimit(1)
                Spacer()
                Text(EditSurfaceStyle.time(player.position) + " / " + EditSurfaceStyle.time(sequence.duration))
                    .font(EditSurfaceStyle.clock)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ZStack {
                Color.black
                if let frame = player.frame { Image(decorative: frame, scale: 1).resizable().scaledToFit() }
                if let error = player.error { Text(error).padding().background(.black.opacity(0.8)) }
            }
            HStack {
                Button(player.playing ? "Pause" : "Play") {
                    if player.playing { player.pause() } else { player.play() }
                }.keyboardShortcut(.space, modifiers: [])
                Button("Previous", systemImage: "backward.frame.fill") { player.seek(player.position - step) }
                    .labelStyle(.iconOnly)
                Slider(value: Binding(get: { Double(player.position) }, set: { player.seek(Int64($0)) }),
                       in: 0...Double(sequence.duration - 1)).tint(EditSurfaceStyle.overlayAccent).accessibilityLabel("Sequence position")
                Button("Next", systemImage: "forward.frame.fill") { player.seek(player.position + step) }
                    .labelStyle(.iconOnly)
            }
        }
        .padding(16).frame(width: 710, height: 480).environment(\.colorScheme, .dark)
        .onAppear { player.load(project, sequenceID: sequence.id, at: 0); player.play() }
        .onDisappear { player.shutdown() }
    }
}

/// Cards own only visible frames. Reordering keeps their identity, while a
/// changed range or a return to the app invalidates the displayed sample.
private struct SceneCard: View {
    let item: SceneCollection.Item
    let number: Int
    let width: CGFloat
    let height: CGFloat
    let refresh: Int
    let selected: Bool
    let select: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var visible = false
    @State private var image: CGImage?
    @State private var available: Bool?

    private struct Request: Equatable {
        let item: SceneCollection.Item
        let refresh: Int
    }

    private var duration: String { VisualTimeline.time(item.duration, precise: true) }
    private var status: String {
        switch available {
        case nil: "Checking source…"
        case true: item.url.lastPathComponent
        case false: "Missing or changed"
        }
    }

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 4) {
                EditSurfaceStyle.monitor
                    .frame(height: height)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                        } else {
                            Image(systemName: available == false ? "exclamationmark.triangle" : "film")
                                .font(.title2).foregroundStyle(.white)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) {
                            if selected { Image(systemName: "checkmark").fontWeight(.bold) }
                            Text(String(format: "%02d", number))
                        }.modifier(Plate(opaque: opaque || contrast == .increased))
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text(duration).modifier(Plate(opaque: opaque || contrast == .increased))
                    }
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(EditSurfaceStyle.ink, lineWidth: 2)
                            RoundedRectangle(cornerRadius: 9).stroke(EditSurfaceStyle.accent, lineWidth: contrast == .increased ? 4 : 3)
                        }
                    }.padding(.bottom, 4)
                Text(item.name).font(selected ? EditSurfaceStyle.command.bold() : EditSurfaceStyle.command)
                Label(status, systemImage: available == false ? "exclamationmark.triangle.fill" :
                      available == true ? "film" : "clock")
                    .font(EditSurfaceStyle.metadata)
                    .foregroundStyle(available == false ? .primary : .secondary)
            }
            .lineLimit(1).truncationMode(.middle).frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scene \(number), \(item.name), \(duration), \(item.url.lastPathComponent)")
        .accessibilityValue(available == true ? "Source available" : status)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(item.name)\n\(item.url.path)\n\(VisualTimeline.time(item.start, precise: true)) – \(VisualTimeline.time(item.end, precise: true))")
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: visible ? Request(item: item, refresh: refresh) : nil, priority: .utility) {
            image = nil
            available = nil
            guard visible else { return }
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            let frame = await item.thumbnail()
            guard !Task.isCancelled, visible else { return }
            let current = item.available
            available = current
            if current { image = frame }
        }
        .onDisappear { image = nil }
    }

    private struct Plate: ViewModifier {
        let opaque: Bool
        func body(content: Content) -> some View {
            content.font(EditSurfaceStyle.clock).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(opaque ? 1 : 0.78), in: .rect(cornerRadius: 4))
                .padding(6)
        }
    }
}

private struct SceneInspector: View {
    let url: URL
    let seconds: Double
    let stop: Double?
    let item: SceneCollection.Item?
    let number: Int?
    let refresh: Int
    @Binding var edited: Bool
    let save: (VisualSource, String, ReviewRange) -> Void
    let cancel: (() -> Void)?

    @Environment(\.isEnabled) private var enabled
    @State private var title = ""
    @State private var start: Double = 0
    @State private var end: Double = 0
    @State private var duration: Double = 0
    @State private var source: VisualSource?
    @State private var marks: [VisualBookmark] = []
    @State private var frames: SceneFrames?
    @State private var preview = AVPlayer()
    @State private var error: String?
    @State private var muted = true
    @State private var showsInFrame = true

    private var range: ReviewRange? {
        guard let frames, start >= 0, start < end, end <= duration else { return nil }
        return try? frames.range(first: frames.index(at: start), last: frames.index(at: end, before: true),
                                 id: item?.id ?? UUID())
    }
    private var valid: Bool {
        error == nil && range != nil &&
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 8) {
                ZStack {
                    EditSurfaceStyle.monitor
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.white).padding(16)
                    } else if source != nil, let current = preview.currentItem {
                        if showsInFrame {
                            EditStill(item: current, seconds: start, exact: true).colorScheme(.dark)
                        } else {
                            SceneMonitor(player: preview)
                        }
                    } else {
                        ProgressView("Opening source…").colorScheme(.dark)
                    }
                }.clipShape(.rect(cornerRadius: 8))
                HStack(spacing: 8) {
                    Button("Preview", systemImage: "play.fill") { cue(start, play: true) }.disabled(!valid)
                    Button("Pause", systemImage: "pause.fill") { preview.pause() }.labelStyle(.iconOnly)
                    Button(muted ? "Unmute" : "Mute", systemImage: muted ? "speaker.slash" : "speaker.wave.2") {
                        muted.toggle()
                        preview.isMuted = muted
                    }.labelStyle(.iconOnly)
                    Spacer()
                    let selectedDuration = range.map { ($0.outTime - $0.inTime).seconds } ?? item?.duration ?? 0
                    let duration = VisualTimeline.time(selectedDuration, precise: true)
                    Text(duration).font(EditSurfaceStyle.clock).accessibilityLabel("Scene duration, \(duration)")
                }.disabled(source == nil || error != nil)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(number.map { String(format: "Scene %02d", $0) } ?? "New Scene")
                        .font(EditSurfaceStyle.title)
                    Spacer()
                    if let cancel { Button("Cancel Add", action: cancel) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    if source != nil {
                        TextField("Scene name", text: $title).textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Scene name")
                    } else if let item {
                        Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                    }
                    Text(url.path).truncationMode(.middle).font(EditSurfaceStyle.metadata)
                        .foregroundStyle(.secondary).lineLimit(1).help(url.path)
                }
                if let source {
                    boundaries
                    Spacer(minLength: 0)
                    HStack {
                        Menu(edited ? "Bookmark" : "From Bookmark") {
                            ForEach(marks) { mark in
                                Button(VisualTimeline.time(mark.time, precise: true) + "  " + mark.name) {
                                    title = mark.name
                                    start = mark.time
                                    end = marks.first(where: { $0.time > mark.time })?.time ?? duration
                                }
                            }
                        }.disabled(marks.isEmpty).fixedSize().controlSize(.small)
                        Spacer(minLength: 0)
                        if edited { Button("Revert") { reset() } }
                        Button(item == nil ? "Add Scene" : "Save Changes") {
                            if let range { save(source, title, range) }
                        }
                            .amberPrimary().disabled(!valid || (item != nil && !edited))
                    }
                } else {
                    if let item {
                        Text(VisualTimeline.time(item.start, precise: true) + " – " +
                             VisualTimeline.time(item.end, precise: true)).font(EditSurfaceStyle.clock)
                    }
                    Spacer()
                }
            }.frame(width: 304)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: refresh) {
            if let source {
                if !source.ordinaryMovie || item?.available == false {
                    preview.pause()
                    error = "This original is missing or has changed."
                } else if error != nil {
                    error = nil
                    cue(start)
                }
            } else {
                error = nil
                await load()
            }
        }
        .onChange(of: enabled) { if !enabled { preview.pause() } }
        .onChange(of: start) { cue(start); checkEdit() }
        .onChange(of: end) { old, _ in
            let last = frames.map { $0.times[$0.index(at: end, before: true)].seconds } ?? start
            cue(old == 0 ? start : max(start, last))
            checkEdit()
        }
        .onChange(of: title) { checkEdit() }
        .onDisappear { preview.pause(); preview.replaceCurrentItem(with: nil) }
    }

    private var boundaries: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
            boundary("In", $start)
            boundary("End", $end)
            if let frames {
                GridRow {
                    Text("Frames")
                    HStack(spacing: 3) {
                        Text("In")
                        frameField(frames, out: false)
                        Text("Out")
                        frameField(frames, out: true)
                    }.gridCellColumns(3)
                }.help("Zero-based In and inclusive Out. End in seconds is exclusive. Edits use the source presentation times.")
            }
        }
    }

    private func frameField(_ frames: SceneFrames, out: Bool) -> some View {
        let label = out ? "Last included source frame" : "First included source frame"
        return TextField(label, value: Binding(get: {
            frames.index(at: out ? end : start, before: out)
        }, set: { frame in
            guard frames.times.indices.contains(frame) else { return }
            if out { end = frame + 1 == frames.times.count ? frames.end.seconds : frames.times[frame + 1].seconds }
            else { start = frames.times[frame].seconds }
        }), format: .number.grouping(.never))
        .frame(width: 78).monospacedDigit().accessibilityLabel(label)
    }

    private func boundary(_ label: String, _ value: Binding<Double>) -> some View {
        GridRow {
            Text(label)
            Slider(value: value, in: 0...max(0.001, duration)).tint(EditSurfaceStyle.accent).accessibilityLabel(label)
            TextField(label, value: value, format: .number.precision(.fractionLength(0...3)))
                .monospacedDigit().frame(width: 92).accessibilityLabel(label + " in seconds")
            Text("s").foregroundStyle(.secondary)
        }
    }

    private func checkEdit() {
        if let item { edited = title != item.name || start != item.start || end != item.end }
    }

    private func reset() {
        title = item?.name ?? marks.first(where: { $0.time == seconds })?.name ??
            url.deletingPathExtension().lastPathComponent
        start = seconds
        end = min(duration, stop ?? marks.first(where: { $0.time > seconds })?.time ?? duration)
    }

    private func load() async {
        guard item?.available != false, let identity = ReviewStore.identity(for: url),
              let clip = VisualSource(url, identity: identity), clip.ordinaryMovie else {
            error = "This original is missing or has changed."
            return
        }
        do {
            let asset = try SystemInspector.localAsset(url)
            let length = try await asset.load(.duration).seconds
            try Task.checkCancellation()
            guard item?.available != false, clip.ordinaryMovie else {
                error = "This original is missing or has changed."
                return
            }
            guard length.isFinite, length > 0, length < 1e10 else {
                error = "The source has no usable duration."
                return
            }
            frames = try await SceneFrames.read(url)
            try Task.checkCancellation()
            duration = length
            let bookmarks = VisualBookmarks(source: clip, directory: ReviewStore.storageDirectory)
            marks = try bookmarks.read().filter { $0.time >= 0 && $0.time < length }.sorted { $0.time < $1.time }
            reset()
            source = clip
            preview.isMuted = true
            preview.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            cue(start)
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func cue(_ time: Double, play: Bool = false) {
        preview.pause()
        guard let source, error == nil, time.isFinite, time >= 0, time < duration else { return }
        guard source.current, item?.available != false else {
            error = "This original is missing or has changed."
            return
        }
        // The opening frame is a still. Hand off to the player on the
        // first preview or boundary adjustment, including exact Out cues.
        if play || time != seconds { showsInFrame = false }
        guard !showsInFrame else { return }
        let item = preview.currentItem
        item?.forwardPlaybackEndTime = play ? CMTime(seconds: end, preferredTimescale: 60_000) : .invalid
        preview.seek(to: CMTime(seconds: time, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
        if play { preview.play() }
    }
}

private struct SceneMonitor: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.allowsVideoFrameAnalysis = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
