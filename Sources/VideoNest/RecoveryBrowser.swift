// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct RecoveryItem: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case quick = "Quick Edit draft", studio = "Studio draft", backup = "Studio backup"
    }
    let id: URL
    let kind: Kind
    let title: String
    let date: Date
    let stamp: [Int64]

    @concurrent static func discover(store: NLEDocumentStore, quick: URL) async -> ([Self], [String]) {
        var items = [Self](), problems = [String]()
        for kind in [Kind.quick, .studio, .backup] {
            do {
                let urls: [URL]
                switch kind {
                case .studio: urls = try store.drafts()
                case .backup: urls = try store.backupFiles()
                case .quick:
                    urls = try FileManager.default.contentsOfDirectory(at: quick, includingPropertiesForKeys: nil,
                        options: .skipsHiddenFiles).filter { $0.pathExtension == EditProject.ext }
                }
                for url in urls {
                    if Task.isCancelled { return ([], []) }
                    do {
                        guard let stamp = NLEImport.identity(url) else { throw EditProject.invalid }
                        let title: String
                        if kind == .quick {
                            let timeline = try await EditProject.readOffline(url).timeline
                            title = timeline.clips.first?.url.deletingPathExtension().lastPathComponent ?? "Untitled"
                        } else {
                            let project = try store.inspect(url).project
                            title = (project.sequences.first { $0.id == project.activeSequenceID } ?? project.sequences.first)?.name ?? "Untitled"
                        }
                        let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                        guard NLEImport.identity(url) == stamp else { throw EditProject.invalid }
                        items.append(.init(id: url, kind: kind, title: title, date: date ?? .distantPast, stamp: stamp))
                    } catch { problems.append(url.lastPathComponent + " · " + error.localizedDescription) }
                }
            } catch { problems.append(kind.rawValue + " · " + error.localizedDescription) }
        }
        return (items.sorted { $0.date > $1.date }, problems)
    }

    private func check() throws {
        guard NLEImport.identity(id) == stamp else { throw NLEDocument.Failure.conflict }
    }

    @concurrent func status(_ store: NLEDocumentStore) async throws -> String {
        try check()
        let count: Int
        if kind == .quick {
            count = try await EditProject.readOffline(id).unavailableSources().count
        } else {
            var missing = 0
            for source in try store.inspect(id).project.sources {
                try Task.checkCancellation()
                do { try await NLEMedia.verify(source) } catch { missing += 1 }
            }
            count = missing
        }
        try check()
        return count == 0 ? "No missing originals detected" : "\(count) missing or changed · You can still recover a copy."
    }

    @concurrent func restore(_ store: NLEDocumentStore, to url: URL) async throws {
        try check()
        guard !EditDraft.contains(url), !FileManager.default.fileExists(atPath: url.path) else {
            throw NLEDocument.Failure.conflict
        }
        if kind == .quick {
            let edit = try await EditProject.readOffline(id)
            try check()
            try await edit.saveOfflineCopy(to: url)
        } else {
            let project = try store.inspect(id).project
            try check()
            _ = try store.duplicate(project, to: url)
        }
    }
}

struct RecoveryBrowser: View {
    let store: NLEDocumentStore
    let finish: (URL?) -> Void
    @State private var items = [RecoveryItem]()
    @State private var issues = [String]()
    @State private var selection: URL?
    @State private var loading = true
    @State private var saving = false
    @State private var status = ""
    @State private var problem: String?
    private var selected: RecoveryItem? { items.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recover Edit").font(.title2.bold())
            Text("Open a new copy. Your drafts, backups and originals stay in place.")
            List(items, selection: $selection) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text(item.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                }.tag(item.id).help(item.id.path)
            }.overlay {
                if loading { ProgressView() }
                else if items.isEmpty { Text("No readable drafts or backups found.") }
            }.disabled(saving)
            if !issues.isEmpty {
                Text("\(issues.count) unavailable · \(issues[0])").foregroundStyle(.orange).lineLimit(2)
                    .help(issues.joined(separator: "\n"))
            }
            Text(problem ?? status).lineLimit(2).help(problem ?? status)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button(saving ? "Restoring…" : "Recover as Copy…") { restore() }
                    .amberPrimary().keyboardShortcut(.defaultAction).disabled(selected == nil)
            }.disabled(saving)
        }
        .padding(20).frame(width: 580, height: 420)
        .background(EditSurfaceStyle.panel).modifier(EditSystemAppearance())
        .task {
            do {
                (items, issues) = await RecoveryItem.discover(store: store, quick: try EditDraft.directory())
                selection = items.first?.id
            } catch { problem = error.localizedDescription }
            loading = false
        }
        .task(id: selection) {
            guard let selected else { status = ""; return }
            problem = nil
            status = "Checking originals…"
            do {
                let text = try await selected.status(store)
                if !Task.isCancelled { status = text }
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }

    private func restore() {
        guard !saving, let selected else { return }
        let picker = NSSavePanel()
        picker.allowedContentTypes = [UTType(filenameExtension: EditProject.ext) ?? .data]
        picker.nameFieldStringValue = selected.title.replacingOccurrences(of: "/", with: "-") + " Recovered.vnedit"
        picker.message = "Choose a new name. Existing projects cannot be overwritten."
        guard picker.runModal() == .OK, let url = picker.url else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await selected.restore(store, to: url)
                finish(url)
            } catch { problem = error.localizedDescription }
        }
    }
}
