// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension SequenceEditor {
    func inspectorClips(_ scope: SequenceInspectorScope, kind: NLETrack.Kind) -> [NLEClip] {
        SequenceInspectorModel(sequence, selection: selection, scope: scope).clips(kind)
    }

    func inspectorChange(_ scope: SequenceInspectorScope, kind: NLETrack.Kind,
                         change: (inout NLEClip) throws -> Void) throws {
        guard busy == nil, !closed else { throw CancellationError() }
        let target = SequenceInspectorModel(sequence, selection: selection, scope: scope)
        var copy = project
        copy.sequences[sequenceIndex] = try target.changing(kind, change)
        try commit(copy)
    }
}

struct SequenceInspector: View {
    @ObservedObject var model: SequenceEditor
    @State private var scope = SequenceInspectorScope.selected
    @State private var videoOpen = true
    @State private var grading = false
    @State private var audioOpen = false
    @State private var cropOpen = false
    @State private var speedOpen = false
    @State private var adjustmentsOpen = false
    @State private var exportOpen = false

    var body: some View {
        let target = SequenceInspectorModel(model.sequence, selection: model.selection, scope: scope)
        let video = target.clips(.video)
        let audio = target.clips(.audio)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Inspector").font(EditSurfaceStyle.title)
                Spacer()
                Picker("Apply changes to", selection: $scope) {
                    ForEach(SequenceInspectorScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Apply changes to").fixedSize()
            }.frame(height: 32)
            Divider()
            if scope == .selected, model.selection.count == 1, let clip = model.selected {
                HStack(spacing: 8) {
                    if let source = model.project.sources.first(where: { $0.id == clip.sourceID }) {
                        MediaPoster(source: source, offline: model.offline.contains(source.id), alwaysVisible: true).id(source.id)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.displayName(clip)).font(EditSurfaceStyle.title)
                            .lineLimit(1).truncationMode(.middle).help(model.displayName(clip))
                        Text(model.displayRange(clip)).font(EditSurfaceStyle.clock).foregroundStyle(EditSurfaceStyle.secondary)
                            .lineLimit(1).minimumScaleFactor(0.82).help(model.displayRange(clip))
                    }
                }
            } else {
                Text(scope == .all ? "All clips" : "Selection").font(EditSurfaceStyle.command)
            }
            Text("\(video.count) video · \(audio.count) audio")
                .font(EditSurfaceStyle.metadata).foregroundStyle(.secondary)
                .help("Includes linked clips. Press Return to apply a numeric value.")
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if target.ids.isEmpty {
                        Text("Select a clip in the timeline or choose all clips in this sequence.")
                            .foregroundStyle(.secondary)
                    }
                    if !video.isEmpty {
                        DisclosureGroup("Transform", isExpanded: $videoOpen) { videoFields(video) }
                        Divider()
                    }
                    if let selected = model.selected {
                        DisclosureGroup("Keyframes & Transitions", isExpanded: $model.motionExpanded) {
                            SequenceMotion(model: model, player: model.player, clip: selected)
                                .id(selected.id)
                        }
                    }
                    if !audio.isEmpty {
                        Divider()
                        DisclosureGroup("Audio", isExpanded: $audioOpen) {
                            SequenceAudioInspector(model: model, scope: scope)
                        }
                    }
                    if !video.isEmpty {
                        Divider()
                        DisclosureGroup("Crop & Orientation", isExpanded: $cropOpen) { transformFields(video) }
                        Divider()
                        DisclosureGroup("Color", isExpanded: $adjustmentsOpen) {
                            Button("Color & Curves…") { model.player.pause(); model.viewer.pause(); grading = true }
                                .sheet(isPresented: $grading) { SequenceColorView(model: model).guideSection("color-balance-a-shot") }
                        }
                    }
                    if !target.ids.isEmpty {
                        Divider()
                        DisclosureGroup("Speed & Ramping", isExpanded: $speedOpen) { speedFields(target) }
                    }
                    Divider()
                    DisclosureGroup("Export", isExpanded: $exportOpen) { exportFields }
                }
                .id(TargetKey(id: model.sequence.id, ids: target.ids, scope: scope))
                .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8).controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(model.busy != nil)
        .onChange(of: model.sequence.id) { _, _ in scope = .selected }
    }

    private struct TargetKey: Hashable {
        let id: UUID
        let ids: Set<UUID>
        let scope: SequenceInspectorScope
    }

    private func videoFields(_ clips: [NLEClip]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            number("Scale %", clips, \.scale, factor: 100, reset: 1)
            number("Position X px", clips, \.x, reset: 0)
            number("Position Y px", clips, \.y, reset: 0)
            number("Opacity %", clips, \.opacity, factor: 100, reset: 1)
            choice("Panel", clips, choices: ["Full", "Left", "Right"], read: {
                $0.inspectorTransform.panel?.capitalized ?? "Full"
            }) { clip, value in clip.inspectorTransform.panel = value == "Full" ? nil : value.lowercased() }
            choice("Image", clips, choices: ["Fit", "Fill"], read: {
                $0.inspectorTransform.fill ? "Fill" : "Fit"
            }) { clip, value in clip.inspectorTransform.fill = value == "Fill" }
            Text("Fit keeps the whole picture. Fill crops the edges to cover the panel.")
                .font(.caption).foregroundStyle(.secondary)
            number("Width %", clips, \.inspectorTransform.widthScale, factor: 100, reset: 1)
            number("Height %", clips, \.inspectorTransform.heightScale, factor: 100, reset: 1)
            Text("Position is measured from the panel center. Positive Y moves down.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Reset Layout") {
                apply {
                    $0.x = 0
                    $0.y = 0
                    $0.scale = 1
                    $0.inspectorTransform.widthScale = 1
                    $0.inspectorTransform.heightScale = 1
                    $0.inspectorTransform.fill = false
                    $0.inspectorTransform.panel = nil
                }
            }
        }.padding(.top, 5)
    }

    private func transformFields(_ clips: [NLEClip]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            number("Clockwise °", clips, \.inspectorTransform.rotation, reset: 0)
            choice("Flip X", clips, choices: ["Off", "On"], read: {
                $0.inspectorTransform.flipX ? "On" : "Off"
            }) { clip, value in clip.inspectorTransform.flipX = value == "On" }
            choice("Flip Y", clips, choices: ["Off", "On"], read: {
                $0.inspectorTransform.flipY ? "On" : "Off"
            }) { clip, value in clip.inspectorTransform.flipY = value == "On" }
            Text("Crop the rotated picture by percentage from each edge.")
                .font(.caption).foregroundStyle(.secondary)
            number("Left %", clips, \.inspectorTransform.left, factor: 100, reset: 0)
            number("Right %", clips, \.inspectorTransform.right, factor: 100, reset: 0)
            number("Top %", clips, \.inspectorTransform.top, factor: 100, reset: 0)
            number("Bottom %", clips, \.inspectorTransform.bottom, factor: 100, reset: 0)
            Button("Reset Crop and Orientation") {
                apply {
                    var value = $0.inspectorTransform
                    value.rotation = 0
                    value.flipX = false
                    value.flipY = false
                    value.left = 0
                    value.right = 0
                    value.top = 0
                    value.bottom = 0
                    $0.inspectorTransform = value
                }
            }
        }.padding(.top, 5)
    }

    private func speedFields(_ target: SequenceInspectorModel) -> some View {
        let clips = target.clips()
        let stills = Set(model.project.sources.filter { $0.isStill == true }.map(\.id))
        let fixedImage = clips.contains { stills.contains($0.sourceID) || $0.frozenAt != nil }
        return VStack(alignment: .leading, spacing: 6) {
            if target.hasSplitLink {
                Label(NLESpeedIssue.splitLink.localizedDescription, systemImage: "link")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
            } else {
                if !fixedImage {
                    InspectorNumberField(label: "Speed %", value: InspectorValue(clips) {
                        Double($0.sourceOut - $0.sourceIn) * 100 / Double($0.duration)
                    }, reset: 100) { retime(target, .percent($0)) }
                }
                InspectorNumberField(label: "Duration s", value: InspectorValue(clips) {
                    Double($0.duration) / Double(NLETime.scale)
                }, reset: nil) { retime(target, .seconds($0)) }
                Text("Linked clips change together. Longer clips need free space after them.")
                    .font(.caption).foregroundStyle(.secondary)
                if fixedImage {
                    Text(NLESpeedIssue.still.localizedDescription).font(.caption)
                } else if let clip = clips.first {
                    SequenceRateCurve(model: model, scope: scope, initial: clip)
                        .id(clip.id)
                }
            }
        }.padding(.top, 5)
    }

    private var exportFields: some View {
        let settings = model.sequence.settings
        return VStack(alignment: .leading, spacing: 6) {
            Text("Entire sequence · \(settings.width) × \(settings.height)")
            Text("\(settings.frameRateLabel) · \(settings.sampleRate) Hz")
            if let warning = model.formatWarning { Text(warning).foregroundStyle(.orange) }
            Button("Export Options…") { model.reviewExport() }
                .disabled(!model.canReviewExport)
        }.font(.caption).padding(.top, 5)
    }

    private func number(_ label: String, _ clips: [NLEClip], _ path: WritableKeyPath<NLEClip, Double>,
                        factor: Double = 1, reset: Double) -> some View {
        InspectorNumberField(label: label, value: InspectorValue(clips) { $0[keyPath: path] * factor },
                             reset: reset * factor) { value in
            apply { $0[keyPath: path] = value / factor }
        }
    }

    private func choice(_ label: String, _ clips: [NLEClip], choices: [String],
                        read: (NLEClip) -> String, write: @escaping (inout NLEClip, String) -> Void) -> some View {
        let current = InspectorValue(clips, read: read)
        let text: String
        switch current {
        case .mixed: text = "Mixed"
        case .empty: text = "—"
        case .single(let value): text = value
        }
        return Picker(label, selection: Binding(get: { text }, set: { choice in
            guard choices.contains(choice) else { return }
            apply { write(&$0, choice) }
        })) {
            if !choices.contains(text) { Text(text).tag(text).disabled(true) }
            ForEach(choices, id: \.self) { Text($0).tag($0) }
        }
    }

    private func apply(_ edit: (inout NLEClip) -> Void) {
        do { try model.inspectorChange(scope, kind: .video, change: edit) }
        catch { model.report(error) }
    }

    private func retime(_ target: SequenceInspectorModel, _ timing: SequenceInspectorModel.Timing) {
        do {
            var next = model.project
            next.sequences[model.sequenceIndex] = try target.retimed(timing)
            try model.commit(next)
        } catch { model.report(error) }
    }
}

/// Keep incomplete edits local. Return applies one property in one history
/// step, and changing the target invalidates any partially typed number.
private struct InspectorNumberField: View {
    let label: String
    let value: InspectorValue<Double>
    let reset: Double?
    let apply: (Double) -> Void
    @State private var draft: String?
    @State private var invalid = false
    @FocusState private var focused: Bool

    private var text: String {
        if case .single(let number) = value {
            return number.formatted(.number.grouping(.never).precision(.fractionLength(0...8)))
        }
        return ""
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(label).lineLimit(1)
            Spacer(minLength: 2)
            TextField(value == .mixed ? "Mixed" : "—", text: Binding(get: { draft ?? text }, set: { draft = $0; invalid = false }))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit()
                .frame(minWidth: 62, idealWidth: 78, maxWidth: 96)
                .accessibilityLabel(label).accessibilityValue(value == .mixed && draft == nil ? "Mixed" : draft ?? text)
                .focused($focused)
                .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                    guard case .single(let initial) = value else { return .ignored }
                    let step: Double = key.modifiers.contains(.shift) ? 10 : 1
                    let current = draft.flatMap { SequenceInspectorModel.number($0) } ?? initial
                    draft = nil; invalid = false
                    apply(current + (key.key == .upArrow ? step : -step))
                    return .handled
                }
                .onSubmit {
                    guard let draft else { return }
                    guard let number = SequenceInspectorModel.number(draft) else { invalid = true; return }
                    self.draft = nil
                    invalid = false
                    apply(number)
                }
                .onChange(of: focused) { _, active in if !active { draft = nil; invalid = false } }
                .onChange(of: value) { _, _ in draft = nil; invalid = false }
                .help("Enter a number and press Return to apply.")
            if let reset {
                Button("Reset \(label)", systemImage: "arrow.counterclockwise") {
                    draft = nil
                    invalid = false
                    apply(reset)
                }.labelStyle(.iconOnly).buttonStyle(.borderless).tint(EditSurfaceStyle.icon).help("Reset \(label)")
            }
        }
        if invalid { Text("Enter a finite number.").font(.caption).foregroundStyle(.orange) }
    }
}
