// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

struct SequenceAssemblyView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    private enum Page: String, CaseIterable { case nest = "Compound Clips", graphics = "Linked Graphics", cameras = "New Multicam", cut = "Live Multicam" }
    @State private var page = Page.nest
    @State private var name = "Compound 1"
    @State private var cameraName = "Multicam 1"
    @State private var sourceID: UUID?
    @State private var dirty = false
    @State private var externalOffset: Int64 = 0
    @State private var externalCorrection: Int64?
    @State private var masterID: UUID?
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

    private var assemblyHelpAnchor: String {
        switch page {
        case .nest: "assembly-turn-selected-clips-into-a-compound"
        case .graphics: "assembly-reuse-a-graphic-in-several-sequences"
        case .cameras: "assembly-synchronize-two-to-four-cameras"
        case .cut: "assembly-switch-live-and-refine-your-cuts"
        }
    }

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
            }.pickerStyle(.segmented).labelsHidden().disabled(work != nil || dirty)
            Group {
                switch page {
                case .nest: nesting
                case .graphics: SequenceGraphicLinks77(model: model, time: time)
                case .cameras: cameras
                case .cut: LiveMulticamView(model: model, dirty: $dirty, start: time)
                }
            }.disabled(work != nil || model.busy != nil)
            Spacer(minLength: 0)
            if let warning { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2).help(warning) }
            else if let note { Text(note).foregroundStyle(.secondary) }
            Divider()
            HStack {
                if work != nil { ProgressView().controlSize(.small); Text("Checking cameras…") }
                Spacer()
                Button(work == nil ? "Done" : "Cancel") { dismiss() }.disabled(dirty).keyboardShortcut(.cancelAction)
            }
        }
        .padding(18).frame(width: 720, height: 565).interactiveDismissDisabled(dirty)
        .guideSection(assemblyHelpAnchor)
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

    private var external: [NLESource] {
        model.project.sources.filter { $0.audioOnly == true && !model.offline.contains($0.id) }
    }
    private var roots: [NLECameraAngle] { inputs.filter { $0.lane == nil } }
    private func label(_ camera: NLECameraAngle) -> String {
        guard let n = roots.firstIndex(where: { $0.id == camera.key }), n < 4 else { return "?" }
        return ["A","B","C","D"][n]
    }
    private var chosenMaster: NLECameraAngle? {
        guard let id = masterID else { return inputs.first }
        if let angle = inputs.first(where: { $0.id == id }) { return angle }
        return external.contains { $0.id == id } ? .init(id: id, offset: externalOffset, correction: externalCorrection) : nil
    }
    private var cameras: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("Sequence name", text: $cameraName)
            Text("Pick continuous A, then B–D. Use + for restarts. Adjust delay and end drift per take.").foregroundStyle(.secondary)
            if candidates.count < 2 { Text("Add at least two available video sources using Media Library.") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(candidates) { source in cameraRow(source) }
                }
            }.frame(maxHeight: 157)
            HStack {
                Picker("Sound master", selection: $masterID) {
                    Text("A · If available").tag(UUID?.none)
                    ForEach(inputs.dropFirst()) { angle in
                        if let source = candidates.first(where: { $0.id == angle.id }) {
                            Text(source.url.lastPathComponent).tag(Optional(angle.id))
                        }
                    }
                    ForEach(external) { source in Text("Audio · " + source.url.lastPathComponent).tag(Optional(source.id)) }
                }.onChange(of: masterID) { _, _ in externalOffset = 0; externalCorrection = nil; note = nil; warning = nil }
                if let source = external.first(where: { $0.id == masterID }) {
                    offsetBox($externalOffset)
                    driftBox($externalCorrection, source)
                }
            }
            if let choice = chosenMaster, let first = candidates.first(where: { $0.id == inputs.first?.id }),
               let clip = try? SequenceAssembly.masterClip(choice, duration: first.duration, in: model.project),
               clip.start != 0 || clip.end != first.duration {
                Text("Sound covers " + SequenceText.timestamp(clip.start) + " – " + SequenceText.timestamp(clip.end) + ". Silence outside this range.")
                    .foregroundStyle(.orange).font(.caption)
            } else {
                Text("Import a separate recording in Media to use it here. Verify sync offsets before creating.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Read Timecode") { prepare(sync: true, timecode: true) }
                Button("Suggest Audio Sync") { prepare(sync: true) }
                Spacer()
                Button("Create Multicam") { prepare(sync: false) }.amberPrimary()
            }.disabled(roots.count < 2 || chosenMaster == nil)
        }
    }

    private func offsetBox(_ binding: Binding<Int64>) -> some View {
        HStack(spacing: 5) {
            TextField("Seconds", value: Binding<Double>(get: { Double(binding.wrappedValue) / Double(NLETime.scale) }, set: {
                if $0.isFinite, abs($0) <= 86400.0 { binding.wrappedValue = SequenceImport.ticks($0) }
            }), format: .number.precision(.fractionLength(0...5))).frame(width: 92)
            Text("s")
            Stepper("Fine tune", value: binding, in: (-86400*NLETime.scale)...(86400*NLETime.scale),
                    step: Int(NLETime.scale / 1000)).labelsHidden().help("Adjust by 1 ms")
        }
    }

    private func driftBox(_ binding: Binding<Int64?>, _ source: NLESource) -> some View {
        let factor = Double(source.duration) / Double(NLETime.scale) / 1000
        return HStack(spacing: 4) {
            Text("End").foregroundStyle(.secondary)
            TextField("Drift", value: Binding<Double>(get: {
                Double(binding.wrappedValue ?? 0) * factor
            }, set: { value in
                guard value.isFinite, factor > 0 else { return }
                let ppm = Int64(max(-10000, min(10000, value / factor)).rounded())
                binding.wrappedValue = ppm == 0 ? nil : ppm
            }), format: .number.precision(.fractionLength(0...2))).frame(width: 74)
            Text("ms")
        }.help("Additional delay at the end of the entire take. Positive stretches, negative shortens. Maximum ±1%.")
    }

    private func remove(_ source: NLESource) {
        if inputs.first?.id == source.id {
            inputs = []
            externalOffset = 0
            externalCorrection = nil
            masterID = nil
        } else {
            inputs.removeAll { $0.id == source.id || $0.lane == source.id }
            if let id = masterID, !inputs.contains(where: { $0.id == id }), !external.contains(where: { $0.id == id }) {
                masterID = nil
            }
        }
        note = nil
        warning = nil
    }

    private func cameraRow(_ source: NLESource) -> some View {
        let index = inputs.firstIndex(where: { $0.id == source.id })
        return HStack {
            Button {
                if index != nil { remove(source) }
                else if roots.count < 4 && inputs.count < 64 { inputs.append(.init(id: source.id, offset: 0)) }
                note = nil
                warning = nil
            } label: {
                Image(systemName: index == nil ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(index == nil ? Color.secondary : EditSurfaceStyle.accent)
                Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.plain).disabled(index == nil && (roots.count == 4 || inputs.count == 64)).help(source.url.path)
            Spacer()
            if let index {
                Text(label(inputs[index]) + (inputs[index].lane == nil ? "" : " ↳")).bold()
                if index > 0 {
                    offsetBox(Binding(get: { inputs.first { $0.id == source.id }?.offset ?? 0 }, set: { value in
                        if let i = inputs.firstIndex(where: { $0.id == source.id }), i > 0 { inputs[i].offset = value }
                    }))
                    driftBox(Binding(get: { inputs.first { $0.id == source.id }?.correction }, set: { value in
                        if let i = inputs.firstIndex(where: { $0.id == source.id }), i > 0 { inputs[i].correction = value }
                    }), source)
                } else { Text("Reference · deselect to reset").foregroundStyle(.secondary).font(.caption) }
            } else if roots.count >= 2 && inputs.count < 64 {
                Menu("+ Restart") {
                    ForEach(roots.dropFirst()) { root in
                        Button("Add take to camera " + label(root)) {
                            let end = inputs.filter { $0.key == root.id }.compactMap { take in
                                candidates.first(where: { $0.id == take.id }).map { take.aligned($0.duration) }
                            }.max() ?? 0
                            inputs.append(.init(id: source.id, offset: min(86400*NLETime.scale,end), lane: root.id))
                            note = "Adjust the new start time or read timecode. Takes on the same camera must not overlap."
                            warning = nil
                        }
                    }
                }.fixedSize()
            }
        }.frame(height: 32).padding(.horizontal, 10).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
    }

    private func prepare(sync: Bool, timecode: Bool = false) {
        let choice = inputs
        var sources = choice.compactMap { angle in candidates.first { $0.id == angle.id } }
        let generation = model.generation
        guard sources.count == choice.count, let first = sources.first, let chosenMaster else { return }
        if let recording = external.first(where: { $0.id == chosenMaster.id }) { sources.append(recording) }
        guard let selected = sources.first(where: { $0.id == chosenMaster.id }) else { return }
        warning = nil
        note = nil
        work = Task {
            defer { work = nil }
            do {
                for source in sources { try Task.checkCancellation(); try await NLEMedia.verify(source) }
                let audio = try await !NLEImport.restrictedAsset(sync ? first.url : selected.url)
                    .loadTracks(withMediaType: .audio).isEmpty
                if sync {
                    guard timecode || audio else { throw SequenceImport.Issue("A has no audio. Set offsets manually.") }
                    let anchor = timecode ? try await CameraSync79.stamp(first) : nil
                    if timecode && anchor == nil { throw SequenceImport.Issue("No supported QuickTime timecode on A. Try audio sync.") }
                    var result = choice, extra = chosenMaster
                    var missed = [String]()
                    for i in sources.indices.dropFirst() {
                        let source = sources[i]
                        let original = i < choice.count ? choice[i] : chosenMaster
                        var updated: NLECameraAngle?
                        if let anchor {
                            if let stamp = try? await CameraSync79.stamp(source),
                               let value = stamp.difference(from: anchor), value < first.duration, value > -source.duration {
                                updated = original
                                updated?.offset = value
                            }
                        } else {
                            updated = try? await CameraSync79.refined(original, reference:first, source:source)
                        }
                        if let updated {
                            if i < result.count { result[i] = updated } else { extra = updated }
                        } else { missed.append(source.url.lastPathComponent) }
                        try Task.checkCancellation()
                    }
                    guard !Task.isCancelled, !model.closed, generation == model.generation else { return }
                    inputs = result
                    if sources.count > choice.count {
                        externalOffset = extra.offset
                        externalCorrection = extra.correction
                    }
                    if missed.isEmpty {
                        note = timecode ? "Timecode loaded. Check delay and refine with audio." : "Check proposed delays and end corrections against the recordings."
                    } else {
                        warning = "Unmatched · values unchanged for " + missed.joined(separator: ", ")
                    }
                } else {
                    guard !Task.isCancelled, !model.closed, generation == model.generation else { return }
                    guard audio || selected.id == first.id else { throw SequenceImport.Issue("The selected master has no audio track.") }
                    apply(close: false) { project, i in
                        try SequenceAssembly.multicam(&project, index: i, angles: choice, audio: audio, name: cameraName, master: chosenMaster)
                    }
                    if warning == nil { page = .cut; time = 0 }
                }
            } catch { if !Task.isCancelled { warning = error.localizedDescription } }
        }
    }
}
