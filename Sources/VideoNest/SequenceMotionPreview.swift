// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A trial edit on a private project snapshot. Never changes the transport,
/// document history, export job or currently selected timeline clip.
struct SequenceMotionPreview: View {
    @ObservedObject var model: SequenceEditor
    let draft: NLEClip
    let first: Int64
    let last: Int64
    let label: String
    @State private var fraction = 0.5
    @State private var image: CGImage?
    @State private var issue: String?
    @State private var loading = false

    private struct Request: Equatable {
        let clip: NLEClip
        let tick: Int64
        let generation: UInt64
        let ready: Bool
    }

    var body: some View {
        let span = max(0, last - first)
        let offset = Int64(exactly: (fraction * Double(span)).rounded()) ?? span
        let request = Request(clip: draft, tick: first + min(span, max(0, offset)),
                              generation: model.generation, ready: model.ready)
        VStack(alignment: .leading, spacing: 5) {
            if let issue {
                Label(issue, systemImage: "info.circle").font(EditSurfaceStyle.metadata)
                    .foregroundStyle(EditSurfaceStyle.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ZStack {
                    EditSurfaceStyle.monitor
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .opacity(loading ? 0.45 : 1)
                    }
                    if loading { ProgressView().controlSize(.small) }
                }
                .frame(height: 116).clipShape(.rect(cornerRadius: EditSurfaceStyle.corner))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Draft preview of \(label)")
                HStack {
                    Text("Draft").font(EditSurfaceStyle.metadata)
                    Slider(value: $fraction, in: 0...1, step: 0.01) { Text("Preview position") }
                        .labelsHidden().amberControl().accessibilityLabel("Preview position in \(label)")
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(EditSurfaceStyle.clock).frame(width: 42, alignment: .trailing)
                }
            }
        }
        .task(id: request) {
            guard request.ready else {
                issue = "Finish checking or relink media to preview this edit."
                image = nil
                return
            }
            loading = true
            do {
                try await Task.sleep(for: .milliseconds(120))
                let target = SequenceInspectorModel(model.sequence, selection: [request.clip.id], scope: .selected)
                var project = model.project
                project.sequences[model.sequenceIndex] = try target.changing(.video) { clip in
                    if clip.id == request.clip.id { clip = request.clip }
                }
                let reader = try NLEPicture(project, sequenceID: model.sequence.id)
                let result = try await reader.motionPreview(at: request.tick)
                try Task.checkCancellation()
                issue = nil
                image = result
            } catch {
                guard !Task.isCancelled else { return }
                issue = error is NLEProject.Failure ? "Check the selected clip and unlock linked tracks." : error.localizedDescription
                image = nil
            }
            loading = false
        }
    }
}

struct SequenceStillMotion: View {
    @ObservedObject var model: SequenceEditor
    let item: NLEClip
    @State private var motion: StillMotion
    @State private var expanded = false

    init(model: SequenceEditor, item: NLEClip) {
        self.model = model
        self.item = item
        _motion = State(initialValue: Self.initial(item, settings: model.sequence.settings))
    }

    private static func initial(_ clip: NLEClip, settings: NLESettings) -> StillMotion {
        if clip.keyframes?.contains(where: { StillMotion.controls($0, in: clip) }) == true {
            return StillMotion(reading: clip, step: settings.frameDuration ?? 1)
        }
        var motion = StillMotion(reading: clip, step: settings.frameDuration ?? 1)
        motion.end.zoom = min(10_000, motion.start.zoom * 1.2)
        return motion
    }

    private var width: Double {
        Double(model.sequence.settings.width) / (item.transform?.panel == nil ? 1 : 2)
    }

    var body: some View {
        DisclosureGroup("Ken Burns", isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Menu("Presets") {
                            ForEach(StillMotion.Preset.allCases, id: \.self) { preset in
                                Button(preset.rawValue) { motion = StillMotion(preset: preset, panelWidth: width) }
                            }
                        }
                        Button("Reverse", systemImage: "arrow.left.arrow.right") {
                            let old = motion.start
                            motion.start = motion.end
                            motion.end = old
                        }
                    }
                    Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                        GridRow {
                            Text("Frame")
                            Text("Zoom %")
                            Text("X px")
                            Text("Y px")
                        }.font(EditSurfaceStyle.metadata).foregroundStyle(EditSurfaceStyle.secondary)
                        pose("Start", values: $motion.start)
                        pose("End", values: $motion.end)
                    }
                    Toggle("Ease in and out", isOn: $motion.smooth).amberControl()
                    if let trial = try? motion.applying(to: item, step: model.tick) {
                        SequenceMotionPreview(model: model, draft: trial,
                                              first: StillMotion.firstFrame(item, step: model.tick),
                                              last: StillMotion.lastFrame(item, step: model.tick), label: "Ken Burns")
                        Text("Replaces scale and position keys in this edit. Choose Fill under Transform to cover the frame.")
                            .font(EditSurfaceStyle.metadata).foregroundStyle(EditSurfaceStyle.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Apply Motion") {
                                change { $0 = try motion.applying(to: $0, step: model.tick) }
                            }.amberPrimary().disabled(trial == item)
                            Button("Reset Draft") {
                                motion = Self.initial(item, settings: model.sequence.settings)
                            }
                        }
                    } else {
                        Text((motion.start.valid && motion.end.valid ? StillMotion.Issue.short : .bounds).localizedDescription)
                            .font(EditSurfaceStyle.metadata).fixedSize(horizontal: false, vertical: true)
                    }
                    if item.keyframes?.contains(where: { StillMotion.controls($0, in: item) }) == true {
                        Button("Remove Scale & Position Keys") {
                            change { clip in
                                let rest = (clip.keyframes ?? []).filter { !StillMotion.controls($0, in: clip) }
                                clip.keyframes = rest.isEmpty ? nil : rest
                            }
                        }
                    }
                }.padding(.top, 4)
            }
        }
        .onChange(of: item) { motion = Self.initial(item, settings: model.sequence.settings) }
    }

    private func pose(_ label: String, values: Binding<StillMotion.Pose>) -> some View {
        GridRow {
            Text(label).font(EditSurfaceStyle.metadata)
            coordinate("\(label) zoom, percent", values.zoom)
            coordinate("\(label) X, pixels", values.x)
            coordinate("\(label) Y, pixels", values.y)
        }
    }

    private func coordinate(_ label: String, _ value: Binding<Double>) -> some View {
        TextField(label, value: value, format: .number.grouping(.never).precision(.fractionLength(0...3)))
            .labelsHidden().accessibilityLabel(label).monospacedDigit().multilineTextAlignment(.trailing)
            .help(label)
    }

    private func change(_ edit: (inout NLEClip) throws -> Void) {
        do {
            try model.inspectorChange(.selected, kind: .video) { clip in
                if clip.id == item.id { try edit(&clip) }
            }
        } catch { model.report(error) }
    }
}
