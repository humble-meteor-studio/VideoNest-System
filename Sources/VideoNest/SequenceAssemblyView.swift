// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

struct SequenceAssemblyView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    private enum Page: String, CaseIterable { case nest = "Compound Clips", cameras = "New Multicam", cut = "Switch Angles" }
    @State private var page = Page.nest
    @State private var name = "Compound 1"
    @State private var cameraName = "Multicam 1"
    @State private var sourceID: UUID?
    @State private var inputs = [NLECameraAngle]()
    @State private var time: Int64 = 0
    @State private var warning: String?
    @State private var note: String?
    @State private var work: Task<Void, Never>?
    @State private var confirm = false
    private var selected: NLEClip? { model.selected }
    private var candidates: [NLESource] {
        model.project.sources.filter {
            $0.audioOnly != true && $0.isStill != true && !model.offline.contains($0.id)
        }
    }
    private var sequences: [NLESequence] { model.project.sequences.filter { $0.id != model.sequence.id && $0.duration > 0 } }
    private var angles: [NLECameraAngle] { model.sequence.cameraAngles ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("Sequence Tools", systemImage: "rectangle.stack").font(.title2.bold())
                Spacer()
                Text(model.sequence.name).foregroundStyle(.secondary).lineLimit(1)
            }
            Picker("Tool", selection: $page) {
                ForEach(Page.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item).disabled(item == .cut && angles.isEmpty)
                }
            }.pickerStyle(.segmented).labelsHidden().disabled(work != nil)
            Group {
                switch page {
                case .nest: nesting
                case .cameras: cameras
                case .cut: switcher
                }
            }.disabled(work != nil || model.busy != nil)
            Spacer(minLength: 0)
            if let warning { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            else if let note { Text(note).foregroundStyle(.secondary) }
            Divider()
            HStack {
                if work != nil { ProgressView().controlSize(.small); Text("Checking cameras…") }
                Spacer()
                Button(work == nil ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 720, height: 565)
        .onAppear {
            let frame = max(1, model.tick)
            time = model.player.position / frame * frame
            if !angles.isEmpty { page = .cut }
            sourceID = sequences.first?.id
        }
        .onChange(of: page) { _, _ in warning = nil; note = nil }
        .onDisappear { work?.cancel() }
        .confirmationDialog("Replace these grouped edits with the current master?", isPresented: $confirm) {
            Button("Refresh Group", role: .destructive) { change(detach: false) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Local changes to the grouped clips will be replaced. Undo restores them.") }
    }

    private var nesting: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Make a compound from the selection").font(.headline)
            HStack {
                TextField("Compound name", text: $name)
                Button("Create Compound") {
                    apply { project, i in
                        _ = try SequenceAssembly.compound(&project, index: i, selection: model.selection, name: name)
                    }
                }.disabled(selected == nil)
            }
            Text("Selected clips and linked sound become one group. Edit the new master sequence separately, then refresh the group here.").foregroundStyle(.secondary)
            if let group = selected?.groupID, let master = selected?.nestedSequence {
                HStack {
                    Button("Open Master") { apply { project, _ in
                        guard project.sequences.contains(where: { $0.id == master }) else {
                            throw SequenceImport.Issue("Master sequence unavailable.")
                        }
                        project.activeSequenceID = master
                    } }
                    Button("Refresh Group…") { confirm = true }
                    Button("Detach Group") { change(detach: true) }
                }.id(group)
            }
            Divider()
            Text("Nest another sequence").font(.headline)
            if sequences.isEmpty {
                Text("Create a second sequence or a compound first.").foregroundStyle(.secondary)
            } else {
                Picker("Master", selection: $sourceID) {
                    ForEach(sequences) { seq in Text(seq.name).tag(Optional(seq.id)) }
                }
                HStack {
                    Button("Add at Playhead") { nest(at: time) }
                    Button("Append at End") { nest(at: model.sequence.duration) }
                }
                Text("Adds grouped copies to new tracks. The source remains editable. Matching timeline settings are required. Titles, marks and adjustment layers must stay in the destination.").foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func change(detach: Bool) {
        guard let group = selected?.groupID else { return }
        apply { project, i in try SequenceAssembly.change(&project, index: i, group: group, detach: detach) }
    }
    private func nest(at tick: Int64) {
        guard let sourceID else { return }
        apply { project, i in _ = try SequenceAssembly.nest(&project, index: i, source: sourceID, at: tick) }
    }
    private func apply(close: Bool = true, _ action: (inout NLEProject, Int) throws -> Void) {
        guard !model.closed, model.busy == nil else { return }
        do {
            var project = model.project
            try action(&project, model.sequenceIndex)
            try model.commit(project)
            warning = nil
            note = nil
            if close { dismiss() }
        } catch { warning = error.localizedDescription }
    }

    private var cameras: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Sequence name", text: $cameraName)
            Text("Choose 2–4 imported videos. A sets the duration and supplies continuous sound when available. Positive offsets delay the camera.").foregroundStyle(.secondary)
            if candidates.count < 2 { Text("Add at least two available video sources using Media Library.") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(candidates) { source in
                        cameraRow(source)
                    }
                }
            }.frame(maxHeight: 208)
            HStack {
                Button("Suggest Audio Sync") { prepare(sync: true) }.disabled(inputs.count < 2)
                Spacer()
                Button("Create Multicam") { prepare(sync: false) }.disabled(inputs.count < 2)
                    .amberPrimary()
            }
            Text("Audio sync searches ±5 seconds. Check each offset before creating the sequence.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func cameraRow(_ source: NLESource) -> some View {
        let index = inputs.firstIndex(where: { $0.id == source.id })
        return HStack {
            Button {
                if let index {
                    inputs.remove(at: index)
                    if index == 0 { for i in inputs.indices { inputs[i].offset = 0 } }
                } else if inputs.count < 4 { inputs.append(.init(id: source.id, offset: 0)) }
                note = nil
                warning = nil
            } label: {
                Image(systemName: index == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(index == nil ? Color.secondary : EditSurfaceStyle.accent)
                Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.plain).disabled(index == nil && inputs.count == 4).help(source.url.path)
            Spacer()
            if let index {
                Text(["A","B","C","D"][index]).bold()
                if index > 0 {
                    TextField("Offset", value: Binding(get: {
                        Double(inputs.first(where: { $0.id == source.id })?.offset ?? 0) / Double(NLETime.scale)
                    }, set: { seconds in
                        if let i = inputs.firstIndex(where: { $0.id == source.id }), i > 0,
                           seconds.isFinite, abs(seconds) <= 86400 { inputs[i].offset = SequenceImport.ticks(seconds) }
                    }), format: .number.precision(.fractionLength(0...4))).frame(width: 92)
                    Text("s")
                } else { Text("Master").foregroundStyle(.secondary) }
            }
        }.frame(height: 32).padding(.horizontal, 10).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
    }

    private func prepare(sync: Bool) {
        let choice = inputs
        let sources = choice.compactMap { angle in candidates.first { $0.id == angle.id } }
        let generation = model.generation
        guard sources.count == choice.count, let first = sources.first else { return }
        warning = nil
        note = nil
        work = Task {
            defer { work = nil }
            do {
                for source in sources { try await NLEMedia.verify(source) }
                let audio = try await !NLEImport.restrictedAsset(first.url).loadTracks(withMediaType: .audio).isEmpty
                if sync {
                    guard audio else { throw SequenceImport.Issue("A has no audio. Set offsets manually.") }
                    var result = choice
                    var matched = 0
                    let reference = NLEClip(sourceID: first.id, start: 0, sourceIn: 0, sourceOut: first.duration)
                    for i in sources.indices.dropFirst() {
                        let video = sources[i]
                        let external = NLEClip(sourceID: video.id, start: 0, sourceIn: 0, sourceOut: video.duration)
                        if let estimate = try? await SequenceSyncSignal.estimate(reference: reference, original: first,
                                                                                 external: external, recording: video) {
                            result[i].offset = estimate.offset
                            matched += 1
                        }
                        try Task.checkCancellation()
                    }
                    guard !Task.isCancelled, generation == model.generation else { return }
                    inputs = result
                    note = "Matched \(matched) of \(sources.count - 1) cameras. Other offsets are unchanged."
                } else {
                    guard !Task.isCancelled, generation == model.generation else { return }
                    apply(close: false) { project, i in
                        try SequenceAssembly.multicam(&project, index: i, angles: choice, audio: audio, name: cameraName)
                    }
                    if warning == nil { page = .cut; time = 0 }
                }
            } catch { if !Task.isCancelled { warning = error.localizedDescription } }
        }
    }

    private var switcher: some View {
        let last = max(0, model.sequence.duration - 1) / model.tick
        let frame = min(last, time / model.tick)
        let current = model.sequence.tracks.lazy.flatMap(\.clips).first { $0.angleCut == true && $0.start <= time && time < $0.end }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Click a camera at the playhead to cut picture through the next edit. Master sound stays in place.").foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(Array(angles.enumerated()), id: \.element.id) { index, angle in
                    if !model.offline.contains(angle.id), let source = model.project.sources.first(where: { $0.id == angle.id }) {
                        let tick = Int64(clamping: Int128(time) - Int128(angle.offset))
                        Button {
                            apply(close: false) { project, i in
                                try SequenceAssembly.cut(&project, index: i, angle: angle.id, at: time)
                            }
                            if warning == nil { model.player.seek(time) }
                        } label: {
                            CameraStill(source: source, tick: tick, label: ["A","B","C","D"][index], active: source.id == current?.sourceID)
                        }.buttonStyle(.plain).disabled(tick < 0 || tick >= source.duration)
                    } else { Text("Missing or offline camera") }
                }
            }
            HStack {
                Button("Previous", systemImage: "backward.frame.fill") { time -= model.tick }.disabled(frame == 0)
                Slider(value: Binding(get: { Double(frame) }, set: { value in
                    time = min(last, max(0, Int64(clamping: Int128(value.rounded())))) * model.tick
                }), in: 0...Double(max(1, last)), step: 1).amberControl()
                Button("Next", systemImage: "forward.frame.fill") { time += model.tick }.disabled(frame >= last)
                Text(String(format: "%.3f s", Double(time) / Double(NLETime.scale))).monospacedDigit()
            }.labelStyle(.iconOnly)
        }
    }
}

private struct CameraStill: View {
    let source: NLESource
    let tick: Int64
    let label: String
    let active: Bool
    @State private var image: NSImage?
    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Color.black
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Text("No preview").foregroundStyle(.secondary) }
            }.frame(height: 104).clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? EditSurfaceStyle.accent : .clear, lineWidth: 3))
            HStack {
                Text(label).bold().foregroundStyle(active ? EditSurfaceStyle.accent : .secondary)
                Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
            }.font(.caption)
        }
        .task(id: tick) {
            image = nil
            guard let frame = source.presentationTime(at: tick), tick >= 0, tick < source.duration else { return }
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            let generator = AVAssetImageGenerator(asset: NLEImport.restrictedAsset(source.url))
            generator.maximumSize = .init(width: 540, height: 320)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            generator.appliesPreferredTrackTransform = true
            let time = CMTime(value: frame, timescale: CMTimeScale(NLETime.scale))
            if let result = try? await generator.image(at: time), !Task.isCancelled {
                image = NSImage(cgImage: result.image, size: .zero)
            }
        }
    }
}
