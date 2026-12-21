// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Combine

struct SequenceMonitors: View {
    @ObservedObject var model: SequenceEditor
    let player: NLEPlayback
    @ObservedObject private var displays = VideoDisplays.shared
    @State private var showSource = true

    var body: some View {
        let compare = displays.detached != .source && model.dual && model.mode == .precision && !model.composing
        GeometryReader { area in
            let switcher = compare && area.size.width < 700
            VStack(spacing: 0) {
                if switcher {
                    Picker("Viewer", selection: $showSource) {
                        Text("Source").tag(true)
                        Text("Sequence").tag(false)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize().frame(height: 32)
                    .onChange(of: showSource) { _, source in
                        if source { player.pause() } else { model.viewer.pause() }
                    }
                }
                HStack(spacing: 0) {
                    if compare && (!switcher || showSource) {
                        SourceMonitorView(model: model, viewer: model.viewer)
                            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        if !switcher { Divider() }
                    }
                    if !switcher || !showSource {
                        VStack(spacing: 0) {
                            if model.composing {
                                SequenceComposition(model: model, player: player)
                            } else {
                                caption(compact: area.size.width < (compare && !switcher ? 1_000 : 500))
                                if model.sequence.duration == 0 {
                                    EmptySequence(model: model)
                                } else {
                                    SequencePreview(player: player, model: model)
                                        .previewScrub { model.beginSequenceScrub() }
                                }
                            }
                            SequenceTransport(model: model, player: player,
                                              duration: model.sequence.duration, ready: model.canPreview)
                                .frame(height: compare && !switcher ? 78 : nil)
                        }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .onReceive(player.$playing.removeDuplicates()) { playing in
                if playing && switcher { showSource = false }
            }
        }
        .background(EditSurfaceStyle.monitor)
        .environment(\.colorScheme, .dark)
        .onChange(of: compare) { _, active in if active { showSource = true } }
        .onReceive(model.cutVisited) { showSource = false }
        .onReceive(model.viewer.$openID.dropFirst()) { _ in showSource = true }
    }

    private func caption(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Label {
                Text(compact && model.selection.count == 1 ? "Clip" : "Sequence").font(EditSurfaceStyle.title)
            } icon: {
                Image(systemName: "play.rectangle.fill").foregroundStyle(EditSurfaceStyle.overlayAccent)
            }.fixedSize()
            Spacer(minLength: 0)
            if model.selection.count == 1, let clip = model.selected {
                if compact {
                    Text(model.displayRange(clip, compact: true)).font(EditSurfaceStyle.clock).fixedSize()
                        .help(model.displayRange(clip))
                }
                Text(model.displayName(clip)).lineLimit(1).truncationMode(compact ? .head : .middle)
                    .help(model.displayName(clip))
                if !compact {
                    Text(model.displayRange(clip)).font(EditSurfaceStyle.clock).fixedSize()
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(model.sequence.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .font(EditSurfaceStyle.metadata)
        .padding(.horizontal, 12).frame(height: 32)
    }

}

private struct EmptySequence: View {
    @ObservedObject var model: SequenceEditor
    @State private var showSettings = false
    @State private var targeted = false

    var body: some View {
        let settings = model.sequence.settings
        VStack(spacing: 8) {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 6) {
                    Text("Add media or drop files here").font(.headline)
                    Text(ProjectFormat.label(settings))
                        .foregroundStyle(.secondary)
                }
                EmptyView()
            }
            HStack {
                Button("Add Media…", systemImage: "plus") { model.chooseMedia() }
                    .amberPrimary()
                    .help("Append media to the timeline")
                Button("Sequence Settings…") { showSettings = true }
            }
            if !model.guideVisible {
                Button("Guide me through my first edit", systemImage: "book") { model.guideVisible = true }
                    .buttonStyle(.plain).foregroundStyle(EditSurfaceStyle.icon).font(.callout)
            }
        }
        .controlSize(.regular)
        .disabled(model.busy != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EditSurfaceStyle.monitor)
        .overlay {
            if targeted { Rectangle().strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: 2).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { files, _ in
            guard model.busy == nil, !files.isEmpty, files.allSatisfy(\.isFileURL) else { return false }
            model.append(files, offerCopies: true)
            return true
        } isTargeted: { targeted = $0 }
        .sheet(isPresented: $showSettings) { SequenceSettingsView(model: model).guideSection("sequences-set-frame-rate-color-depth-and-sound") }
    }
}

private struct SequencePreview: View {
    @ObservedObject var player: NLEPlayback
    @ObservedObject var model: SequenceEditor

    var body: some View {
        ZStack {
            EditSurfaceStyle.monitor
            if let error = player.error { Text(error).padding() }
            if player.blended77 {
                Text("Optical flow unavailable · frame blending").font(.caption).padding(5)
                    .background(.black.opacity(0.75)).frame(maxHeight:.infinity,alignment:.top)
            }
            else if model.checkingMedia {
                Label("Checking media…", systemImage: "clock")
            } else {
                if let frame = player.frame {
                    Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
                } else { ProgressView() }
                if let source = model.missingSource(at: player.position) {
                    VStack(spacing: 6) {
                        Label("Media offline", systemImage: "externaldrive.badge.exclamationmark")
                            .font(EditSurfaceStyle.title)
                        Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            .help(source.url.path)
                        Button("Relink…") { player.pause(); model.chooseMedia(replacing: source) }
                            .amberPrimary().disabled(model.busy != nil)
                    }
                    .padding(12).background(.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12)
                }
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity).clipped()
    }
}

private extension SequenceEditor {
    func beginSequenceScrub() -> PreviewScrub? {
        guard canPreview else { return nil }
        if viewer.playing { viewer.pause() }
        return player.beginScrub(loop:looping, valid:{ [weak self] in self?.canPreview == true })
    }
}

private struct SequenceTransport: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    let duration: Int64
    let ready: Bool

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: Binding(get: { Double(player.position) }, set: { player.seek(Int64(clamping: Int128($0))) }),
                   in: 0...Double(max(duration - 1, 1)))
                .controlSize(.mini).tint(EditSurfaceStyle.overlayAccent).accessibilityLabel("Sequence time")
                .accessibilityValue(EditSurfaceStyle.time(player.position))
                .previewScrub { model.beginSequenceScrub() }
            HStack(spacing: 8) {
                Text(EditSurfaceStyle.time(player.position))
                    .accessibilityLabel("Position " + EditSurfaceStyle.time(player.position))
                Spacer(minLength: 0)
                Button("Previous Frame", systemImage: "backward.end.fill") { model.step(-1) }
                    .help("Previous Frame · ←")
                Button("Play or Pause", systemImage: player.playing ? "pause.fill" : "play.fill") {
                    model.viewer.pause()
                    model.toggle()
                }.disabled(!ready).font(.system(size: 16)).frame(width: 28).help("Play or Pause · Space")
                Button("Next Frame", systemImage: "forward.end.fill") { model.step(1) }.help("Next Frame · →")
                Toggle("Loop", systemImage: model.looping ? "repeat.circle.fill" : "repeat", isOn: $model.looping)
                    .toggleStyle(.button).tint(EditSurfaceStyle.overlayAccent).help("Loop sequence")
                Spacer(minLength: 0)
                Text(EditSurfaceStyle.time(duration)).foregroundStyle(.secondary)
                    .accessibilityLabel("Duration " + EditSurfaceStyle.time(duration))
            }
            .buttonStyle(.plain).labelStyle(.iconOnly)
            .font(EditSurfaceStyle.clock).lineLimit(1).frame(height: 28)
        }.padding(.horizontal, 12).padding(.bottom, 6)
    }
}

extension SequenceEditor {
    func displayName(_ clip: NLEClip) -> String {
        if !clip.name.isEmpty { return clip.name }
        return project.sources.first { $0.id == clip.sourceID }?.url.lastPathComponent ?? "Missing source"
    }

    func displayRange(_ clip: NLEClip, compact: Bool = false) -> String {
        let row = TimelineTrackRow.rows(sequence, routing: routing).first { $0.track.clips.contains { $0.id == clip.id } }
        let start = EditSurfaceStyle.time(clip.start)
        let end = EditSurfaceStyle.time(clip.end)
        let prefix = row.map { $0.code + " · " } ?? ""
        if compact, let row, let table = indexed.tracks[row.track.id] {
            return prefix + "#\(table.visible(0..<clip.start).count + 1)"
        }
        return prefix + start + " – " + end
    }
}
