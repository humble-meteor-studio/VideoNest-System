// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StudioSourceSearch: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var catalog = StudioSourceIndex()
    @State private var media = [URL]()
    @State private var keys = [URL: String]()
    @State private var focus: URL?
    @State private var query = ""
    @State private var results = [StudioSourceIndex.Hit]()
    @State private var searchJob: Task<Void, Never>?
    @State private var limit = 500
    @State private var job: Task<Void, Never>?
    @State private var language: SequenceAutoCaptions.Language?
    @State private var languages = [SequenceAutoCaptions.Language]()
    @State private var fraction = 0.0
    @State private var issue = ""
    @State private var correction: StudioSourceIndex.Hit?
    @State private var text = ""
    @State private var action: Action?
    @State private var confirming = false
    @State private var ready = false
    @State private var operation = ""
    enum Action { case images, words, sidecar(URL), remove }
    private var directory: URL { ReviewStore.storageDirectory }
    private var selected: StudioSourceIndex.Entry? { focus.flatMap { keys[$0] }.flatMap { catalog.record.items[$0] } }
    private var labels: [URL: String] { focus.map { location in keys.filter { $0.key == location } } ?? keys }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Source Search", systemImage: "text.magnifyingglass").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(job != nil)
            }
            Text("Search spoken words, image labels and visible text. Indexing runs locally on request. Corrections stay on this Mac across projects.")
                .foregroundStyle(.secondary).font(.callout)
            if job != nil {
                HStack {
                    ProgressView(operation, value: fraction).amberControl()
                    Button("Stop") { job?.cancel() }
                }
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    Text("Project & Library").font(.headline)
                    Button("All sources (\(media.count))") { focus = nil }
                        .disabled(focus == nil)
                    List(media, id: \.self, selection: $focus) { url in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            if let key = keys[url], let entry = catalog.record.items[key] {
                                Text("\(entry.words.count) cues · \(entry.images.count) frames").font(.caption)
                            } else { Text("Not indexed").font(.caption).foregroundStyle(.secondary) }
                        }.help(url.path).tag(url)
                    }
                }.frame(width: 212)
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Search words, subjects or visible text", text: $query)
                    controls
                    if results.isEmpty {
                        ContentUnavailableView("No results", systemImage: "magnifyingglass",
                            description: Text("Choose a source to transcribe, import SRT/VTT or analyze images. Try short English labels like dog or grass."))
                    } else {
                        List {
                            ForEach(results) { hit in
                                HStack(alignment: .top) {
                                    Button(SequenceText.timestamp(hit.line.start)) { locate(hit) }.monospacedDigit()
                                        .help("Open in Source with In and Out marked")
                                    VStack(alignment: .leading) {
                                        Text(hit.line.text).lineLimit(3).help(hit.line.text)
                                        Text((hit.visual ? "Image · " : "Speech · ") + hit.url.lastPathComponent)
                                            .foregroundStyle(.secondary).font(.caption).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    if !hit.visual {
                                        Button("Correct…") {
                                            guard let line = catalog.record.items[hit.key]?.words.first(where: { $0.id == hit.id }) else { return }
                                            text = line.text
                                            correction = hit
                                        }.help("Correct the first matching cue. Clear search to edit each individual word.")
                                    }
                                }.buttonStyle(.borderless)
                            }
                            if results.count == limit {
                                Button("Show more") { limit += 500; find() }
                            }
                        }
                    }
                }
            }.disabled(!ready || job != nil)
            Text(issue.isEmpty ? "Image analysis samples up to 1,200 frames, usually once every two seconds. Check matches in Source." : issue)
                .foregroundColor(issue.isEmpty ? .secondary : .orange).lineLimit(2).font(.caption)
        }.padding(16).frame(width: 860, height: 550)
        .interactiveDismissDisabled(job != nil)
        .task {
            do {
                catalog = try await StudioSourceIndex.load(directory)
                let library = try SequenceLibrary.load(directory: directory)
                let files = model.project.sources.map(\.url) + library.record.items.map(\.url)
                media = Array(Set(files)).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                let allowed = Set(media)
                for (key, entry) in catalog.record.items where allowed.contains(entry.location) {
                    keys[entry.location] = key
                }
                for item in library.record.items { if let key = item.fingerprint { keys[item.url] = key } }
                for item in model.project.sources { if let key = item.fingerprint { keys[item.url] = key } }
                ready = true
                find()
                languages = await SequenceAutoCaptions.languages()
                language = languages.first { $0.locale.language == Locale.current.language } ?? languages.first
            } catch { issue = error.localizedDescription }
        }
        .onChange(of: query) { limit = 500; find() }
        .onChange(of: focus) { limit = 500; find() }
        .onDisappear { job?.cancel(); searchJob?.cancel() }
        .confirmationDialog("Replace saved results for this recording?", isPresented: $confirming) {
            Button("Continue", role: .destructive) { if let action { perform(action) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Removing an entry clears speech and images. A new transcript replaces previous corrections. The original recording is untouched.") }
        .alert("Correct source cue", isPresented: Binding(get: { correction != nil }, set: { if !$0 { correction = nil } }),
               presenting: correction) { hit in
            TextField("Text", text: $text)
            Button("Cancel", role: .cancel) {}
            Button("Save Correction") { saveCorrection(hit) }
        } message: { _ in Text("Edits this source’s search index. Existing timeline captions are unchanged.") }
    }

    private var controls: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Language", selection: $language) {
                    if languages.isEmpty { Text("No local model").tag(Optional<SequenceAutoCaptions.Language>.none) }
                    ForEach(languages, id: \.self) { Text($0.name).tag(Optional($0)) }
                }.labelsHidden()
                Button("Transcribe") { request(.words) }.disabled(language == nil)
                Button("Find Images") { request(.images) }
            }
            HStack {
                Button("Import SRT/VTT…") {
                    let panel = NSOpenPanel()
                    panel.title = "Timed text for this source"
                    if panel.runModal() == .OK, let url = panel.url { request(.sidecar(url)) }
                }.disabled(focus == nil)
                Button("Remove Index…") { request(.remove) }.disabled(selected == nil)
                Spacer()
                Text(focus == nil ? "All · skip indexed files" : "One recording").font(.caption)
            }
        }.controlSize(.small).disabled(media.isEmpty)
    }

    private func find() {
        searchJob?.cancel()
        let current = catalog, q = query, input = labels, count = limit
        searchJob = Task {
            do {
                try await Task.sleep(for: .milliseconds(130))
                let list = try await current.hits(q, sources: input, limit: count)
                try Task.checkCancellation()
                results = list
            } catch {}
        }
    }

    private func request(_ next: Action) {
        if let selected {
            switch next {
            case .remove: break
            case .images: if selected.images.isEmpty { perform(next); return }
            default: if selected.words.isEmpty { perform(next); return }
            }
            action = next
            confirming = true
        } else { perform(next) }
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        issue = ""
        fraction = 0
        operation = "Checking source…"
        job = Task {
            defer { job = nil; if !Task.isCancelled { find() } }
            do { try await body() }
            catch is CancellationError { issue = "Stopped. Completed recordings remain indexed." }
            catch { issue = error.localizedDescription }
        }
    }

    private func saveCorrection(_ hit: StudioSourceIndex.Hit) {
        let changed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        run {
            guard var entry = catalog.record.items[hit.key], let i = entry.words.firstIndex(where: { $0.id == hit.id }) else {
                throw NLEDocument.Failure.conflict
            }
            entry.words[i].text = changed
            catalog = try await catalog.saving(directory, key: hit.key, entry: entry)
        }
    }

    private func perform(_ action: Action) {
        run {
            if case .remove = action {
                guard let focus, let key = keys[focus] else { return }
                catalog = try await catalog.saving(directory, key: key, entry: nil)
                return
            }
            let approvedKey = focus.flatMap { keys[$0] }
            let urls = focus.map { [$0] } ?? media
            var failures = 0, firstError = "", indexed = 0
            for (i,url) in urls.enumerated() {
                try Task.checkCancellation()
                operation = "\(i+1)/\(urls.count) · " + url.lastPathComponent
                let progress: SequenceAutoCaptions.Progress = { p in fraction = (Double(i) + p)/Double(urls.count) }
                progress(0)
                do {
                    let source = try await NLEImport.scan(url)
                    guard let key = source.fingerprint else { throw NLEImport.Failure.invalidMedia }
                    if let original = model.project.sources.first(where: { $0.url == url }),
                       original.fingerprint != key { throw NLEImport.Failure.changed }
                    keys[url] = key
                    var entry = catalog.record.items[key] ?? .init(location: url, duration: source.duration)
                    if key != approvedKey {
                        switch action {
                        case .images where !entry.images.isEmpty:
                            if focus != nil { throw StudioSourceIndex.Issue("Found an existing index for this recording. Repeat to replace it.") }
                            continue
                        case .words, .sidecar:
                            if !entry.words.isEmpty {
                                if focus != nil { throw StudioSourceIndex.Issue("Found saved words for this recording. Repeat to replace them.") }
                                continue
                            }
                        default: break
                        }
                    }
                    entry.location = url
                    switch action {
                    case .remove: return
                    case .sidecar(let file):
                        entry.words = try SequenceText.input(file).map { .init(start: $0.start, end: $0.end, text: $0.text) }
                    case .words:
                        guard let language else { return }
                        entry.words = try await StudioSourceIndex.transcript(source, language: language, progress: progress)
                    case .images:
                        entry.images = try await StudioSourceIndex.images(source, progress: progress)
                    }
                    try await NLEMedia.verify(source)
                    catalog = try await catalog.saving(directory, key: key, entry: entry)
                    indexed += 1
                } catch is CancellationError { throw CancellationError() }
                catch {
                    failures += 1
                    if firstError.isEmpty { firstError = error.localizedDescription }
                }
            }
            issue = failures == 0 ? "" : "\(indexed) indexed · \(failures) skipped · " + firstError
        }
    }

    private func locate(_ hit: StudioSourceIndex.Hit) {
        run {
            guard !model.closed, model.busy == nil else { throw NLEDocument.Failure.conflict }
            let item: NLESource
            if let source = model.project.sources.first(where: { $0.url == hit.url }) { item = source }
            else { item = try await NLEImport.scan(hit.url) }
            try Task.checkCancellation()
            guard item.fingerprint == hit.key, hit.line.end <= item.duration, !model.closed, model.busy == nil else {
                throw NLEImport.Failure.changed
            }
            model.player.pause()
            model.mode = .precision
            model.composing = false
            model.dual = true
            model.guideJump = .edit
            let end = item.isStill == true ? min(hit.line.end, 5 * NLETime.scale) : hit.line.end
            guard hit.line.start < end else { throw NLEImport.Failure.changed }
            model.viewer.open(item, marks: hit.line.start..<end)
            dismiss()
            model.showLibrary = false
        }
    }
}
