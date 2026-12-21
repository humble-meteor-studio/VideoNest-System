// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

struct StudioCard: Identifiable, Sendable {
    let id = UUID()
    let item: SequenceLibrary.Item
    var range: Range<Double>?
    var label: String
    init(item: SequenceLibrary.Item, range: Range<Double>? = nil, label: String? = nil) {
        self.item = item
        self.range = range
        self.label = label ?? item.name
    }
    init(source: NLESource) {
        self.init(item: SequenceLibrary.Item(id: source.id, url: source.url, identity: try? MediaIdentity(source.url), fingerprint: source.fingerprint))
    }

    /// Build a value first. Only the final transaction enters undo history.
    @concurrent static func assemble(_ cards: [Self], project: NLEProject, index: Int, newSequence: Bool,
                                     routing: NLETrackRouting, motion: Bool) async throws -> NLEProject {
        guard !cards.isEmpty, cards.count <= NLEDocument.clipLimit else { throw NLEDocument.Failure.capacity }
        var result = project
        var position = index
        if newSequence {
            let input = result.sequences[index]
            let fresh = NLESequence(name: "Storyboard \(result.sequences.count + 1)", settings: input.settings,
                tracks: input.tracks.map { NLETrack(name: $0.name, kind: $0.kind) })
            result.sequences.append(fresh)
            result.activeSequenceID = fresh.id
            position = result.sequences.count - 1
        }
        let existing = Set(result.sequences[position].tracks.flatMap(\.clips).map(\.id))
        for card in cards {
            try Task.checkCancellation()
            result = try await SequenceLibrary.append(card.item, range: card.range, name: card.label,
                to: result, sequence: position, layer: 1, routing: newSequence ? NLETrackRouting() : routing)
        }
        if motion {
            var sequence = result.sequences[position]
            let images = Set(result.sources.filter { $0.isStill == true }.map(\.id))
            for row in sequence.tracks.indices where sequence.tracks[row].kind == .video {
                for index in sequence.tracks[row].clips.indices {
                    let clip = sequence.tracks[row].clips[index]
                    guard !existing.contains(clip.id), images.contains(clip.sourceID) else { continue }
                    sequence.tracks[row].clips[index] = try StillMotion(preset: .closer, panelWidth: Double(sequence.settings.width))
                        .applying(to: clip, step: sequence.settings.frameDuration ?? 1)
                }
            }
            result.sequences[position] = sequence
        }
        guard cards.allSatisfy({ $0.item.available }) else { throw NLEImport.Failure.changed }
        try NLEDocument.validate(result)
        return result
    }
}

extension SequenceEditor {
    func commitBoard(_ cards: [StudioCard], newSequence: Bool, motion: Bool = false) {
        guard !cards.isEmpty, busy == nil, !closed else { return }
        if !newSequence {
            let known = Set(project.sources.filter { used.contains($0.id) }.map(\.url))
            if cards.contains(where: { known.contains($0.item.url) }) {
                let confirm = NSAlert()
                confirm.messageText = "Insert previously used media?"
                confirm.informativeText = "At least one selected source already appears in this sequence. Inserting again adds another occurrence."
                confirm.addButton(withTitle: "Cancel")
                confirm.addButton(withTitle: "Insert Again")
                guard confirm.runModal() == .alertSecondButtonReturn else { return }
            }
        }
        let revision = generation
        busy = "Preparing selected scenes…"
        work = Task {
            defer { busy = nil }
            do {
                let value = try await StudioCard.assemble(cards, project: project, index: sequenceIndex,
                                                         newSequence: newSequence, routing: routing, motion: motion)
                try await commitImport(value, baseline: revision)
                libraryPicked = []
                storyboard = []
                showLibrary = false
                guideJump = .edit
            } catch is CancellationError {} catch { report(error) }
        }
    }
}

struct StudioBoard: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = NLEPlayback()
    @State private var motion = false
    @State private var preparing = false
    @State private var issue: String?
    @State private var task: Task<Void,Never>?

    private func stop() { task?.cancel(); preview.shutdown(); preparing = false }
    private func play() {
        let cards = model.storyboard
        task?.cancel()
        preparing = true
        issue = nil
        task = Task {
            defer { if !Task.isCancelled { preparing = false } }
            do {
                let project = try await StudioCard.assemble(cards, project: model.project, index: model.sequenceIndex,
                    newSequence: true, routing: model.routing, motion: motion)
                try Task.checkCancellation()
                guard let id = project.activeSequenceID else { return }
                preview.load(project, sequenceID: id, at: 0)
                preview.play()
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }
    private func insert(_ fresh: Bool) {
        stop()
        let cards = model.storyboard
        dismiss()
        Task { @MainActor in
            await Task.yield()
            model.commitBoard(cards, newSequence: fresh, motion: motion)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Storyboard · \(model.storyboard.count) scenes").font(.title2.bold())
                Spacer()
                Button("Add References…") { dismiss(); model.guideJump = .media }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                List {
                    ForEach(Array(model.storyboard.enumerated()), id: \.element.id) { index, card in
                        HStack {
                            Text("\(index+1)").monospacedDigit()
                            StudioCardImage(card: card)
                            Text(card.label).lineLimit(1).help(card.item.url.path)
                            Spacer()
                            Button("Earlier", systemImage: "chevron.up") {
                                stop(); model.storyboard.swapAt(index,index-1)
                            }.disabled(index == 0)
                            Button("Later", systemImage: "chevron.down") {
                                stop(); model.storyboard.swapAt(index,index+1)
                            }.disabled(index + 1 >= model.storyboard.count)
                            Button("Remove from board", systemImage: "minus.circle") {
                                stop(); model.storyboard.remove(at: index)
                            }
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                VStack {
                    StudioPreview(player: preview).frame(width: 290, height: 185)
                    if preparing { ProgressView() }
                    if let issue { Text(issue).foregroundStyle(.orange) }
                    if model.storyboard.contains(where: { $0.item.image }) {
                        Toggle("Ken Burns on photos", isOn: $motion).onChange(of: motion) { stop() }
                    }
                    Button(preparing || preview.playing ? "Stop" : "Preview Order") {
                        if preparing || preview.playing { stop() } else { play() }
                    }.disabled(model.storyboard.isEmpty)
                }.frame(width: 300)
            }
            HStack {
                Text("Insert the ordered selection in one undoable edit.").foregroundStyle(.secondary)
                Spacer()
                Button("New Sequence") { insert(true) }
                Button(model.indexed.duration == 0 ? "Start Editing" : "Append to Sequence") { insert(false) }.amberPrimary()
            }.disabled(preparing || model.storyboard.isEmpty)
        }.padding(18).frame(width: 830, height: 480).onDisappear { stop() }
    }
}

private struct StudioCardImage: View {
    let card: StudioCard
    @State private var seconds: Double?
    @State private var image: NSImage?
    var body: some View {
        HStack {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: "film") }
            }.frame(width: 72,height: 40)
            Text(seconds.map { VisualTimeline.time($0, precise: true) } ?? "—")
                .font(.caption.monospacedDigit())
        }.task(id: card.id) {
            guard card.item.available else { return }
            if let range = card.range { seconds = range.upperBound - range.lowerBound }
            if card.item.image {
                seconds = seconds ?? 5
                if let still = await SequenceLibrary.thumbnail(card.item.url) { image = NSImage(cgImage: still, size: .zero) }
            } else {
                if seconds == nil {
                    let duration = try? await NLEImport.restrictedAsset(card.item.url).load(.duration)
                    if let s = duration?.seconds, s.isFinite { seconds = s }
                }
                if let range = card.range {
                    let generator = AVAssetImageGenerator(asset: NLEImport.restrictedAsset(card.item.url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 180, height: 110)
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = CMTime(seconds: min(0.1, range.upperBound - range.lowerBound), preferredTimescale: 600)
                    let time = CMTime(seconds: range.lowerBound, preferredTimescale: 600)
                    if let frame = try? await generator.image(at: time).image {
                        image = NSImage(cgImage: frame, size: .zero)
                    }
                } else {
                    image = await ThumbnailLoader.shared.image(for: card.item.url)
                }
            }
        }
    }
}

struct StudioPreview: View {
    @ObservedObject var player: NLEPlayback
    var body: some View {
        ZStack {
            Color.black
            if let image = player.frame {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            }
            if let error = player.error { Text(error).foregroundStyle(.orange).padding() }
        }
    }
}
