// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import SwiftUI

struct ThumbnailList: View {
    private static let width: CGFloat = 236
    private static let inset: CGFloat = 8
    static var floatingWidth: CGFloat { width + inset * 2 }

    @ObservedObject var playback: Playback
    let onInteraction: (Bool) -> Void
    let loadsImages: Bool
    let focusRequest: Int
    @AppStorage("sidebarPinned") private var pinned = false
    @FocusState private var searchFocused: Bool
    @State private var showsFilters = false
    @State private var showsSort = false
    @State private var showsPath = false
    @State private var showsReview = false
    @State private var compactReview = false
    @FocusState private var folderFocus: URL?
    @State private var position = ScrollPosition(idType: URL.self)
    @AppStorage("sidebarShowFolders") private var showFolders = true
    @AppStorage("sidebarShowArchive") private var showArchive = false
    @AppStorage("sidebarRecursive") private var recursive = false
    @AppStorage("sidebarRemember") private var remember = true
    @AppStorage(PlayerPreferences.archiveFolder) private var archiveName = PlayerPreferences.defaultArchiveFolder

    private var options: FolderOptions {
        FolderOptions(showFolders: showFolders, showArchive: showArchive, recursive: recursive,
                      archive: MediaArchive.folderName(archiveName) ?? PlayerPreferences.defaultArchiveFolder)
    }

    private var browsing: Bool { playback.browser.preview != nil }

    private func visit(_ folder: URL?, _ direction: FolderBrowser.Direction = .visit) {
        searchFocused = false
        showsPath = false
        playback.browse(folder, direction: direction)
    }

    private func navigation(_ root: URL) -> some View {
        let browser = playback.browser
        return HStack(spacing: 5) {
            Button { visit(browser.back.last, .back) } label: {
                Label("Back", systemImage: "chevron.left").frame(width: 20, height: 24)
            }.disabled(browser.back.isEmpty).opacity(browser.back.isEmpty ? 0.35 : 1).help("Back (⌘[)")
            Button { visit(browser.forward.last, .forward) } label: {
                Label("Forward", systemImage: "chevron.right").frame(width: 20, height: 24)
            }.disabled(browser.forward.isEmpty).opacity(browser.forward.isEmpty ? 0.35 : 1).help("Forward (⌘])")
            Button { visit(browser.parent) } label: {
                Label("Enclosing Folder", systemImage: "arrow.up").frame(width: 20, height: 24)
            }.disabled(browser.parent == nil).opacity(browser.parent == nil ? 0.35 : 1).help("Enclosing Folder (⌘↑)")
            Button { showsPath.toggle() } label: {
                HStack(spacing: 4) {
                    Text(root.lastPathComponent).fontWeight(.semibold)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    if browser.loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: "chevron.down").font(.caption) }
                }.contentShape(Rectangle())
            }
            .help(root.path)
            .popover(isPresented: $showsPath, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(root.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    ForEach(browser.ancestors, id: \.self) { ancestor in
                        Button { visit(ancestor) } label: {
                            Label(ancestor.lastPathComponent, systemImage: "folder")
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(ancestor.path)
                    }
                }.labelStyle(.titleAndIcon).frame(width: 220).padding(12)
            }
        }
        .buttonStyle(.borderless).labelStyle(.iconOnly)
        .padding(.horizontal, 10).padding(.top, 8)
    }

    private var sidebarHelp: String {
        if showsFilters { return "library-save-a-reusable-search" }
        if showsReview {
            return playback.reviewPassEnded && playback.browser.preview == nil
                ? "review-what-happens-when-i-finish-reviewing-a-folder"
                : "review-rate-a-folder"
        }
        if searchFocused || showsSort || showsPath { return "library-browse-folders-and-retrace-your-steps" }
        return ""
    }

    var body: some View {
        panel
            .guideOverlay(sidebarHelp)
            .clipShape(.rect(cornerRadius: 18))
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .padding(Self.inset)
    }

    private var panel: some View {
        let browser = playback.browser
        let files = browsing ? browser.matches.files : playback.visibleFiles
        let source = browsing ? browser.preview?.media : playback.queue
        let takes = source?.takes ?? [:]
        let videos = browsing ? browser.matches.videoCount : playback.visibleVideoCount
        let hidden = takes.values.count { !$0.playable }
        let warnings = takes.values.count { $0.issue != nil }
        let inReview = !browsing && playback.reviewing
        let total = inReview ? playback.totalVideoCount : (source?.files.count ?? 0) - hidden
        let count = !inReview && hidden > 0 ? files.count { takes[$0]?.playable != false } : files.count
        let unit = videos == count ? "video" : videos == 0 ? "audio file" : "file"
        let caption = count == total ? count.formatted() : "\(count.formatted()) of \(total.formatted())"
        return VStack(spacing: 0) {
            if let root = browser.root { navigation(root) }
            HStack(spacing: 6) {
                TextField("Search filenames", text: $playback.sidebarQuery)
                    .textFieldStyle(.roundedBorder)
                    .overlay(alignment: .trailing) {
                        if !playback.sidebarQuery.isEmpty {
                            Button { playback.sidebarQuery = "" } label: {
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
                if !browsing {
                    Button { showsFilters.toggle() } label: {
                        Image(systemName: playback.filter.isEmpty && playback.reviewFilter == nil
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(playback.currentFilter.isEmpty ? EditSurfaceStyle.icon : EditSurfaceStyle.overlayAccent)
                    }
                    .buttonStyle(.borderless).help("Smart Filters").accessibilityLabel("Smart Filters")
                    .popover(isPresented: $showsFilters, arrowEdge: .trailing) {
                        SmartFilterView(initial: playback.currentFilter) { value in
                            showsFilters = false
                            playback.applyFilter(value)
                        }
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
                if showFolders, browser.root != nil {
                    Text("\(browser.folders.count) folder\(browser.folders.count == 1 ? "" : "s") ·")
                }
                Text("\(caption) \(unit)\(total == 1 ? "" : "s")")
                    .help("\(videos) video · \(count - videos) audio")
                Button {
                    playback.quickReview.cancel()
                    playback.showsHealth = true
                } label: {
                    if playback.health.running {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "waveform.path.ecg")
                    }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Video Health Check")
                .help(playback.health.running ? playback.health.message : "Video Health Check…")
                if playback.scanningRecordings && !browsing {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Checking recordings")
                        .help("Checking the remaining camera recordings…")
                }
                if browser.skipped > 0 {
                    Image(systemName: "exclamationmark.triangle")
                        .help("\(browser.skipped) subfolders could not be read.")
                }
                Spacer()
                Button { pinned.toggle() } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .foregroundStyle(pinned ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
                }.buttonStyle(.borderless).help(pinned ? "Unpin Sidebar" : "Pin Sidebar")
                    .accessibilityLabel(pinned ? "Unpin Sidebar" : "Pin Sidebar")
            }
                .font(.caption).foregroundStyle(.white.opacity(0.78)).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
            if warnings > 0 {
                HStack {
                    Label("Needs Attention · \(warnings)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.yellow)
                    Spacer()
                    Button("Retry") {
                        if browsing { visit(browser.root, .refresh) }
                        else { playback.retryCameraScan() }
                    }.buttonStyle(.borderless)
                }
                .font(.caption).padding(.horizontal, 10).padding(.bottom, 6)
                .help("Check camera files again. Unavailable recordings are excluded from playback counts and review.")
            }
            if !browsing, let progress = playback.filterProgress {
                HStack {
                    ProgressView(value: progress)
                    Button("Cancel", action: playback.cancelFilter)
                }.padding(.horizontal, 10)
            }
            if playback.reviewing || videos > 0 || !browser.folders.isEmpty || browser.matches.totalVideoCount > 0 || (!browsing && playback.totalVideoCount > 0) {
                SidebarReview(playback: playback, presenting: $showsReview, compact: compactReview) {
                    searchFocused = false
                    folderFocus = nil
                }
            }
            thumbnails(files)
            if browsing, playback.reviewing, playback.queue != nil {
                Divider()
                Button {
                    searchFocused = false
                    playback.showPlayingFolder()
                } label: {
                    HStack {
                        Image(systemName: "arrow.uturn.backward")
                        VStack(alignment: .leading) {
                            Text("Return to Review").fontWeight(.medium)
                            Text(playback.reviewFolderName).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.font(.caption).padding(9).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else if browsing, playback.canShowPlayingFolder, let file = playback.activeFile {
                Divider()
                Button { searchFocused = false; playback.showPlayingFolder() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle")
                        Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .font(.caption)
                    .padding(10).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Return to Current File")
                .accessibilityLabel("Return to " + file.lastPathComponent)
            }
        }
        .frame(width: Self.width)
        .foregroundStyle(.white)
        .onGeometryChange(for: Bool.self) { $0.size.height < 452 } action: { compactReview = $0 }
        .onChange(of: searchFocused || showsSort || showsFilters || showsPath || showsReview) { _, active in onInteraction(active) }
        .onChange(of: options) { visit(playback.browser.root, .refresh) }
        .onChange(of: remember) { if !remember { playback.forgetFolderPositions() } }
        .onChange(of: folderFocus) { playback.focusedFolder = folderFocus }
        .onChange(of: loadsImages) { _, visible in
            if !visible {
                searchFocused = false
                showsSort = false
                showsFilters = false
                showsPath = false
                showsReview = false
                folderFocus = nil
            }
        }
    }

    private func thumbnails(_ files: [URL]) -> some View {
        let browser = playback.browser
        return ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(browser.folders, id: \.self) { folder in
                    let marked = (folderFocus ?? browser.highlighted) == folder
                    Button { visit(folder) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(marked ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
                            Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .background(marked ? EditSurfaceStyle.overlayAccent.opacity(EditSurfaceStyle.activeControlFill) : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .overlay { if marked { RoundedRectangle(cornerRadius: 7).strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: 2) } }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable()
                    .focused($folderFocus, equals: folder)
                    .accessibilityAddTraits(marked ? .isSelected : [])
                    .help(folder.path)
                    .id(folder)
                }
                if !browser.folders.isEmpty && !files.isEmpty { Divider().padding(.vertical, 3) }
                if files.isEmpty && (browsing || !playback.reviewPassEnded) {
                    Text(playback.sidebarQuery.isEmpty && browsing ? "No media in this folder" : "No matching files")
                        .font(.callout).foregroundStyle(.secondary).padding(6)
                }
                ForEach(files, id: \.self) { url in
                    let selected = (browsing ? browser.restored.file : playback.activeFile) == url
                    Button { playback.chooseSidebarFile(url) } label: {
                        ThumbnailRow(url: url, loadsImage: loadsImages,
                                     take: (browsing ? browser.preview?.media : playback.queue)?.takes[url])
                            .id(!browsing && playback.reviewing ? playback.reviews.cachedID(for: url) : nil)
                            .overlay(alignment: .topLeading) {
                                if !MediaQueue.isAudio(url), !MediaQueue.isCamera(url) {
                                    let health = playback.health
                                    if health.current == url {
                                        ProgressView().controlSize(.mini).padding(3).background(.black.opacity(0.7), in: Circle())
                                    } else {
                                        let active = playback.activeFile == url ? playback.repairSummary : nil
                                        HealthBadge(status: health.result(url)?.status ?? active?.recoveryStatus ?? .unchecked)
                                    }
                                }
                            }
                            .overlay(alignment: .bottomLeading) {
                                if !browsing && playback.reviewing, !MediaQueue.isAudio(url) {
                                    let rating = playback.reviews.status(for: url)
                                    if rating != .unreviewed {
                                        Image(systemName: rating.symbol).foregroundStyle(rating.tint)
                                            .padding(3).background(.black.opacity(0.7), in: Circle()).help(rating.rawValue)
                                    }
                                }
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? EditSurfaceStyle.overlayAccent.opacity(EditSurfaceStyle.activeControlFill) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .overlay { if selected { RoundedRectangle(cornerRadius: 7).strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: 2) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .id(url)
                }
            }.scrollTargetLayout().padding(7)
        }
        .accessibilityLabel("Files and folders")
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y)
        } action: { _, offset in
            playback.sidebarOffset = offset
        }
        .onChange(of: browser.revision, initial: true) {
            folderFocus = nil
            if let folder = browser.highlighted { position.scrollTo(id: folder) }
            else if browser.restored.offset > 0 { position.scrollTo(y: browser.restored.offset) }
            else if !browsing, let current = playback.activeFile, files.first != current {
                position.scrollTo(id: current)
            } else { position.scrollTo(edge: .top) }
        }
        .onChange(of: playback.activeFile) {
            if !browsing, let file = playback.activeFile {
                if files.first == file && browser.restored.offset == 0 { position.scrollTo(edge: .top) }
                else { position.scrollTo(id: file) }
            }
        }
        .onChange(of: playback.sidebarQuery) { position.scrollTo(edge: .top) }
        .onChange(of: playback.fileSort) {
            if !browsing, let file = playback.activeFile { position.scrollTo(id: file) }
        }
    }
}

private struct ThumbnailRow: View {
    let url: URL
    let loadsImage: Bool
    let take: Take?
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
            VStack(alignment: .leading, spacing: 2) {
                if let take {
                    HStack(spacing: 4) {
                        Text("360°").fontWeight(.semibold)
                        if take.issue != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                            Text(take.playable ? "Check LRV" : "Check files")
                        } else {
                            Text("· \(take.members.count) files").foregroundStyle(.secondary)
                        }
                    }.font(.caption)
                }
                Text(url.lastPathComponent).font(.callout).lineLimit(2).truncationMode(.middle)
            }
        }
        .help(take?.issue ?? url.lastPathComponent)
        .task(id: loadsImage ? (take?.version ?? url.path) : nil) {
            image = nil
            guard loadsImage else { return }
            if let take {
                guard let thumbnail = await ReviewThumbnails.image(take), !Task.isCancelled else { return }
                image = NSImage(cgImage: thumbnail, size: .zero)
            } else if let thumbnail = await ThumbnailLoader.shared.image(for: url), !Task.isCancelled {
                image = thumbnail
            }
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
        guard !MediaQueue.isCamera(url), !MediaQueue.isAudio(url), !stopping, !Task.isCancelled else { return nil }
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
