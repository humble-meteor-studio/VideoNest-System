// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ArchiveLibraryView: View {
    let open: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("librarySelection.v1") private var saved = Data()
    @State private var selection = LibrarySelection()
    @State private var job: Task<Void, Never>?
    @State private var paused = false
    @State private var message = ""
    @State private var fraction: Double?
    @State private var files = [URL]()
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Archive Library").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Choose folders to index on this Mac. Only metadata and small previews are stored. Scanning leaves your files untouched.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                folderList("Folders", paths: $selection.roots)
                Toggle("Include subfolders", isOn: $selection.recursive).amberControl()
                Toggle("Skip archive folders", isOn: $selection.skipArchives).amberControl()
                folderList("Excluded folders", paths: $selection.exclusions)
            }.disabled(job != nil)
            Divider()
            if job != nil {
                HStack {
                    if let fraction { ProgressView(value: fraction) }
                    else { ProgressView().controlSize(.small) }
                    Button(paused ? "Resume" : "Pause") {
                        paused.toggle()
                        Task { await ArchiveIndex.shared.setPaused(paused) }
                    }
                    Button("Cancel") { job?.cancel() }
                }
            }
            if !message.isEmpty { Text(message).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Clear Index…", role: .destructive) { confirmingClear = true }
                Spacer()
                Button("Rebuild") { start(rebuild: true) }.disabled(selection.roots.isEmpty)
                Button("Update Index") { start(rebuild: false) }.amberPrimary(emphasized: files.isEmpty).disabled(selection.roots.isEmpty)
                Button("Open Results") {
                    let result = files
                    dismiss()
                    open(result)
                }.disabled(files.isEmpty).amberPrimary()
            }.disabled(job != nil)
        }
        .padding(22)
        .frame(width: 560)
        .onAppear {
            if let settings = try? JSONDecoder().decode(LibrarySelection.self, from: saved) { selection = settings }
        }
        .onChange(of: selection) {
            files = []
            message = ""
            saved = (try? JSONEncoder().encode(selection)) ?? Data()
        }
        .onDisappear { job?.cancel() }
        .confirmationDialog("Clear local index, saved folders and previews?", isPresented: $confirmingClear) {
            Button("Clear Index", role: .destructive) {
                job = Task {
                    defer { job = nil }
                    do {
                        try await ArchiveIndex.shared.clear()
                        files = []
                        selection = LibrarySelection()
                        saved = Data()
                        message = "Index cleared."
                    } catch { message = error.localizedDescription }
                }
            }
        }
    }

    private func folderList(_ title: String, paths: Binding<[URL]>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Add…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK {
                        for url in panel.urls where !paths.wrappedValue.contains(url) { paths.wrappedValue.append(url) }
                    }
                }
            }
            if !paths.wrappedValue.isEmpty {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(paths.wrappedValue, id: \.self) { url in
                            HStack {
                                Text(url.path).lineLimit(1).truncationMode(.middle).help(url.path)
                                Spacer()
                                Button { paths.wrappedValue.removeAll { $0 == url } } label: {
                                    Label("Remove Folder", systemImage: "minus.circle").labelStyle(.iconOnly)
                                }.buttonStyle(.borderless)
                            }
                        }
                    }
                }.frame(height: min(84, CGFloat(paths.wrappedValue.count * 24)))
            }
        }
    }

    private func start(rebuild: Bool) {
        files = []
        message = "Looking for files…"
        fraction = nil
        paused = false
        job = Task(priority: .utility) {
            defer { job = nil }
            do {
                let result = try await ArchiveIndex.shared.scan(selection, rebuild: rebuild) { done, total in
                    if done == 0 { message = "Looking for files… \(total.formatted()) found" }
                    else {
                        fraction = Double(done) / Double(total)
                        message = "Indexed \(done.formatted()) of \(total.formatted())"
                    }
                }
                try Task.checkCancellation()
                files = result.files
                message = "\(files.count.formatted()) files found."
                if result.inaccessible > 0 { message += " \(result.inaccessible) folders unavailable." }
                if result.unprobed > 0 { message += " Metadata unavailable for \(result.unprobed) files." }
            } catch is CancellationError { message = "Scanning cancelled." }
            catch { message = error.localizedDescription }
        }
    }
}
