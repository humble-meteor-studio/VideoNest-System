// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StudioNote: Codable, Identifiable {
    var id = UUID()
    let sequence: UUID
    let clip: UUID
    let source: UUID
    let tick: Int64
    let text: String
    var resolved = false
    var revision: String?
    var explicitClip: Bool?

    init?(_ sequence: NLESequence, at position: Int64, text: String) {
        guard let clip = sequence.tracks.lazy.filter({ $0.kind == .video && $0.hidden != true })
            .flatMap(\.clips).last(where: { $0.localTime(at: position) != nil }),
              let tick = clip.sourceTime(at: position) else { return nil }
        self.sequence = sequence.id
        self.clip = clip.id
        self.source = clip.sourceID
        self.tick = tick
        self.text = text
        self.revision = text.isEmpty ? nil : (try? NLEExportQueue.contentID(sequence))
    }
    func matches(_ other: NLESequence) -> [Int64] {
        let clips = other.tracks.filter { $0.kind == .video && $0.hidden != true }.flatMap(\.clips)
        let pinned = explicitClip == true && other.id == sequence
        let candidates = clips.filter { (!pinned || $0.id == clip) && $0.sourceID == source && ($0.sourceIn..<$0.sourceOut).contains(tick) }
        return candidates.compactMap { clip in
            var lo = clip.start, hi = clip.end
            while lo < hi {
                let p = lo + (hi - lo) / 2
                guard let stamp = clip.sourceTime(at: p) else { return nil }
                if clip.reverse == true ? stamp > tick : stamp < tick { lo = p + 1 } else { hi = p }
            }
            return lo < clip.end ? lo : nil
        }
    }
}

struct StudioCompare: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @StateObject private var second = NLEPlayback()
    @State private var other: UUID?
    @State private var text = ""
    @State private var status = ""
    @State private var alternatives = [Int64]()
    @State private var versions = [URL]()
    @State private var snapshot: NLEProject?
    @State private var snapshotName = ""
    private var selected: NLESequence? {
        (snapshot ?? model.project).sequences.first { $0.id == other }
    }
    private func show(_ tick: Int64) {
        guard let selected else { return }
        second.load(snapshot ?? model.project, sequenceID: selected.id, at: tick)
        status = "B · " + SequenceText.timestamp(tick)
        alternatives = []
    }
    private func compare() {
        second.shutdown()
        alternatives = []
        guard let anchor = StudioNote(model.sequence, at: model.player.position, text: ""), let selected else {
            status = "Choose a version and a visible scene in A."
            return
        }
        let matches = anchor.matches(selected)
        if matches.count == 1 { show(matches[0]) }
        else {
            alternatives = matches
            status = matches.isEmpty ? "This scene is absent from B." : "Scene reused in B. Choose the matching occurrence."
        }
    }
    private var controls: some View {
        HStack {
            Text("Compare Versions").font(.title2.bold())
            Spacer()
            Menu("B · " + (snapshot == nil ? selected?.name ?? "Choose" : snapshotName)) {
                ForEach(model.project.sequences.filter { $0.id != model.sequence.id }) { seq in
                    Button(seq.name) { snapshot = nil; other = seq.id; compare() }
                }
                Divider()
                ForEach(versions, id:\.self) { url in
                    Button(url.lastPathComponent) {
                        do {
                            let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
                            let doc = try store.inspect(url).project
                            snapshot = doc
                            snapshotName = url.lastPathComponent
                            other = doc.activeSequenceID ?? doc.sequences.first?.id
                            compare()
                        } catch { status = error.localizedDescription }
                    }
                }
            }.frame(maxWidth: 250)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }
    var body: some View {
        VStack(alignment: .leading) {
            controls
            HStack {
                StudioPreview(player: model.player)
                StudioPreview(player: second)
            }.frame(height: 208)
            HStack {
                Button("−1 frame") { model.player.seek(max(0, model.player.position - model.tick)); compare() }
                Button("+1 frame") { model.player.seek(model.player.position + model.tick); compare() }
                Button("Match Scene") { compare() }
                Text(status).lineLimit(2)
                if !alternatives.isEmpty {
                    Menu("Choose B") {
                        ForEach(alternatives,id:\.self) { tick in Button(SequenceText.timestamp(tick)) { show(tick) } }
                    }.fixedSize()
                }
            }
            Text("A · \(model.sequence.name) · \(SequenceText.timestamp(model.player.position))")
            HStack {
                TextField("Note at this frame in A", text: $text)
                Button("Add Note") {
                    if let note = StudioNote(model.sequence, at: model.player.position, text: text) {
                        model.studioMemory.notes.append(note)
                        text = ""
                    } else { status = "Select a visible scene first." }
                }.disabled(text.isEmpty)
            }
            List {
                ForEach($model.studioMemory.notes) { $note in
                    if note.sequence == model.sequence.id {
                        let matches = note.matches(model.sequence)
                        HStack {
                            Toggle(note.text, isOn: $note.resolved)
                            if let revision = note.revision {
                                Text(String(revision.prefix(7))).font(.caption.monospaced())
                                    .foregroundStyle(.secondary).help("Source revision " + revision)
                            }
                            Spacer()
                            if matches.count == 1 {
                                Button(SequenceText.timestamp(matches[0])) { model.player.seek(matches[0]); compare() }
                            } else {
                                Text("Unresolved")
                                if !matches.isEmpty {
                                    Menu("Inspect Occurrence") {
                                        ForEach(Array(matches.enumerated()), id: \.offset) { _, stamp in
                                            Button(SequenceText.timestamp(stamp)) { model.player.seek(stamp); compare() }
                                        }
                                    }.fixedSize()
                                }
                                Button("Re-anchor Here") {
                                    if var new = StudioNote(model.sequence, at: model.player.position, text: note.text) {
                                        new.explicitClip = true
                                        new.id = note.id
                                        new.resolved = note.resolved
                                        note = new
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }.frame(width: 780,height: 470).padding(18)
        .onAppear {
            let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
            versions = (try? store.versions(for: model.project.id)) ?? []
            other = model.project.sequences.first { $0.id != model.sequence.id }?.id
            compare()
        }
        .onDisappear { second.shutdown(); model.storeStudioPage() }
    }
}
