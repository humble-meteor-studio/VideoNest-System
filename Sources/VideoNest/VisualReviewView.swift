// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct VisualReviewView: View {
    @ObservedObject var playback: Playback
    let close: () -> Void
    let openVideo: (URL, Double?) -> Void
    let cleanup: () -> Void

    @AppStorage("visualTileWidth") private var width = 242.0
    @AppStorage("reviewAdvance") private var advance = true
    @State private var filters = false
    @State private var preview = VisualPreview()
    @State private var position = ScrollPosition(idType: URL.self)
    @State private var story: VisualSource?
    @State private var notice = ""
    @FocusState private var gridFocus: Bool
    @FocusState private var searchFocus: Bool
    private var state: VisualReviewState { playback.visualState }
    private var files: [URL] { playback.visibleFiles }
    private var ready: Bool {
        playback.reviewing && !playback.preparingReviews && playback.browser.preview == nil &&
        !playback.fileOperation && playback.filterProgress == nil && !playback.browser.loading
    }

    var body: some View {
        VStack(spacing: 10) {
            if let story {
                VisualStoryboard(source: story, playback: playback, back: { self.story = nil },
                                 jump: { open(story.url, time: $0, source: story) }).guideSection("review-find-and-bookmark-a-moment")
            } else {
                header
                if let progress = playback.filterProgress {
                    HStack { ProgressView(value: progress); Button("Cancel", action: playback.cancelFilter) }
                }
                GeometryReader { geo in
                    let columns = max(1, Int((geo.size.width + 4) / (max(202, width) + 12)))
                    grid(columns)
                }
                footer
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EditSurfaceStyle.panel)
        .environment(\.colorScheme, .dark)
        .onChange(of: playback.queueID, initial: true) {
            if playback.queue != nil, !playback.reviewing, playback.browser.preview == nil { playback.startReview() }
            restore()
        }
        .onChange(of: files) { _, updated in
            preview.stop()
            state.restore(updated, session: playback.queueID, active: playback.activeFile)
            if let story, !updated.contains(story.url) { self.story = nil }
        }
        .onChange(of: playback.fileQuery) {
            if let first = files.first { state.choose(first, in: files) }
            position.scrollTo(edge: .top)
        }
        .onChange(of: playback.showsLibrary || playback.showsHealth || playback.showsSceneShelf || filters || playback.projectSetup != nil) { _, showing in
            if showing { preview.stop() } else { gridFocus = true }
        }
        .onDisappear { preview.stop() }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Button(action: close) { Label("Back", systemImage: "chevron.left") }.help("Return to player (Esc)")
                Text("Visual Review").font(.headline)
                Spacer()
                Button("Add to Edit", systemImage: "plus.rectangle.on.rectangle") {
                    if let file = state.selected { collect(file) }
                }.disabled(!ready || state.selected.map(MediaQueue.isCamera) != false)
                Menu {
                    Button("Open Folder…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { playback.open([url]) }
                    }
                    Toggle("Include Subfolders", isOn: Binding(get: { playback.reviewRecursive }, set: {
                        playback.startReview(playback.reviewFilter, recursive: $0)
                    })).disabled(playback.browser.root == nil)
                    KeptProjectButton(playback: playback)
                    Button("Archive Library…") { playback.showsLibrary = true }
                    Divider()
                    Picker("Sort", selection: Binding(get: { playback.fileSort }, set: playback.setFileSort)) {
                        ForEach(MediaQueue.SortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Button("Video Health Check…") { playback.showsHealth = true }
                } label: { Label("Browse", systemImage: "folder") }.fixedSize()
                Button("Clean Up…", action: cleanup).disabled(!ready)
            }
            HStack {
                TextField("Search filenames", text: $playback.fileQuery)
                    .textFieldStyle(.roundedBorder).focused($searchFocus)
                    .onSubmit { gridFocus = true }.onExitCommand { gridFocus = true }
                Button { filters = true } label: {
                    Label("Smart Filters", systemImage: playback.currentFilter.isEmpty ?
                          "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }.labelStyle(.iconOnly)
                .foregroundStyle(playback.currentFilter.isEmpty ? EditSurfaceStyle.icon : EditSurfaceStyle.accent)
                .popover(isPresented: $filters) {
                    SmartFilterView(initial: playback.currentFilter) { value in
                        filters = false
                        playback.applyFilter(value)
                    }
                }
                if !playback.currentFilter.isEmpty || !playback.fileQuery.isEmpty {
                    Button("Clear") { playback.clearAllFilters() }
                }
                Text("\(files.count.formatted()) videos").font(.callout).foregroundStyle(.secondary)
                Slider(value: $width, in: 202...405).amberControl().frame(width: 80).accessibilityLabel("Tile size")
            }
        }.controlSize(.small)
        .guideOverlay(filters ? "library-save-a-reusable-search"
            : searchFocus ? "library-browse-folders-and-retrace-your-steps" : "")
    }

    private func grid(_ columns: Int) -> some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 12) {
                ForEach(files, id: \.self) { url in
                    VisualCard(url: url, identity: playback.reviews.cachedID(for: url), take: playback.queue?.takes[url],
                               rating: playback.reviews.status(for: url), finding: playback.health.findings[url],
                               selected: state.selected == url, preview: preview, select: { choose(url) },
                               open: { open(url) }, changed: { playback.retryCameraScan() })
                        .contextMenu {
                            Button("Add to Edit") { collect(url) }.disabled(!ready || MediaQueue.isCamera(url))
                        }
                }
            }.scrollTargetLayout().padding(4)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y) } action: { _, offset in
            state.offset = offset
            preview.stop()
        }
        .overlay {
            if playback.preparingReviews { ProgressView("Preparing ratings…").padding().glassEffect() }
            else if files.isEmpty { ContentUnavailableView("No matching videos", systemImage: "film") }
        }
        .focusable().focused($gridFocus)
        .onKeyPress(phases: [.down, .repeat]) { key in handle(key, columns: columns) }
        .onAppear { restore() }
        .onDisappear { preview.stop() }
    }

    private func restore() {
        state.restore(files, session: playback.queueID, active: playback.activeFile)
        if state.offset > 0 { position.scrollTo(y: state.offset) }
        else if let file = state.selected { position.scrollTo(id: file) }
        gridFocus = true
    }

    private var footer: some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(VisualReviewState.commands, id: \.self) { command in
                        Button(command.title + (command.key.isEmpty ? "" : "  " + command.shortcutLabel)) {
                            decide(command)
                        }.disabled(!ready || state.selected == nil)
                    }
                    Button("Storyboard") { storyboard() }.disabled(!ready || state.selected.map(MediaQueue.isCamera) != false)
                    Button("Open  ↩") { if let file = state.selected { open(file) } }.disabled(state.selected == nil)
                }.padding(3)
            }
            HStack {
                Text(notice.isEmpty ? (state.selected?.path ?? playback.reviewFolderName) : notice)
                    .truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                Text("Space  Preview    ⇧← →  Scrub").fixedSize()
            }.lineLimit(1).font(.caption).foregroundStyle(.secondary)
        }.controlSize(.small)
    }

    private func choose(_ file: URL, reveal: Bool = false) {
        if preview.source?.url != file { preview.stop() }
        state.choose(file, in: files)
        notice = ""
        gridFocus = true
        if reveal { position.scrollTo(id: file) }
    }

    private func verified(_ file: URL, source: VisualSource? = nil) -> VisualSource? {
        guard ready, let clip = source ?? preview.visible[file], clip.url == file,
              clip.current, playback.reviews.liveID(for: file) == clip.identity,
              files.contains(file) else {
            notice = "Wait for a visible tile or refresh the folder."
            position.scrollTo(id: file)
            return nil
        }
        return clip
    }

    private func open(_ file: URL, time: Double? = nil, source: VisualSource? = nil) {
        guard verified(file, source: source) != nil else { return }
        choose(file)
        preview.stop()
        openVideo(file, time)
    }

    private func storyboard() {
        guard let file = state.selected, let clip = verified(file), clip.ordinaryMovie else { return }
        preview.stop()
        story = clip
    }

    private func collect(_ file: URL) {
        guard let clip = verified(file), clip.ordinaryMovie else { return }
        let start = preview.source == clip ? preview.time : 0
        choose(file)
        preview.stop()
        playback.addToEdit(url: file, seconds: start)
    }

    private func decide(_ command: ReviewKey) {
        guard let file = state.selected, let clip = verified(file) else { return }
        let status: ReviewStatus?
        switch command {
        case .keep: status = .keep
        case .again: status = .again
        case .remove: status = .removeLater
        case .skip: status = nil
        case .reset: status = .unreviewed
        default: return
        }
        let i = state.index
        guard files.indices.contains(i), files[i] == file,
              playback.visualRate(status, file: file, expectedID: clip.identity) else {
            notice = "The selection changed. Check this video again."
            return
        }
        preview.stop()
        state.restore(files, session: playback.queueID, active: nil)
        if state.selected == file, (advance && command != .reset || command == .skip), i + 1 < files.count {
            choose(files[i + 1], reveal: true)
        } else if let selected = state.selected { choose(selected, reveal: true) }
        notice = command.title + " · " + file.lastPathComponent
    }

    private func handle(_ key: KeyPress, columns: Int) -> KeyPress.Result {
        guard gridFocus, !searchFocus, !filters, story == nil,
              key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        let step: Int
        switch key.key {
        case .leftArrow: step = -1
        case .rightArrow: step = 1
        case .upArrow: step = -columns
        case .downArrow: step = columns
        default: step = 0
        }
        if step != 0, !files.isEmpty {
            if key.modifiers.contains(.shift), let file = state.selected, let clip = verified(file) {
                preview.scrub(clip, direction: Double(step))
            } else { choose(files[min(max(0, state.index + step), files.count - 1)], reveal: true) }
            return .handled
        }
        guard key.phase != .repeat else { return .handled }
        if key.key == .escape { close() }
        else if key.key == .return, let file = state.selected { open(file) }
        else if key.key == .space, let file = state.selected, let clip = verified(file) { preview.toggle(clip) }
        else if let command = VisualReviewState.command(String(key.key.character), repeating: false) { decide(command) }
        else { return .ignored }
        return .handled
    }
}
