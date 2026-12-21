// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NLEExportQueueView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var state = NLEExportQueue.Snapshot()
    @State private var message: String?
    @State private var history = false
    @State private var removeID: UUID?
    private let queue = NLEExportQueue.shared
    private var finished: Int { state.rows.lazy.filter(\.done).count }
    private var pending: Bool { finished < state.rows.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Export Queue").font(.title2.bold())
                Spacer()
                Text("\(finished) of \(state.rows.count) complete").monospacedDigit()
                Button("Finished…") { history = true }
                Button("Done") { dismiss() }.amberPrimary().keyboardShortcut(.defaultAction)
            }
            Text("Each export uses its saved edit. You can close Edit or return to Player while the queue runs.")
                .foregroundStyle(.secondary)
            controls
            if !state.rows.isEmpty {
                ProgressView(value: (Double(finished) + state.fraction) / Double(state.rows.count)).tint(EditSurfaceStyle.accent)
                    .accessibilityLabel("Overall export progress")
            }
            if let problem = message ?? state.error {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).textSelection(.enabled)
            }
            List(state.rows) { row in
                entry(row)
            }
            .listStyle(.inset)
            .overlay {
                if state.rows.isEmpty {
                    ContentUnavailableView("No exports", systemImage: "film.stack",
                                           description: Text("Add an export from Edit to see progress here."))
                }
            }
            HStack {
                if let bytes = state.freeBytes {
                    Text("\(size(bytes)) available at destination")
                }
                Spacer()
                Button("Clear Finished") { run { try await queue.remove() } }
                    .disabled(state.current != nil || finished == 0)
                    .help("Remove completed jobs from this list. Keep exported files.")
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 730, minHeight: 360, idealHeight: 500)
        .background(EditSurfaceStyle.panel).modifier(EditSystemAppearance())
        .task {
            do {
                while !Task.isCancelled {
                    state = try await queue.snapshot()
                    try await Task.sleep(for: .milliseconds(state.current == nil ? 900 : 350))
                }
            } catch is CancellationError {} catch { message = error.localizedDescription }
        }
        .guideSection(state.error != nil ? "queue-recover-a-failed-export" : "queue-monitor-a-batch")
        .sheet(isPresented: $history) { StudioHistoryView().guideSection("finished-verify-a-saved-file") }
        .confirmationDialog("Remove this export job?", isPresented: Binding(
            get: { removeID != nil }, set: { if !$0 { removeID = nil } }
        ), presenting: removeID) { id in
            Button("Remove Job", role: .destructive) { run { try await queue.remove(id) } }
        } message: { _ in
            Text("This removes all remaining files of this job from the queue. Completed copies stay in their folders.")
        }
    }

    private var controls: some View {
        HStack {
            if state.paused {
                Button("Resume", systemImage: "play.fill") { run { try await queue.resume() } }
                    .disabled(!pending || state.current != nil)
                Text(state.current == nil ? "Paused" : "Pausing after this file")
            } else {
                Button("Pause After File", systemImage: "pause.fill") { run { try await queue.pause() } }
                    .disabled(!pending)
            }
            Button("Stop Now", systemImage: "stop.fill") { run { try await queue.stop() } }
                .disabled(state.current == nil)
                .help("Stop the current file. Resume will restart this file only.")
            Spacer()
            if let seconds = state.secondsLeft {
                Text("About \(Int(seconds.rounded(.up))) s left in this file").monospacedDigit()
            }
        }
    }

    private func entry(_ row: NLEExportQueue.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.destination.lastPathComponent).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                Spacer()
                HStack(spacing: 4) {
                    if row.done {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
                    } else if row.error != nil || row.interrupted {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                    }
                    Text(status(row)).monospacedDigit().fontWeight(.semibold)
                }
                .foregroundStyle(EditSurfaceStyle.text)
                if row.done {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([row.destination])
                    }.labelStyle(.iconOnly).help("Show in Finder")
                } else {
                    Menu {
                        Button("Change Destination…") { redirect(row) }
                        Button("Remove Job…") { removeID = row.batch }
                    } label: { Label("Manage export", systemImage: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(state.current != nil)
                }
            }
            HStack {
                Text("\(row.name) · \(NLEExportOptions.Mode(rawValue: row.mode)?.title ?? row.mode)").lineLimit(1)
                Spacer()
                if row.mode != "copy" && row.mode != "remix" {
                    Text("Estimated \(size(row.estimate))")
                }
                if let bytes = row.bytes { Text("Actual \(size(bytes))") }
            }.font(.caption).foregroundStyle(.secondary)
            Text(row.destination.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if let error = row.error, error != state.error { Text(error).font(.caption).foregroundStyle(.orange) }
            if state.current == row.id {
                ProgressView(value: state.fraction).tint(EditSurfaceStyle.accent).accessibilityLabel(row.destination.lastPathComponent)
            }
        }.padding(.vertical, 4)
    }

    private func status(_ row: NLEExportQueue.Row) -> String {
        if row.done { return "Completed" }
        if state.current == row.id { return row.prepared ? "Publishing" : "\(Int(state.fraction * 100))%" }
        if row.interrupted { return "Stopped · Resume to retry" }
        if row.error != nil { return "Failed" }
        return row.prepared ? "Check on resume" : "Queued"
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func redirect(_ row: NLEExportQueue.Row) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: row.destination.pathExtension) ?? .data]
        panel.directoryURL = row.destination.deletingLastPathComponent()
        panel.nameFieldStringValue = row.destination.lastPathComponent
        panel.prompt = "Choose"
        panel.message = "Choose an unused name. No existing files will be replaced."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { try await queue.redirect(row.id, to: url) }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await action()
                message = nil
                state = try await queue.snapshot()
            } catch { message = error.localizedDescription }
        }
    }
}
