// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Combine

struct SequenceMediaPanel: View {
    @ObservedObject var model: SequenceEditor
    @State private var sourceSearch = false
    let player: NLEPlayback
    @State private var proxies = Set<UUID>()
    @State private var loaded: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Media").font(EditSurfaceStyle.title)
                Text("\(model.project.sources.count)").font(EditSurfaceStyle.metadata).foregroundStyle(.secondary)
                Spacer()
                Button("Source Search…", systemImage: "text.magnifyingglass") { player.pause(); sourceSearch = true }.help("Search transcripts and images")
                Button("Media Library", systemImage: "square.grid.2x2") { player.pause(); model.showLibrary = true }
                    .help("Media Library")
                Button("Append Media", systemImage: "plus") { model.chooseMedia() }
                    .help("Choose media and append to the timeline")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).tint(EditSurfaceStyle.icon)
            .padding(.horizontal, 12).frame(height: 40)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if model.project.sources.isEmpty {
                        Button("Add Media…", systemImage: "plus") { model.chooseMedia() }
                            .frame(maxWidth: .infinity).padding(.top, 16)
                    }
                    ForEach(model.project.sources) { source in
                        sourceRow(source)
                    }
                }.padding(8)
            }
            Divider()
            HStack {
                Button("Check Originals", systemImage: "checkmark.shield") { model.verify(at: player.position) }
                Spacer()
                if !model.offline.isEmpty {
                    Label("\(model.offline.count)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).help("Checking or offline")
                }
            }.font(EditSurfaceStyle.metadata).buttonStyle(.borderless).tint(EditSurfaceStyle.icon).padding(.horizontal, 12).frame(height: 34)
        }
        .background(EditSurfaceStyle.panel).disabled(model.busy != nil)
        .sheet(isPresented: $sourceSearch) { StudioSourceSearch(model: model).guideSection("sources-find-speech-subjects-and-text-before-cutting") }
        .onReceive(player.$activeProxyIDs) { proxies = $0 }
        .onReceive(model.viewer.$source.map { $0?.id }) { loaded = $0 }
    }

    private func sourceRow(_ source: NLESource) -> some View {
        let offline = model.offline.contains(source.id)
        let selected = model.dual ? loaded == source.id : model.selected?.sourceID == source.id && model.selection.count == 1
        let name = source.url.lastPathComponent
        return Button {
            if offline { model.chooseMedia(replacing: source) }
            else { model.mode = .precision; model.loadViewer(source.url) }
        } label: {
            HStack(spacing: 8) {
                MediaPoster(source: source, offline: offline)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(EditSurfaceStyle.command).lineLimit(1).truncationMode(.middle)
                    Text(offline ? "Offline · Relink…" : EditSurfaceStyle.time(source.duration))
                        .font(EditSurfaceStyle.metadata.monospacedDigit())
                        .foregroundStyle(offline ? Color.primary : Color.secondary)
                    if let hash = source.recoveredFrom {
                        Text("Recovered · \(hash.prefix(8))").font(.caption).help("Original SHA-256 · \(hash)")
                    }
                    if proxies.contains(source.id) {
                        Label("Preview proxy", systemImage: "bolt").font(.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6).contentShape(Rectangle())
            .background(selected ? EditSurfaceStyle.accent.opacity(0.13) : Color.clear, in: .rect(cornerRadius: 8))
            .overlay { if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(EditSurfaceStyle.accent, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(source.url.deletingLastPathComponent().path)
        .draggable(source.url)
        .contextMenu {
            Button("Load in Source") { model.mode = .precision; model.loadViewer(source.url) }
            Button("Append to Timeline") { model.append([source.url]) }
            Button("Attach Preview Proxy…") { model.attachProxy(source) }
                .disabled(source.isStill == true || source.audioOnly == true)
        }
        .help(source.url.path + (offline ? " · Relink original" : " · Load in Source · Right-click to append"))
    }
}

struct MediaPoster: View {
    let source: NLESource
    let offline: Bool
    var alwaysVisible = false
    @State private var visible = false
    @State private var image: NSImage?

    var body: some View {
        let url = (alwaysVisible || visible) && !offline && source.audioOnly != true ? source.url : nil
        ZStack {
            EditSurfaceStyle.monitor
            if !offline, let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: offline ? "link.badge.plus" : source.audioOnly == true ? "waveform" : "film")
                    .foregroundStyle(offline ? Color.orange : Color.white)
            }
        }
        .frame(width: 72, height: 44).clipShape(.rect(cornerRadius: 5)).accessibilityHidden(true)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: url) {
            image = nil
            guard let url else { return }
            if source.isStill == true {
                if let still = await SequenceLibrary.thumbnail(url), !Task.isCancelled {
                    image = NSImage(cgImage: still, size: .zero)
                }
            } else {
                let poster = await ThumbnailLoader.shared.image(for: url)
                if !Task.isCancelled { image = poster }
            }
        }
    }
}
