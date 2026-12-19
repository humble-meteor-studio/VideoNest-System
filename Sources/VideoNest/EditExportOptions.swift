// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct EditExportOptions: View {
    @ObservedObject var editor: ClipEditor
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ClipExport.Settings
    @State private var summary: String?
    @State private var warning: String?

    init(editor: ClipEditor) {
        self.editor = editor
        _draft = State(initialValue: editor.timeline?.settings ?? .init())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export Options").font(.title3.bold())
            if draft.audioOnly {
                Label("Audio only · M4A", systemImage: "waveform")
                Text("Turn off Save audio only in Clips, picture and sound to choose movie options.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Container", selection: $draft.container) {
                    ForEach(ClipExport.Container.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                Picker("Resolution", selection: $draft.resolution) {
                    ForEach(ClipExport.Resolution.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Always re-encode", isOn: $draft.forceEncoding).tint(EditSurfaceStyle.accent)
                Picker("Encoding quality", selection: $draft.quality) {
                    ForEach(ClipExport.Quality.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                Text("Automatic uses MOV for a MOV first clip and MP4 otherwise. Smaller frames stay at their original size. Quality applies only when re-encoding.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("Current selection").font(.headline)
            Group {
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                } else if let summary {
                    Text(summary)
                } else {
                    ProgressView("Checking output…").controlSize(.small)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 75, alignment: .topLeading)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply") {
                    let settings = draft
                    dismiss()
                    editor.apply { $0.settings = settings }
                }
                .amberPrimary().keyboardShortcut(.defaultAction)
                .disabled(summary == nil || editor.busy != nil)
            }
        }
        .padding(18).frame(width: 408)
        .task(id: draft) {
            summary = nil
            warning = nil
            guard let timeline = editor.timeline, let current = editor.prepared else {
                warning = "Open a clip before choosing export options."
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let clips = timeline.range(timeline.start, timeline.end)
                let plan = try await current.preview(clips, settings: draft)
                try Task.checkCancellation()
                summary = "\(plan.fileExtension.uppercased()) · \(plan.method)\n\(plan.details)"
            } catch {
                if !Task.isCancelled { warning = error.localizedDescription }
            }
        }
    }
}
