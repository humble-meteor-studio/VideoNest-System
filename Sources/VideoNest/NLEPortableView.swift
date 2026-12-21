// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct NLEPortableView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var project: NLEProject
    @State private var items = [NLEPortable.Item]()
    @State private var selected = Set<UUID>()
    @State private var writePlan: NLEPortable.Plan?
    @State private var folder: URL?
    @State private var free: Int64?
    @State private var message: String?
    @State private var result: URL?
    @State private var progress = 0.0
    @State private var operation: Task<Void, Never>?
    @State private var preparing: Task<Void, Never>?

    init(model: SequenceEditor) {
        var copy = model.project
        copy.playhead = model.player.position
        _project = State(initialValue: copy)
    }

    private var omittedLUTs: [String] {
        let clips = project.sequences.flatMap(\.tracks).flatMap(\.clips)
        return Array(Set(clips.compactMap { clip -> String? in
            guard let cube = clip.adjustments?.cube, !cube.allowPortable || cube.rgba == nil else { return nil }
            return cube.name
        })).sorted()
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func update() {
        preparing?.cancel()
        writePlan = nil
        message = nil
        let selection = selected
        preparing = Task {
            do {
                let plan = try await NLEPortable.prepare(project, selected: selection)
                try Task.checkCancellation()
                writePlan = plan
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose a location for a new project folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Location"
        guard panel.runModal() == .OK, let location = panel.url else { return }
        folder = location
        free = try? NLEPortable.freeSpace(location)
        update()
    }

    @State private var name = "VideoNest Project"
    private var validName: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            NLEVariant.valid(path: [name]) && !name.hasPrefix(".") && name.utf8.count <= 255
    }
    private func collect() {
        guard let writePlan, let folder, validName else { return }
        let target = folder.appendingPathComponent(name, isDirectory: true)
        progress = 0
        message = nil
        operation = Task {
            defer { operation = nil }
            do {
                result = try await NLEPortable.collect(writePlan, to: target, progress: { fraction in
                    Task { @MainActor in progress = fraction }
                })
            } catch is CancellationError {
                message = "Copy canceled. No project was published."
            } catch { message = error.localizedDescription }
        }
    }

    private func row(_ item: NLEPortable.Item) -> some View {
        HStack {
            Toggle(isOn: Binding(get: { selected.contains(item.id) }, set: { chosen in
                if chosen { selected.insert(item.id) }
                else {
                    selected.remove(item.id)
                    for child in items where child.parent == item.id { selected.remove(child.id) }
                }
                update()
            })) {
                Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }
            .amberControl().disabled(item.required || !item.available || !(item.parent.map(selected.contains) ?? true))
            .help(item.url.path)
            .padding(.leading, item.parent == nil ? 0 : 20)
            Spacer()
            Text(item.required ? "Required" : item.kind).foregroundStyle(.secondary)
            if let bytes = item.bytes, item.available { Text(size(bytes)) }
            else { Text(item.bytes == nil ? "Missing" : "Unverified").foregroundStyle(.orange) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Collect Project Media").font(.title2.bold())
            if let result {
                Text("Verified all selected files with SHA-256.")
                Text("Move the whole folder together. Open Project.vnedit to start a new editable copy. See Handoff.txt for dependencies.")
                Text(result.path).textSelection(.enabled)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                    Spacer()
                    Button("Done") { dismiss() }.amberPrimary().keyboardShortcut(.defaultAction)
                }
            } else {
                Group {
                    let units = project.sequences.flatMap(\.tracks).flatMap(\.clips).compactMap { $0.audio?.studio?.insert?.name }
                    if !units.isEmpty {
                        Text("Audio Units to install locally: " + Set(units).sorted().joined(separator: ", ")).foregroundStyle(.orange)
                    }
                    Text("All sequences, titles and marks are included. Sources used by clips or marks are required.")
                    if !omittedLUTs.isEmpty {
                        Text("LUTs requiring a local copy after transfer: " + omittedLUTs.joined(separator: ", "))
                            .foregroundStyle(.orange).lineLimit(3).help(omittedLUTs.joined(separator: "\n"))
                    }
                    List(items) { item in row(item) }.frame(height: 190)
                    HStack {
                        Button("Choose Location…", action: choose)
                        Text(folder?.path ?? "No location selected").lineLimit(1).truncationMode(.middle)
                    }
                    TextField("New folder", text: $name)
                    HStack {
                        if let writePlan { Text("\(writePlan.files.count) files · \(size(writePlan.bytes)) required") }
                        else {
                            let total = items.filter { selected.contains($0.id) }.reduce(Int128(0)) { $0 + Int128($1.bytes ?? 0) }
                            Text("\(size(Int64(clamping: total))) of known media")
                        }
                        Spacer()
                        if let free { Text("\(size(free)) available") }
                    }
                }.disabled(operation != nil)
                if let operation {
                    ProgressView("Copying and verifying…", value: progress).tint(EditSurfaceStyle.accent)
                    HStack { Spacer(); Button("Stop Copy") { operation.cancel() }.keyboardShortcut(.cancelAction) }
                } else {
                    if let message { Text(message).foregroundStyle(.orange) }
                    if let free, let writePlan, free < writePlan.bytes {
                        Text("Insufficient space on this volume.").foregroundStyle(.orange)
                    }
                    HStack {
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Collect", action: collect).amberPrimary().keyboardShortcut(.defaultAction)
                            .disabled(!validName || folder == nil || writePlan == nil ||
                                      (free ?? 0) < (writePlan?.bytes ?? 0))
                    }
                }
            }
        }
        .padding(22).frame(width: 580)
        .interactiveDismissDisabled(operation != nil)
        .task {
            do {
                items = try await NLEPortable.inventory(project)
                for item in items where item.required || (item.available && (item.parent.map(selected.contains) ?? true)) {
                    selected.insert(item.id)
                }
                update()
            } catch { message = error.localizedDescription }
        }
        .onDisappear { preparing?.cancel(); operation?.cancel() }
    }
}
