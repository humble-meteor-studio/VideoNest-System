// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceGraphicLinks77: View {
    @ObservedObject var model: SequenceEditor
    let time: Int64
    @State private var confirm = false
    @State private var error: String?
    @State private var master: UUID?
    @State private var generation: UInt64 = 0

    private var sources: [NLESequence] {
        model.project.sequences.filter { $0.id != model.sequence.id && !GraphicLinks77.titles($0).isEmpty }
    }
    private var affected: [String] {
        let project = model.project
        let indices = (try? GraphicLinks77.consumers(project, master: model.sequence.id)) ?? []
        return indices.map { project.sequences[$0].name }
    }

    private func edit(_ body: (inout NLEProject, Int) throws -> Void) {
        do {
            guard !model.closed, model.busy == nil else { throw NLEDocument.Failure.conflict }
            var next = model.project
            try body(&next, model.sequenceIndex)
            try model.commit(next)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Link a graphic subsequence").font(.headline)
                Text("Reuse the styled titles from another sequence. Timing starts at the playhead. Positions and sizes adapt to this canvas. Video, audio and captions stay in the source.")
                if let source = sources.first(where: { $0.id == master }) ?? sources.first {
                    Picker("Master", selection: Binding(get: { source.id }, set: { master = $0 })) {
                        ForEach(sources) { Text($0.name).tag($0.id) }
                    }
                    HStack {
                        Button("Link at Playhead") {
                            edit { project, i in
                                _ = try GraphicLinks77.link(&project, index: i, master: source.id, at: time)
                            }
                        }.amberPrimary()
                        Text(SequenceText.timestamp(time)).monospacedDigit()
                        Text("· \(GraphicLinks77.titles(source).count) titles")
                    }
                } else {
                    Text("Add a styled title to a second sequence first.").foregroundStyle(.secondary)
                }
                Divider()
                let groups = GraphicLinks77.groups(model.sequence)
                Text("Linked graphics in this sequence · \(groups.count)").font(.headline)
                ForEach(groups, id: \.group) { link in
                    HStack {
                        let source = model.project.sequences.first { $0.id == link.master }
                        Text(source?.name ?? "Missing master").lineLimit(1)
                        Text(SequenceText.timestamp(link.offset)).monospacedDigit()
                        Spacer()
                        Button("Open Master") { edit { doc, _ in doc.activeSequenceID = link.master } }
                            .disabled(source == nil)
                        Button("Detach Copy") { edit { doc, i in
                            GraphicLinks77.detach(&doc.sequences[i], group: link.group)
                        } }
                    }
                }
                Divider()
                Text("Update from \(model.sequence.name)").font(.headline)
                Text(affected.isEmpty ? "No linked destinations." : "Affected sequences · " + affected.joined(separator: ", "))
                Button("Update All Linked Graphics…") {
                    generation = model.generation
                    confirm = true
                }.disabled(affected.isEmpty)
                if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Replace linked titles in all affected sequences?", isPresented: $confirm) {
            Button("Update All", role: .destructive) {
                edit { project, index in
                    guard generation == model.generation else { throw NLEDocument.Failure.conflict }
                    let source = project.sequences[index].id
                    try GraphicLinks77.refresh(&project, master: source, limit: NLEDocument.markLimit)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Linked copies in \(affected.joined(separator: ", ")) will update together. Detached copies remain independent. Undo restores the previous versions.")
        }
    }
}
