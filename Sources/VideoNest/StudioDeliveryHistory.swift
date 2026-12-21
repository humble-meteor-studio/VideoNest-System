// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StudioHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    var project: NLEProject?
    @State private var revisions = [UUID: String]()
    @State private var records = [NLEExportQueue.Delivery]()
    @State private var feedback = [UUID: String]()
    @State private var error: String?
    @State private var confirm = false
    @State private var checking: UUID?
    @State private var mismatches = Set<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Finished", systemImage: "checkmark.seal").font(.title2.bold())
                Spacer()
                if project == nil {
                    Button("Clear History…") { confirm = true }.disabled(records.isEmpty || checking != nil)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).amberPrimary()
            }
            Text("Each receipt belongs to one export. Verify compares the file with the original receipt.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.orange) }
            List(records) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(record.url.lastPathComponent).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        Button("Verify") { verify(record) }.disabled(checking != nil)
                        Button("Reveal", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([record.url])
                        }.labelStyle(.iconOnly).help("Show in Finder")
                    }
                    Text("\(record.scopeLabel) · \(record.name) · \(record.profile) · \(record.date.formatted())")
                    if project != nil {
                        Text(revisions[record.sequenceID] == record.revision ? "Current edit" : "Earlier or unavailable edit")
                            .font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    Text("Revision \(record.revision.prefix(12)) · " + record.ranges.map {
                        EditSurfaceStyle.time($0.lowerBound) + " – " + EditSurfaceStyle.time($0.upperBound)
                    }.joined(separator: ", ")).monospacedDigit().lineLimit(2)
                    let present = record.stillPresent
                    let failed = !present || mismatches.contains(record.id)
                    Text(failed ? "File changed or unavailable" : (feedback[record.id] ?? "Completed · verified at export"))
                        .foregroundStyle(failed ? Color.orange : EditSurfaceStyle.accent)
                    Text(record.url.path).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }.font(.callout).padding(.vertical, 6)
            }.overlay {
                if records.isEmpty { ContentUnavailableView("No finished exports", systemImage: "film.stack") }
            }
        }.padding().frame(width: 650, height: 440)
        .modifier(EditSystemAppearance())
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            feedback = [:]
        }
        .task {
            do {
                records = try await NLEExportQueue.shared.deliveries(for: project?.id)
                if let project {
                    let ids = Set(records.map(\.sequenceID))
                    revisions = await Task.detached(priority: .utility) {
                        var result: [UUID: String] = [:]
                        for seq in project.sequences where ids.contains(seq.id) {
                            result[seq.id] = try? NLEExportQueue.editID(project, seq)
                        }
                        return result
                    }.value
                }
            }
            catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("Clear all delivery receipts? Files and queued jobs will be kept.", isPresented: $confirm) {
            Button("Clear History", role: .destructive) {
                Task {
                    do { try await NLEExportQueue.shared.clearDeliveries(); records = [] }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func verify(_ item: NLEExportQueue.Delivery) {
        mismatches.remove(item.id)
        checking = item.id
        feedback[item.id] = "Checking file…"
        Task {
            let valid = (try? await item.verify()) == true
            feedback[item.id] = valid ? "File matches receipt · \(Date.now.formatted())" : "File changed or unavailable"
            if !valid { mismatches.insert(item.id) }
            checking = nil
        }
    }
}
