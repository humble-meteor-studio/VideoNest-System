// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ThumbnailList: View {
    private static let width: CGFloat = 202
    private static let inset: CGFloat = 8
    static var floatingWidth: CGFloat { width + inset * 2 }

    @ObservedObject var playback: Playback
    let queue: MediaQueue
    let onInteraction: (Bool) -> Void
    let loadsImages: Bool
    let focusRequest: Int
    @AppStorage("sidebarPinned") private var pinned = false
    @FocusState private var searchFocused: Bool
    @State private var showsFilters = false
    @State private var showsSort = false

    var body: some View {
        panel
            .clipShape(.rect(cornerRadius: 18))
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .padding(Self.inset)
    }

    private var panel: some View {
        let files = playback.visibleFiles
        let count = files.count
        let unit = playback.visibleAudioCount == 0 ? "video" : playback.visibleVideoCount == 0 ? "audio file" : "file"
        let total = queue.files.count
        let caption = count == total ? count.formatted() : "\(count.formatted()) of \(total.formatted())"
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Search filenames", text: $playback.fileQuery)
                    .textFieldStyle(.roundedBorder)
                    .overlay(alignment: .trailing) {
                        if !playback.fileQuery.isEmpty {
                            Button(action: playback.clearSearch) {
                                Image(systemName: "xmark.circle.fill")
                            }.buttonStyle(.plain).padding(.trailing, 4).help("Clear Search")
                                .accessibilityLabel("Clear Search")
                        }
                    }
                    .focused($searchFocused)
                    .onChange(of: focusRequest, initial: true) {
                        if focusRequest > 0 && loadsImages { searchFocused = true }
                    }
                    .onSubmit { searchFocused = false }
                    .onExitCommand { searchFocused = false }
                Button { showsFilters.toggle() } label: {
                    Image(systemName: playback.filter.isEmpty && playback.reviewFilter == nil
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .buttonStyle(.borderless).help("Smart Filters").accessibilityLabel("Smart Filters")
                .popover(isPresented: $showsFilters, arrowEdge: .trailing) {
                    SmartFilterView(initial: playback.currentFilter) { value in
                        showsFilters = false
                        playback.applyFilter(value)
                    }
                }
                Button { showsSort.toggle() } label: {
                    Label("Sort Files", systemImage: "arrow.up.arrow.down").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .help("Sort Files")
                .popover(isPresented: $showsSort, arrowEdge: .trailing) {
                    Picker("Sort Order", selection: Binding(get: { playback.fileSort }, set: { order in
                        playback.setFileSort(order)
                        showsSort = false
                    })) {
                        ForEach(MediaQueue.SortOrder.allCases, id: \.self) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .padding(12)
                }
            }
            .padding(8)
            HStack {
                Text("\(caption) \(unit)\(total == 1 ? "" : "s")")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("\(playback.visibleVideoCount) video · \(playback.visibleAudioCount) audio")
                Spacer()
                Button { pinned.toggle() } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                }.buttonStyle(.borderless).help(pinned ? "Unpin Sidebar" : "Pin Sidebar")
                    .accessibilityLabel(pinned ? "Unpin Sidebar" : "Pin Sidebar")
            }
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            if let progress = playback.filterProgress {
                HStack {
                    ProgressView(value: progress)
                    Button("Cancel", action: playback.cancelFilter)
                }.padding(.horizontal, 10)
            }
            if playback.reviewing { ReviewSummary(playback: playback) }
            thumbnails(files)
        }
        .frame(width: Self.width)
        .onChange(of: searchFocused || showsSort || showsFilters) { _, active in onInteraction(active) }
        .onChange(of: loadsImages) { _, visible in
            if !visible {
                searchFocused = false
                showsSort = false
            }
        }
    }

    private func thumbnails(_ files: [URL]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 4) {
                    if files.isEmpty {
                        Text("No matching files").font(.callout).foregroundStyle(.secondary).padding(6)
                    }
                    ForEach(files, id: \.self) { url in
                        let selected = playback.activeFile == url
                        Button { playback.select(url) } label: {
                            ThumbnailRow(url: url, loadsImage: loadsImages)
                                .overlay(alignment: .bottomLeading) {
                                    if playback.reviewing, !MediaQueue.isAudio(url) {
                                        let rating = playback.reviews.status(for: url)
                                        if rating != .unreviewed {
                                            Image(systemName: rating.symbol).foregroundStyle(.white)
                                                .padding(3).background(.black.opacity(0.7), in: Circle()).help(rating.rawValue)
                                        }
                                    }
                                }
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? Color.accentColor.opacity(0.20) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(url)
                    }
                }.padding(7)
            }
            .accessibilityLabel("Files")
            .onChange(of: queue.current, initial: true) { _, selected in
                reader.scrollTo(selected)
            }
            .onChange(of: files) { _, visible in
                if let target = visible.contains(queue.current) ? queue.current : visible.first {
                    reader.scrollTo(target)
                }
            }
        }
    }
}

private struct ThumbnailRow: View {
    let url: URL
    let loadsImage: Bool
    @State private var image: NSImage?

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.15))
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: MediaQueue.isAudio(url) ? "music.note" : "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
            Text(url.lastPathComponent).font(.callout).lineLimit(2)
        }
        .help(url.lastPathComponent)
        .task(id: loadsImage ? url : nil) {
            guard loadsImage else { image = nil; return }
            guard image == nil,
                  let thumbnail = await ThumbnailLoader.shared.image(for: url),
                  !Task.isCancelled else { return }
            image = thumbnail
        }
        .onDisappear { image = nil }
    }
}

@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()
    private final class Entry {
        let image: NSImage
        let stamp: CacheStamp
        init(_ image: NSImage, _ stamp: CacheStamp) {
            self.image = image
            self.stamp = stamp
        }
    }
    private let cache = NSCache<NSURL, Entry>()
    private var running: [UUID: Task<NSImage?, Never>] = [:]
    private var stopping = false

    private init() {
        cache.countLimit = 200
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    func image(for url: URL) async -> NSImage? {
        guard !MediaQueue.isAudio(url), !stopping, !Task.isCancelled else { return nil }
        guard let stamp = await Task.detached(operation: { CacheStamp(url) }).value,
              !stopping, !Task.isCancelled else { return nil }
        let key = url as NSURL
        if let cached = cache.object(forKey: key), cached.stamp == stamp { return cached.image }
        do {
            // Limit concurrent image decoding while scrolling.
            while running.count >= 2, !stopping { try await Task.sleep(for: .milliseconds(100)) }
            try Task.checkCancellation()
            guard !stopping else { return nil }
            if let cached = cache.object(forKey: key), cached.stamp == stamp { return cached.image }
            let id = UUID()
            let task = Task { await render(url, stamp: stamp) }
            running[id] = task
            defer { running[id] = nil }
            return await withTaskCancellationHandler {
                await task.value
            } onCancel: { task.cancel() }
        } catch { return nil }
    }

    func shutdown() async {
        stopping = true
        let tasks = Array(running.values)
        tasks.forEach { $0.cancel() }
        for task in tasks { _ = await task.value }
    }

    private func render(_ url: URL, stamp: CacheStamp) async -> NSImage? {
        do {
            if let saved = await ArchiveIndex.shared.thumbnail(for: url) {
                guard !Task.isCancelled else { return nil }
                let result = NSImage(cgImage: saved, size: .zero)
                cache.setObject(Entry(result, stamp), forKey: url as NSURL, cost: saved.bytesPerRow * saved.height)
                return result
            }
            let image = try await SystemInspector.thumbnail(url)
            try Task.checkCancellation()
            let result = NSImage(cgImage: image, size: .zero)
            guard await Task.detached(operation: { CacheStamp(url) }).value == stamp, !Task.isCancelled else { return nil }
            await ArchiveIndex.shared.storeThumbnail(image, for: url, stamp: stamp)
            cache.setObject(Entry(result, stamp), forKey: url as NSURL, cost: image.bytesPerRow * image.height)
            return result
        } catch { return nil }
    }
}
