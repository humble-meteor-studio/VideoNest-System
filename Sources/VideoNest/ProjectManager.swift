// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StudioReport: Sendable {
    let file: NLEDocument
    let versions: [URL]
    var missing: [String] = []
    var size: Int64 = 0

    @concurrent static func read(_ url: URL, store: NLEDocumentStore) async throws -> Self {
        let file = try store.inspect(url)
        var report = Self(file: file, versions: try store.versions(for: file.project.id))
        for source in file.project.sources {
            try Task.checkCancellation()
            if let bytes = NLEImport.identity(source.url)?[2] {
                let (sum, overflow) = report.size.addingReportingOverflow(bytes)
                report.size = overflow ? Int64.max : sum
            } else { report.missing.append(source.url.lastPathComponent) }
        }
        return report
    }

    @concurrent func verify() async throws -> [String] {
        var issues = [String]()
        for source in file.project.sources {
            try Task.checkCancellation()
            do { try await NLEMedia.verify(source) }
            catch { issues.append(source.url.lastPathComponent) }
        }
        try Task.checkCancellation()
        return issues
    }
}

private struct ProjectRow: View {
    let store: NLEDocumentStore
    let url: URL
    let favorite: Bool
    @AppStorage("homeHidePreviews") private var hidden = false
    @State private var meta: HomeHistory.Metadata?
    @State private var poster: CGImage?
    var body: some View {
        HStack {
            ZStack {
                Color.black
                if let poster, !hidden {
                    Image(decorative: poster, scale: 1).resizable().scaledToFit()
                } else { Image(systemName: "film").foregroundStyle(.secondary) }
            }.frame(width: 76, height: 48).clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                Text(url.deletingPathExtension().lastPathComponent).font(.headline)
                Text(meta?.description ?? "Loading…").foregroundStyle(.secondary)
                if let date = meta?.date { Text(date.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary) }
            }.lineLimit(1).font(.caption)
            if favorite { Image(systemName: "star.fill").foregroundStyle(EditSurfaceStyle.accent) }
        }.padding(.vertical, 4).help(url.path)
        .task(id: hidden) {
            poster = nil
            let data = await HomeHistory.inspect(url, store: store)
            meta = data
            if !hidden { poster = await HomeHistory.image(data, hero: false) }
        }
    }
}

struct ProjectManager: View {
    let store: NLEDocumentStore
    var current: URL? = nil
    var editor: ClipEditor? = nil
    var newProject: (@MainActor () -> Void)? = nil
    var openProject: (@MainActor () -> Void)? = nil
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("studioBookmarks") private var bookmarks = Data()
    @State private var recent = [URL]()
    @State private var search = ""
    @State private var filter = Filter.recent
    @State private var selection: URL?
    @State private var backup: (source: URL, file: NLEDocument)?
    @State private var report: StudioReport?
    @State private var issue: String?
    @AppStorage("homeHidePreviews") private var hidden = false
    @State private var hero: CGImage?
    @State private var checking = false
    @State private var result: String?
    @State private var saving = false
    private enum Filter: String, CaseIterable { case recent = "Projects", stars = "Favorites", archive = "Archived" }
    private struct Pins: Codable {
        var starred = Set<URL>()
        var archived = Set<URL>()
    }
    private var pins: Pins { (try? JSONDecoder().decode(Pins.self, from: bookmarks)) ?? Pins() }
    private func toggle(_ url: URL, _ key: WritableKeyPath<Pins, Set<URL>>) {
        var updated = pins
        if !updated[keyPath: key].insert(url).inserted { updated[keyPath: key].remove(url) }
        if let data = try? JSONEncoder().encode(updated) { bookmarks = data }
    }
    private var items: [URL] {
        let saved = pins
        var seen = Set<URL>()
        let urls = [current].compactMap { $0 } + recent + saved.starred.union(saved.archived).sorted { $0.path < $1.path }
        return urls.filter { url in
            url.isFileURL && seen.insert(url).inserted &&
            (filter == .archive) == saved.archived.contains(url) &&
            (filter != .stars || saved.starred.contains(url)) &&
            (search.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(search))
        }
    }
    private func launch(_ url: URL) {
        dismiss()
        Task { @MainActor in await Task.yield(); open(url) }
    }
    private func afterDismiss(_ action: @escaping @MainActor () -> Void) {
        dismiss()
        Task { @MainActor in
            await Task.yield()
            action()
        }
    }

    private func duplicate(_ file: NLEDocument, version: URL? = nil, previous: Bool = false, original: URL? = nil) {
        let panel = NSSavePanel()
        panel.title = "Save as Independent Project"
        panel.nameFieldStringValue = (original ?? file.revision.url).deletingPathExtension().lastPathComponent + " Copy.vnedit"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let target = url.pathExtension.lowercased() == NLEDocument.ext ? url : url.appendingPathExtension(NLEDocument.ext)
        saving = true
        let store = store
        Task {
            defer { saving = false }
            do {
                try await Task.detached {
                    let source = try version.map { try store.inspect($0) } ?? file
                    guard let project = previous ? source.previous : source.project, project.id == file.project.id
                    else { throw NLEDocument.Failure.invalid }
                    _ = try store.duplicate(project, to: target)
                }.value
                launch(target)
            } catch { issue = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Projects", systemImage: "square.grid.2x2").font(.title2.bold())
                Spacer()
                TextField("Search projects", text: $search).frame(width: 158)
                if let editor {
                    Button("New Project…") { afterDismiss { editor.requestProject() } }
                    Button("Open Project…") { afterDismiss { editor.chooseProjectTab() } }
                    Button("Use Layout…") { afterDismiss { editor.chooseProjectTab(template: true) } }
                        .help("Use the track layout of an existing project, without its media.")
                } else {
                    if let newProject { Button("New Project…") { afterDismiss(newProject) } }
                    if let openProject { Button("Open Project…") { afterDismiss(openProject) } }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            HStack(spacing: 0) {
                VStack {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).amberControl().padding(10)
                    List(items, id: \.self, selection: $selection) { url in
                        ProjectRow(store: store, url: url, favorite: pins.starred.contains(url))
                            .overlay(alignment: .leading) {
                                if selection == url {
                                    Capsule().fill(EditSurfaceStyle.overlayAccent).frame(width: 3).offset(x: -5)
                                        .allowsHitTesting(false)
                                }
                            }.tag(url)
                    }.listStyle(.sidebar)
                }.frame(width: 324)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let url = selection, items.contains(url) {
                            if let report, report.file.revision.url == url {
                                projectHero(report)
                            }
                            Text(url.deletingPathExtension().lastPathComponent).font(.title2.bold()).lineLimit(2)
                            Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            HStack {
                                Button(pins.starred.contains(url) ? "Unfavorite" : "Favorite") { toggle(url, \.starred) }
                                Button(filter == .archive ? "Unarchive" : "Archive") { toggle(url, \.archived) }
                                    .help("Organize this list only. Files stay in place.")
                            }
                            if let report, report.file.revision.url == url { detail(report) }
                            else if issue == nil { ProgressView() }
                            if let backup, backup.source == url {
                                Divider()
                                Text("Local backup · \(backup.file.revision.savedAt)").font(.headline)
                                Text(backup.file.revision.url.path).font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
                                Text("Restores tracks and edits in a new project. \(backup.file.project.sources.count) media references stay linked. No source files are copied.")
                                    .font(.caption)
                                Button("Restore Backup as Copy…") { duplicate(backup.file, original: url) }
                                    .help("Save the last local backup as a new project. Media must still be available.")
                            }
                            if let issue { Text(issue).foregroundStyle(.orange) }
                        } else {
                            ContentUnavailableView(search.isEmpty ? "No projects here" : "No results",
                                systemImage: "rectangle.stack", description: Text(search.isEmpty ?
                                    "Open or save a project to see it here." : "Try another name or clear the search."))
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }.background(EditSurfaceStyle.panel)
            }
        }.frame(width: 782, height: min(660, max(430, (NSScreen.main?.visibleFrame.height ?? 750) - 108))).background(EditSurfaceStyle.base).modifier(EditSystemAppearance())
            .disabled(saving).interactiveDismissDisabled(saving)
            .task { recent = await HomeHistory.recent(store) }
            .onChange(of: items, initial: true) { _, list in
                if !list.contains(where: { $0 == selection }) { selection = list.first }
            }
            .task(id: selection) {
                report = nil; backup = nil; issue = nil; result = nil; checking = false; hero = nil
                guard let url = selection else { return }
                do {
                    let value = try await StudioReport.read(url, store: store)
                    if !Task.isCancelled { report = value }
                } catch { if !Task.isCancelled { issue = error.localizedDescription } }
                guard !Task.isCancelled else { return }
                let storage = store
                do {
                    if let file = try await Task.detached(operation: { try storage.automaticBackup(for: url) }).value,
                       !Task.isCancelled, report == nil || report?.file.project.id == file.project.id {
                        backup = (url, file)
                    }
                } catch {
                    if !Task.isCancelled {
                        issue = [issue, "The backup could not be verified and was left untouched."].compactMap { $0 }.joined(separator: " ")
                    }
                }
            }
    }

    private func projectHero(_ info: StudioReport) -> some View {
        let project = info.file.project
        let seq = project.sequences.first(where: { $0.id == project.activeSequenceID }) ?? project.sequences[0]
        return VStack(alignment: .leading, spacing: 8) {
            if !hidden {
                ZStack {
                    Color.black
                    if let hero { Image(decorative: hero, scale: 1).resizable().scaledToFit() }
                    else { Label(info.missing.isEmpty ? "No preview" : "Media offline", systemImage: "film").foregroundStyle(.secondary) }
                }
                .frame(height: 164).clipShape(RoundedRectangle(cornerRadius: 9))
                .task(id: info.file.revision.id) {
                    let metadata = await HomeHistory.inspect(info.file.revision.url, store: store)
                    let image = await HomeHistory.image(metadata, hero: true)
                    guard !Task.isCancelled, info.file.revision.id == report?.file.revision.id else { return }
                    hero = image
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(EditSurfaceStyle.time(seq.duration)) · \(ProjectFormat.label(seq.settings))").monospacedDigit()
                    Text(info.file.revision.savedAt).foregroundStyle(.secondary)
                }.font(.callout)
                Spacer()
                Button("Resume") { launch(info.file.revision.url) }.buttonStyle(SetupActionStyle(primary: true))
            }
        }
    }

    @ViewBuilder private func detail(_ info: StudioReport) -> some View {
        let file = info.file, doc = file.project
        let seq = doc.sequences.first(where: { $0.id == doc.activeSequenceID }) ?? doc.sequences[0]
        Divider()
        Text("Sequences  \(doc.sequences.count)   ·   Tracks  \(seq.tracks.count)   ·   Sources  \(doc.sources.count)")
        Text(seq.settings.signal.rawValue).font(.callout)
        Text("\(ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file)) linked media · \(info.missing.count) offline")
            .foregroundStyle(info.missing.isEmpty ? Color.secondary : .orange)
        if !info.missing.isEmpty { Text(info.missing.prefix(3).joined(separator: ", ")).font(.caption) }
        HStack {
            Button(checking ? "Cancel Verification" : "Verify Originals") { checking.toggle() }
            if checking { ProgressView().controlSize(.small) }
        }.id(file.revision.id).task(id: checking) {
            guard checking else { return }
            result = nil
            guard let issues = try? await info.verify(), !Task.isCancelled else { return }
            result = issues.isEmpty ? "All source fingerprints match." :
                "\(issues.count) unverified or changed · " + issues.prefix(3).joined(separator: ", ")
            checking = false
        }
        if let result { Text(result).font(.caption) }
        Divider()
        HStack {
            Button("Duplicate…") { duplicate(file) }
            Menu("Restore as Copy…") {
                if file.previous != nil { Button("Previous Save") { duplicate(file, previous: true) } }
                ForEach(info.versions, id: \.self) { url in
                    Button(String(url.deletingPathExtension().lastPathComponent.dropFirst(37))) { duplicate(file, version: url) }
                }
            }.disabled(info.versions.isEmpty && file.previous == nil)
        }
        Text("Showing saved edits. Duplicate and restore create new projects that reference the same media. Archive only changes this list.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

private extension NLERevision {
    var savedAt: String {
        Date(timeIntervalSince1970: Double(stamp.seconds)).formatted(date: .abbreviated, time: .standard)
    }
}

/// A transient timeline notice can be replaced at any time. Save outcomes
/// instead belong to the tab and the exact revision the disk worker returned.
struct ProjectSaveStatus: View {
    @ObservedObject var model: SequenceEditor
    let editor: ClipEditor
    @State private var visible = false
    @State private var backup: NLERevision?
    @State private var backupIssue: String?
    @State private var reading = false

    private var file: NLEDocument? { model.document }
    private var main: String {
        if model.savingTo != nil { return "Saving…" }
        if model.saveIssue != nil { return "Save failed" }
        if file?.revision.requiresNewFile == true { return model.dirty ? "Edited · Save As" : "Earlier version" }
        if model.dirty { return "Edited" }
        return file == nil ? "New" : "Saved"
    }
    private var draft: String {
        if model.draftIssue != nil { return "Failed" }
        if model.draftPending { return "Pending" }
        if model.project.autoSave == false { return "Off" }
        return model.draftRevision == nil ? "No draft" : "Saved"
    }
    private var local: String {
        guard let file else { return "Awaiting save" }
        if file.revision.requiresNewFile { return "Available after Save As" }
        if file.project.automaticBackup != true { return "Off" }
        if model.retryingBackup { return "Retrying…" }
        if file.backupWarning != nil { return "Failed" }
        if reading { return "Checking…" }
        if backupIssue != nil { return "Unavailable" }
        guard let backup else { return "No copy" }
        return backup.checksum == file.revision.checksum ? "Current" : "Earlier save"
    }
    private var warning: Bool {
        model.saveIssue != nil || model.draftIssue != nil || file?.backupWarning != nil || backupIssue != nil
    }
    private var label: String {
        if file?.backupWarning != nil { return "Backup failed" }
        if model.draftIssue != nil { return "Draft failed" }
        if backupIssue != nil { return "Check backup" }
        if model.audioSaveNote != nil, model.saveIssue == nil, model.savingTo == nil { return "Audio pending" }
        return main
    }

    var body: some View {
        let icon = warning ? "exclamationmark.triangle.fill" : (model.audioSaveNote == nil ? "doc.badge.clock" : "waveform.badge.exclamationmark")
        Button { visible.toggle() } label: {
            ViewThatFits(in: .horizontal) {
                if model.audioSaveNote != nil && !warning {
                    Label("\(main) · Audio pending", systemImage: icon).fixedSize()
                }
                Label(label, systemImage: icon).fixedSize()
                Image(systemName: icon)
            }
            .foregroundStyle(warning || model.audioSaveNote != nil ? Color.orange : .secondary)
            .frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Project \(main). Draft \(draft). Backup \(local). \(model.audioSaveNote ?? "") Show save details.")
        .help(file?.backupWarning ?? model.draftIssue ?? model.saveIssue ?? model.audioSaveNote ?? "Project, draft and backup details")
        .guideOverlay(visible ? "projects-save-a-version-before-a-big-change" : "")
        .popover(isPresented: $visible) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Save details").font(.headline)
                entry("Project", main, file?.revision, model.savingTo, model.saveIssue)
                if let note = model.audioSaveNote {
                    Text(note).foregroundStyle(.orange)
                    Text("Only applied audio settings are saved. Apply pending changes before saving to include them.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button("Apply All Audio Changes") {
                        if model.applyAudio(model.audioDrafts.targets) { visible = false }
                    }.disabled(model.busy != nil)
                }
                Divider()
                entry("Auto-saved draft", draft, model.draftRevision, editor.sequenceStore.recovery, model.draftIssue)
                Divider()
                entry("Local backup", local, backup,
                      file.map { editor.sequenceStore.backupURL(for: $0.revision.url) }, file?.backupWarning ?? backupIssue)
                if file?.revision.requiresNewFile == true {
                    Text("Save As creates a new project file and keeps the original available for earlier versions.")
                } else if file?.project.automaticBackup == true && (file?.backupWarning != nil || backup?.checksum != file?.revision.checksum) {
                    Button("Retry Backup") { model.retryBackup() }
                        .disabled(model.busy != nil || model.retryingBackup || reading)
                        .help("Copy the last committed version. Unsaved changes stay in this tab.")
                }
                Text("Copies preserve edits and links. Source media stays in place. Restore a backup as a new project in Projects.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Save As…") { visible = false; model.save(asNew: true) }
                    Spacer()
                    Button("Save Project") { visible = false; model.save(asNew: false) }
                        .buttonStyle(SetupActionStyle(primary: true))
                }.disabled(model.busy != nil)
            }.padding(16).frame(width: 380).background(EditSurfaceStyle.panel)
        }
        .task(id: Lookup(revision: file?.revision.id, retrying: model.retryingBackup, open: visible)) {
            backup = nil
            backupIssue = nil
            reading = false
            guard let file, file.project.automaticBackup == true, !model.retryingBackup, !file.revision.requiresNewFile else { return }
            reading = true
            let store = editor.sequenceStore
            do {
                let copy = try await Task.detached { try store.automaticBackup(for: file.revision.url)?.revision }.value
                guard !Task.isCancelled else { return }
                if copy?.projectID == file.project.id { backup = copy }
                if copy?.checksum != file.revision.checksum { backupIssue = "No matching backup for the last save." }
            } catch {
                guard !Task.isCancelled else { return }
                backupIssue = error.localizedDescription
            }
            reading = false
        }
    }

    private struct Lookup: Equatable {
        let revision: UUID?
        let retrying: Bool
        let open: Bool
    }

    private func entry(_ title: String, _ state: String, _ revision: NLERevision?, _ fallback: URL?, _ issue: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Text(state).foregroundStyle(issue == nil ? Color.secondary : .orange)
            }
            if let date = revision?.savedAt { Text(date).font(.caption.monospacedDigit()) }
            if let url = revision?.url ?? fallback {
                Text(url.path).lineLimit(2).truncationMode(.middle).help(url.path)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
