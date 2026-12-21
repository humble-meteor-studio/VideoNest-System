// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AVFoundation

struct SequenceLibraryView: View {
    @ObservedObject var model: SequenceEditor
    @State private var sourceSearch = false
    @AppStorage("Studio80.list") private var list = false
    @State private var library = SequenceLibrary()
    @State private var selection: UUID?
    @State private var group: UUID?
    @State private var filter = SequenceLibrary.Filter.all
    @State private var proxyOnly = false
    @State private var savingFilter = false
    @State private var smartName = ""
    @State private var stars = 0
    @State private var search = ""
    @State private var hash = false
    @State private var task: Task<Void, Never>?
    @State private var message = ""
    @State private var watches = [URL: FolderWatch]()
    @State private var watchOverflow = false
    @State private var pendingRefresh = false
    @State private var pendingGroup: SequenceLibrary.Group.Kind?
    @State private var groupName = ""
    @State private var tool: Tool?
    @State private var preview = VisualPreview()

    private struct Tool: Identifiable {
        enum Kind { case analysis, repair, duplicates }
        let id = UUID()
        let kind: Kind
        let urls: [URL]
    }

    private var rule: StudioMemory.Collection {
        .init(name: smartName, search: search, filter: filter.rawValue,
            stars: stars, group: group, proxyOnly: proxyOnly)
    }
    private var results: [SequenceLibrary.Row] {
        rule.matches(library, project: model.project, labels: model.studioMemory.labels)
    }
    @FocusState private var searching: Bool

    var body: some View {
        let rows = results
        let selected = rows.first { $0.id == selection }
        VStack(spacing: 10) {
            HStack {
                Label("Media Library", systemImage: "photo.on.rectangle.angled").font(.title2.bold())
                Spacer()
                Button("Source Search…", systemImage: "text.magnifyingglass") { preview.stop(); sourceSearch = true }.disabled(task != nil)
                Button(list ? "Grid" : "List", systemImage: list ? "square.grid.2x2" : "list.bullet") { list.toggle() }
                    .help("Switch between grid and list")
                Button("Add to Library…") { choose(nil) }.disabled(task != nil)
                Button("Rebuild Index") { run(.rebuild) }.disabled(task != nil)
                    .help("Check imported directories again and rebuild search. Ratings and groups are preserved.")
                Button("Done") { model.showLibrary = false }.keyboardShortcut(.cancelAction).disabled(task != nil)
            }
            HStack {
                TextField("Search files, tags, cameras or clips", text: $search).focused($searching)
                Picker("Filter", selection: $filter) {
                    ForEach(SequenceLibrary.Filter.allCases, id: \.self) { Text($0.rawValue) }
                }.frame(width: 205)
                Picker("Rating", selection: $stars) {
                    Text("Any").tag(0)
                    ForEach(1...5, id: \.self) { Text("\($0)★ or higher").tag($0) }
                }.frame(width: 162)
            }
            selectionTools(rows)
            Divider()
            HStack(alignment: .top, spacing: 12) {
                sidebar.frame(width: 156, alignment: .leading)
                Divider()
                if rows.isEmpty {
                    ContentUnavailableView("No matching references", systemImage: "film",
                        description: Text("Import media or folders with their subfolders. Originals stay in place."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [list ? GridItem(.flexible()) : GridItem(.adaptive(minimum: 165), spacing: 12)], spacing: 12) {
                            ForEach(rows) { row in
                                Button {
                                    selection = row.id
                                    if row.available {
                                        if NSEvent.modifierFlags.contains(.command) {
                                            if let i = model.libraryPicked.firstIndex(where: { $0.id == row.id }) {
                                                model.libraryPicked.remove(at: i)
                                            } else { model.libraryPicked.append(row.item) }
                                        } else { model.libraryPicked = [row.item] }
                                    } else { model.libraryPicked = [] }
                                } label: {
                                    if list {
                                        HStack {
                                            Image(systemName: row.item.favorite ? "heart.fill" : "film")
                                            Text(row.item.name).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            LibraryDuration(row: row, known: model.project.sources.first(where: { $0.url == row.item.url })?.duration)
                                            Text(row.available ? "\(row.uses.count) uses" : "Offline")
                                        }.padding(8).background(selection == row.id ? EditSurfaceStyle.accent.opacity(0.12) : .clear)
                                            .overlay { if selection == row.id { Rectangle().strokeBorder(EditSurfaceStyle.accent, lineWidth: 2) } }
                                            .help(row.item.url.path)
                                    } else {
                                        LibraryCard(row: row, preview: preview, selected: selection == row.id,
                                                    duration: model.project.sources.first(where: { $0.url == row.item.url })?.duration)
                                    }
                                }.buttonStyle(.plain)
                                .overlay(alignment: .topTrailing) {
                                    if let number = model.libraryPicked.firstIndex(where: { $0.id == row.id }) {
                                        Text(String(number + 1)).font(.caption.bold()).foregroundStyle(.black)
                                            .padding(4).background(EditSurfaceStyle.accent, in: Circle()).allowsHitTesting(false)
                                    }
                                }.accessibilityAddTraits(selection == row.id ? .isSelected : []).draggable(row.item.url)
                            }
                        }.padding(3)
                    }
                }
                Divider()
                ScrollView {
                    if let selected { inspector(selected) }
                    else { Text("Select a movie to view its clips and edit ratings.").foregroundStyle(.secondary) }
                }.frame(width: 220)
            }
            Divider()
            HStack {
                Text("\(rows.count) of \(library.rows.count)").monospacedDigit()
                if task != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { task?.cancel() }
                }
                Text(message).foregroundStyle(.secondary).lineLimit(2).help(message)
                Spacer()
                Button("Duplicate Review…") {
                    tool = Tool(kind: .duplicates, urls: rows.filter { $0.available && $0.item.movie }.map(\.item.url))
                }.disabled(task != nil || rows.lazy.filter { $0.available && $0.item.movie }.prefix(2).count < 2)
            }
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            selection = model.librarySelection
            search = model.libraryQuery
            filter = model.studioPage.tool == .review ? .unrated : model.libraryFilter
            proxyOnly = model.libraryProxyOnly
            group = model.libraryGroup
            stars = model.libraryRating
            model.player.pause()
            run(.load)
        }
        .sheet(isPresented: $sourceSearch) { StudioSourceSearch(model: model).guideSection("sources-find-speech-subjects-and-text-before-cutting") }
        .onDisappear {
            model.librarySelection = selection
            model.libraryQuery = search
            model.libraryFilter = filter
            model.libraryProxyOnly = proxyOnly
            model.libraryGroup = group
            model.libraryRating = stars
            task?.cancel(); watches.removeAll(); preview.stop()
        }
        .task(id: watchOverflow) {
            guard watchOverflow else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                refresh()
            }
        }
        .interactiveDismissDisabled(task != nil)
        .onChange(of: model.studioPage.tool, initial: true) { _, step in
            if step == .review { filter = .unrated; stars = 0 }
            if step == .organize { searching = true }
        }
        .onChange(of: model.libraryImport, initial: true) { _, flag in
            if flag && task == nil { model.libraryImport = false; choose(nil) }
        }
        .onChange(of: rows.map(\.id), initial: true) { _, _ in publish(rows) }
        .guideOverlay(savingFilter ? "sources-save-a-reusable-filter" :
                      pendingGroup != nil ? "sources-import-and-organize-project-media" : "")
        .alert("Save Smart Collection", isPresented: $savingFilter) {
            TextField("Collection name", text: $smartName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                model.studioMemory.collections.append(rule)
                model.studioMemory.save(model.project)
            }.disabled(smartName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onChange(of: model.offline) { _, _ in refresh() }
        .onChange(of: model.project) { _, _ in refresh() }
        .alert("Name Group", isPresented: Binding(get: { pendingGroup != nil },
            set: { if !$0 { pendingGroup = nil } })) {
            TextField("Name", text: $groupName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let kind = pendingGroup { run(.group(.init(kind: kind, name: groupName))) }
            }.disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .sheet(item: $tool, onDismiss: { refresh() }) { value in
            switch value.kind {
            case .duplicates: SequenceDuplicateReview(urls: value.urls).guideSection("duplicates-check-for-duplicates-in-a-project")
            case .repair:
                if let url = value.urls.first { SequenceRescueView(url: url, model: model).guideSection("proxies-use-a-repaired-range") }
            case .analysis:
                SceneAnalysisView(urls: value.urls, addToBoard: addScene) { url, start, end, name in
                    guard start >= 0, end > start, end.isFinite,
                          let row = library.rows.first(where: { NLEReference.key($0.item.url) == NLEReference.key(url) })
                    else { return }
                    tool = nil
                    run(.append(row.item, start..<end, name))
                }.guideSection("scenes-analyze-a-recording")
            }
        }
    }

    private func addScene(_ url: URL, _ start: Double, _ end: Double, _ name: String) -> Bool {
        guard start >= 0, end > start, end.isFinite,
              let row = library.rows.first(where: { NLEReference.key($0.item.url) == NLEReference.key(url) }),
              row.item.available,
              !model.storyboard.contains(where: { $0.item.id == row.id && $0.range == (start..<end) }) else { return false }
        model.storyboard.append(StudioCard(item: row.item, range: start..<end, label: name))
        return true
    }

    private func publish(_ rows: [SequenceLibrary.Row]) {
        let items = rows.filter(\.available).map(\.item)
        model.visibleReferences = items
        model.libraryCount = items.count
        model.libraryUnrated = items.filter { $0.rating == 0 && !$0.favorite }.count
        model.libraryOnlyPhotos = !items.isEmpty && items.allSatisfy(\.image)
        let available = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        model.libraryPicked = model.libraryPicked.compactMap { available[$0.id] }
    }

    private func selectionTools(_ rows: [SequenceLibrary.Row]) -> some View {
        HStack {
            Menu("Smart") {
                Button("Save Current Filter…") { smartName = search; savingFilter = true }
                ForEach(model.studioMemory.collections) { rule in
                    Button(rule.name) {
                        search = rule.search; filter = SequenceLibrary.Filter(rawValue: rule.filter) ?? .all
                        group = rule.group; stars = rule.stars; proxyOnly = rule.proxyOnly
                    }
                }
                Menu("Forget Collection") {
                    ForEach(model.studioMemory.collections) { rule in
                        Button(rule.name) {
                            model.studioMemory.collections.removeAll { $0.id == rule.id }
                            model.studioMemory.save(model.project)
                        }
                    }
                }
            }.fixedSize()
            Toggle("Proxy", isOn: $proxyOnly)
            Spacer()
            Text("⌘-click to select in order").font(.caption).foregroundStyle(.secondary)
            Button("Select Visible") { model.libraryPicked = rows.filter(\.available).map(\.item) }
            if !model.storyboard.isEmpty && !model.libraryPicked.isEmpty {
                Button("Add to Board") {
                    let existing = Set(model.storyboard.filter { $0.range == nil }.map { $0.item.id })
                    model.storyboard += model.libraryPicked.filter { !existing.contains($0.id) }.map { StudioCard(item: $0) }
                    model.guideJump = .board
                }
            }
            Button(model.storyboard.isEmpty ? "Storyboard…" : "Storyboard (\(model.storyboard.count))") {
                model.guideJump = .board
            }.disabled(model.storyboard.isEmpty && model.visibleReferences.isEmpty)
            if !model.guideVisible {
                Button("Start Editing") { model.guideJump = .start }.disabled(model.libraryPicked.isEmpty)
            }
        }.disabled(task != nil || model.busy != nil)
    }

    private func labels(_ item: SequenceLibrary.Item) -> some View {
        let info = Binding<StudioMemory.LabelInfo>(
            get: { model.studioMemory.labels[item.url.path] ?? StudioMemory.LabelInfo() },
            set: { model.studioMemory.labels[item.url.path] = $0 })
        return VStack(alignment: .leading) {
            TextField("Recording day", text: info.day)
            TextField("Camera", text: info.camera)
            TextField("Tags", text: info.tags)
            Toggle("Contains dialogue", isOn: info.dialogue)
            Toggle("Two microphones", isOn: info.dual)
            if let source = model.project.sources.first(where: { $0.url == item.url }) {
                Text(source.variants.contains { $0.kind == .proxy } ? "Proxy attached" : "Original only")
            }
        }.font(.caption)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Organize").font(.headline)
            List(selection: $group) {
                Text("All Groups").tag(nil as UUID?)
                ForEach(library.record.groups) { value in
                    Label(value.name, systemImage: value.kind == .folder ? "folder" : "rectangle.stack")
                        .tag(value.id).help(value.name)
                }
            }.listStyle(.sidebar).frame(minHeight: 34)
            Menu("New Group") {
                Button("Virtual Folder") { groupName = ""; pendingGroup = .folder }
                Button("Collection") { groupName = ""; pendingGroup = .collection }
            }.disabled(task != nil)
            Toggle("Hash new imports", isOn: $hash)
                .help("Read each file for cross-volume relinking. Leave off to import references only.")
            Text("Includes subfolders").font(.caption).foregroundStyle(EditSurfaceStyle.secondary)
                .help("Rebuild the index to discover new movies in these folders.")
        }
    }

    private func inspector(_ row: SequenceLibrary.Row) -> some View {
        let item = row.item
        return VStack(alignment: .leading, spacing: 10) {
            Text(item.name).font(.headline).textSelection(.enabled)
            Text(item.url.path).font(.caption).textSelection(.enabled)
            if !row.available { Label("Missing or changed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            labels(item)
            Toggle("Favorite", isOn: Binding(get: { item.favorite }, set: { value in
                var copy = item; copy.favorite = value; run(.edit(copy))
            }))
            Picker("Rating", selection: Binding(get: { item.rating }, set: { value in
                var copy = item; copy.rating = value; run(.edit(copy))
            })) {
                Text("Unrated").tag(0)
                ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0)).tag($0) }
            }
            Picker("Folder", selection: Binding(get: { item.folder }, set: { value in
                var copy = item; copy.folder = value; run(.edit(copy))
            })) {
                Text("None").tag(nil as UUID?)
                ForEach(library.record.groups.filter { $0.kind == .folder }) { Text($0.name).tag(Optional($0.id)) }
            }
            ForEach(library.record.groups.filter { $0.kind == .collection }) { group in
                Toggle(group.name, isOn: Binding(get: { item.collections.contains(group.id) }, set: { value in
                    var copy = item
                    if value { copy.collections.insert(group.id) } else { copy.collections.remove(group.id) }
                    run(.edit(copy))
                }))
            }
            Divider()
            SequenceTargets(model: model).disabled(task != nil)
            Button("Append to Sequence") { run(.append(item, nil, item.name)) }.disabled(!row.available)
            Button("Analyze Scenes…") {
                let urls = results.filter { $0.available && $0.item.movie && $0.id != item.id }.map(\.item.url)
                tool = Tool(kind: .analysis, urls: [item.url] + urls)
            }.disabled(!row.available || !item.movie)
            Button("Recover Video…") { tool = Tool(kind: .repair, urls: [item.url]) }.disabled(!row.available || !item.movie)
            Button("Locate Original…") { choose(item) }
            if item.fingerprint == nil {
                Button("Record Content Hash") { run(.verify(item)) }.disabled(!row.available)
            } else { Label("Content hash recorded", systemImage: "checkmark.shield").font(.caption) }
            Divider()
            Text("Uses in this project").font(.headline)
            if row.uses.isEmpty { Text("No clips").foregroundStyle(.secondary) }
            ForEach(row.uses.indices, id: \.self) { Text(row.uses[$0]).font(.caption) }
        }.frame(maxWidth: .infinity, alignment: .leading).disabled(task != nil || model.busy != nil)
    }

    private func choose(_ item: SequenceLibrary.Item?) {
        let panel = NSOpenPanel()
        panel.title = item == nil ? "Import Media and Folders" : "Locate Original Media"
        panel.canChooseDirectories = item == nil
        panel.allowsMultipleSelection = item == nil
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        if let item { run(.relink(item, url)) } else { run(.include(panel.urls, hash)) }
    }

    private func refresh() {
        if task != nil || tool != nil { pendingRefresh = true }
        else { pendingRefresh = false; run(.refresh) }
    }

    private func run(_ request: SequenceLibrary.Request) {
        guard task == nil else { return }
        let project = model.project
        let baseline = model.generation
        let directory = ReviewStore.storageDirectory
        task = Task {
            defer {
                task = nil
                if model.libraryImport && !Task.isCancelled {
                    model.libraryImport = false
                    choose(nil)
                }
                if pendingRefresh && !Task.isCancelled { pendingRefresh = false; refresh() }
            }
            do {
                let (next, edited) = try await library.performing(request, directory: directory, project: project,
                    offline: model.offline, sequence: model.sequenceIndex, layer: model.targetLayer, routing: model.routing)
                try Task.checkCancellation()
                if let edited {
                    guard project == model.project, model.busy == nil else { throw NLEDocument.Failure.conflict }
                    try await model.commitImport(edited, baseline: baseline)
                    if case .relink = request { model.verify(at: model.player.position) }
                }
                library = next
                if case .relink(let item, let url) = request, let label = model.studioMemory.labels.removeValue(forKey: item.url.path) {
                    model.studioMemory.labels[url.path] = label
                }
                publish(results)
                switch request {
                case .include(let urls, _):
                    // Respect explicit picker order and never silently use hidden references.
                    let byPath = Dictionary(model.visibleReferences.map { (NLEReference.key($0.url), $0) },
                                            uniquingKeysWith: { first,_ in first })
                    model.libraryPicked = urls.compactMap { byPath[NLEReference.key($0)] }
                    selection = model.libraryPicked.first?.id
                    message = next.skipped > 0 ? "\(next.skipped) unavailable or unsupported" : "In library · Not inserted"
                case .refresh: break
                case .append: message = "Appended to \(model.sequence.name)"
                case .relink: message = "Original verified"
                default: message = next.skipped > 0 ? "\(next.skipped) unavailable or unsupported" : ""
                }
                if !Task.isCancelled { observe() }
            } catch is CancellationError { message = "Cancelled" }
            catch { message = error.localizedDescription }
        }
    }

    private func observe() {
        // Bound open descriptors even when importing individual files across
        // thousands of directories. The remaining references use periodic refresh.
        var roots = Set(library.record.roots.prefix(64))
        var overflow = library.record.roots.count > roots.count
        for row in library.rows {
            let folder = row.item.url.deletingLastPathComponent()
            if !roots.contains(where: { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") }) {
                guard roots.count < 64 else { overflow = true; break }
                roots.insert(folder)
            }
        }
        watchOverflow = overflow
        for root in watches.keys where !roots.contains(root) { watches[root] = nil }
        for root in roots where watches[root] == nil {
            watches[root] = FolderWatch(root: root, recursive: true) { refresh() }
        }
    }
}

private struct LibraryCard: View {
    let row: SequenceLibrary.Row
    let preview: VisualPreview
    let selected: Bool
    var duration: Int64?
    @State private var source: VisualSource?
    @State private var image: NSImage?
    @State private var visible = false

    var body: some View {
        let item = row.item
        VStack(alignment: .leading, spacing: 5) {
            Color.black.aspectRatio(16/9, contentMode: .fit).overlay {
                if let source, preview.source == source, let frame = preview.image {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit()
                } else if let image, row.available { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: row.available ? (item.movie ? "film" : item.image ? "photo" : "waveform") : "exclamationmark.triangle") }
            }.overlay {
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        if case let .active(point) = phase, let source, geo.size.width > 0 {
                            preview.hover(source, fraction: point.x / geo.size.width)
                        } else { preview.stop(item.url) }
                    }
                }
            }.clipShape(.rect(cornerRadius: 6))
            Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name).accessibilityLabel(item.name)
            HStack {
                LibraryDuration(row: row, known: duration)
                if item.favorite { Image(systemName: "heart.fill").foregroundStyle(.pink) }
                if item.rating > 0 { Text(String(repeating: "★", count: item.rating)) }
                Spacer()
                Text(row.available ? "\(row.uses.count) uses" : "Offline").foregroundStyle(.secondary)
            }.font(.caption)
        }
        .padding(7).background(selected ? EditSurfaceStyle.accent.opacity(0.12) : .secondary.opacity(0.09),
                               in: .rect(cornerRadius: 10))
        .overlay { if selected { RoundedRectangle(cornerRadius: 10).strokeBorder(EditSurfaceStyle.accent, lineWidth: 2) } }
        .help(item.url.path)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: row.available && visible ? item.url : nil) {
            preview.stop(item.url)
            source = nil
            image = nil
            guard row.available, visible else { return }
            if item.image {
                if let frame = await SequenceLibrary.thumbnail(item.url), !Task.isCancelled, item.available {
                    image = NSImage(cgImage: frame, size: .zero)
                }
                return
            }
            guard item.movie, let identity = ReviewStore.identity(for: item.url),
                  let visual = VisualSource(item.url, identity: identity), item.available else { return }
            source = visual
            let thumb = await ThumbnailLoader.shared.image(for: item.url)
            if !Task.isCancelled, visual.current { image = thumb }
        }
        .onDisappear { preview.stop(item.url); image = nil; source = nil }
    }
}

private struct LibraryDuration: View {
    let row: SequenceLibrary.Row
    let known: Int64?
    @State private var measured: Int64?
    var body: some View {
        Text((known ?? measured).map(EditSurfaceStyle.time) ?? "—")
            .font(EditSurfaceStyle.clock).lineLimit(1)
            .task(id: row.available ? row.item.url : nil) {
                measured = nil
                guard known == nil, !row.item.image, row.available else { return }
                let asset = NLEImport.restrictedAsset(row.item.url)
                guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0,
                      !Task.isCancelled else { return }
                measured = duration.convertScale(CMTimeScale(NLETime.scale), method: .default).value
            }
    }
}

extension StudioMemory.Collection {
    func matches(_ library: SequenceLibrary, project: NLEProject,
                 labels: [String: StudioMemory.LabelInfo]) -> [SequenceLibrary.Row] {
        guard let mode = SequenceLibrary.Filter(rawValue: filter) else { return [] }
        let proxies = Set(project.sources.filter { $0.variants.contains { $0.kind == .proxy } }.map(\.url))
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        return library.results(query: "", filter: mode, group: group, stars: stars).filter { row in
            guard !proxyOnly || proxies.contains(row.item.url) else { return false }
            guard !words.isEmpty else { return true }
            let label = labels[row.item.url.path] ?? StudioMemory.LabelInfo()
            let text = [row.search, label.day, label.camera, label.tags].joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}
