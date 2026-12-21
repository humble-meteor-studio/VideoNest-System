// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceSyncView: View {
    @ObservedObject var model: SequenceEditor
    var startWithMusic = false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var audition = NLEPlayback()
    @State private var input: SequenceSync.Input?
    @State private var options = Options()
    @State private var reviewed: Review?
    @State private var suggestion: String?
    @State private var issue: String?
    @State private var action: Task<Void, Never>?
    @State private var progress = ""

    private struct Options: Equatable {
        var mode = SequenceSync.Mode.external
        var reference: UUID?
        var offset = "0"
        var level = 0.0
        var trimMusic = true
        var duckMusic = true
    }

    private struct Review {
        let options: Options
        let base: NLEProject
        let plan: SequenceSync.Plan
    }

    private var music: Bool { options.mode == .music }
    private var reference: NLEClip? {
        options.reference.flatMap { SequenceSync.reference($0, in: model.sequence) }
    }
    private var review: Review? {
        guard let reviewed, reviewed.options == options, reviewed.base == model.project else { return nil }
        return reviewed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sync and Place Audio").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Picker("Mode", selection: $options.mode) {
                    ForEach(SequenceSync.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if !music { targetPicker }
                HStack {
                    Button("Choose Recording…", action: choose)
                    if let input {
                        Text(input.source.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            .help(input.source.url.path)
                        Spacer()
                        Text("Track \(input.audioIndex + 1) · " + time(input.clip.duration)).monospacedDigit()
                    }
                }
                HStack {
                    TextField(music ? "Start (s)" : "Offset (ms)", text: $options.offset)
                        .frame(width: 214)
                    if music {
                        Button("At Playhead") { options.offset = secondsString(model.player.position) }
                        Button("At Start") { options.offset = "0" }
                    } else {
                        Button("Suggest Sync", action: suggest).disabled(input == nil || reference == nil)
                        Button("Reset") { options.offset = "0"; suggestion = nil }
                    }
                }
                if music {
                    Toggle("Trim music at sequence end", isOn: $options.trimMusic)
                    Toggle("Auto duck under Voice clips (−12 dB)", isOn: $options.duckMusic).amberControl()
                    Text("Record a voice-over or assign dialogue in Project → Auto Duck Music.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Positive moves the recording later. Compare up to three 32 s excerpts within ±15 s, or enter an offset.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let suggestion { Text(suggestion).font(.caption) }
                }
                HStack {
                    Text("Level")
                    Slider(value: $options.level, in: -60...6, step: 0.5).amberControl().accessibilityLabel("Audio level in dB")
                    Text(String(format: "%+.1f dB", options.level)).monospacedDigit().frame(width: 78)
                    Button("Review", action: prepare).disabled(input == nil || (!music && reference == nil))
                }
            }.disabled(action != nil)
            Divider()
            if let review { proposal(review) }
            else {
                Text("Choose a recording and review the placement before applying. Original files stay in place.")
                    .foregroundStyle(.secondary)
            }
            if let text = issue ?? audition.error { Text(text).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if action != nil {
                    ProgressView().controlSize(.small)
                    Text(progress)
                }
                Spacer()
                Button("Cancel") { action?.cancel(); audition.shutdown(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { if let review { apply(review) } }
                    .amberPrimary().disabled(review == nil || action != nil || model.busy != nil)
            }
        }
        .padding(20).frame(width: 620)
        .guideSection(music ? "recording-add-background-music" :
            options.mode == .replace ? "recording-replace-existing-sound" : "recording-sync-a-separate-recording")
        .onAppear {
            model.player.pause()
            model.viewer.pause()
            options.reference = model.selected?.id ?? model.sequence.tracks.lazy.flatMap(\.clips).first?.id
            if startWithMusic || options.reference == nil { options.mode = .music }
        }
        .onDisappear { action?.cancel(); audition.shutdown() }
        .onChange(of: options) { previous, current in
            audition.shutdown()
            if previous.mode != current.mode {
                options.offset = music ? secondsString(model.player.position) : "0"
                options.level = music ? -18 : 0
            }
            if previous.reference != current.reference || previous.mode != current.mode { suggestion = nil }
        }
    }

    private var targetPicker: some View {
        Picker("Reference clip", selection: $options.reference) {
            Text("Choose a clip").tag(nil as UUID?)
            ForEach(model.sequence.tracks) { track in
                ForEach(track.clips) { clip in
                    let name = clip.name.isEmpty ? model.project.sources.first { $0.id == clip.sourceID }?.url.lastPathComponent : clip.name
                    Text(track.name + " · " + (name ?? "Clip") + " · " + time(clip.start)).tag(Optional(clip.id))
                }
            }
        }
    }

    private func proposal(_ review: Review) -> some View {
        let plan = review.plan
        let clip = plan.clip
        let span = plan.span
        return VStack(alignment: .leading, spacing: 8) {
            Text(options.mode == .replace ? "Replace this audio clip and its processing" :
                    (music ? "New music track" : "New external track · original sound retained")).font(.headline)
            Text("Sequence   \(time(clip.start)) – \(time(clip.end))     ·     Source   \(time(clip.sourceIn)) – \(time(clip.sourceOut))")
            GeometryReader { geo in
                let length = Double(span.upperBound - span.lowerBound)
                ZStack(alignment: .leading) {
                    Capsule().fill(.orange.opacity(0.35))
                    Capsule().fill(.teal).frame(width: geo.size.width * Double(clip.duration) / length)
                        .offset(x: geo.size.width * Double(plan.leadingGap) / length)
                }
            }.frame(height: 10).accessibilityHidden(true)
            Text("Gaps before / after   \(time(plan.leadingGap)) / \(time(plan.trailingGap))    ·    Trimmed   \(time(plan.headTrim)) / \(time(plan.tailTrim))")
                .font(.caption).foregroundStyle(.secondary)
            if plan.changedMarks > 0 { Text("\(plan.changedMarks) attached marks will move, shorten or disappear.").foregroundStyle(.orange) }
            if plan.unlinked { Text("Partial replacement separates the sound from its linked picture.").foregroundStyle(.orange) }
            if plan.inaudible { Text("Current mute, solo or track level silences this audio.").foregroundStyle(.orange) }
            HStack {
                if let frame = audition.frame {
                    Image(decorative: frame, scale: 1).resizable().scaledToFit().frame(width: 115, height: 66)
                }
                Button("Original") { listen(review, proposed: false) }
                    .disabled(plan.audition.lowerBound >= model.sequence.duration || action != nil)
                Button("Preview Mix") { listen(review, proposed: true) }.disabled(action != nil)
                Button("Stop") { audition.shutdown() }.disabled(!audition.playing)
                Text("Up to 15 s").font(.caption)
            }
        }.monospacedDigit()
    }

    private func time(_ ticks: Int64) -> String {
        String(format: "%.3f s", Double(ticks) / Double(NLETime.scale))
    }

    private func secondsString(_ ticks: Int64) -> String {
        String(format: "%.8f", Double(ticks) / Double(NLETime.scale))
    }

    private func perform(_ text: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard action == nil else { return }
        audition.shutdown()
        issue = nil
        progress = text
        action = Task {
            defer { action = nil }
            do { try await operation() }
            catch is CancellationError {}
            catch { issue = error.localizedDescription }
        }
    }

    private func choose() {
        audition.shutdown()
        let panel = NSOpenPanel()
        panel.title = "Choose Audio or a Movie with Sound"
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reviewed = nil
        input = nil
        suggestion = nil
        if !music { options.offset = "0" }
        perform("Checking audio…") {
            let value = try await SequenceSync.Input.open(url, project: model.project)
            try Task.checkCancellation()
            input = value
            prepare()
        }
    }

    private func suggest() {
        guard let input, let reference, let source = model.project.sources.first(where: { $0.id == reference.sourceID }) else { return }
        reviewed = nil
        suggestion = nil
        perform("Matching sound…") {
            try await NLEMedia.verify(source)
            try await NLEMedia.verify(input.source)
            let result = try await SequenceSyncSignal.estimate(reference: reference, original: source,
                                                             external: input.clip, recording: input.source)
            try Task.checkCancellation()
            guard let result else {
                suggestion = "No distinct match. Choose a manual offset and review the mix."
                return
            }
            let ms = Double(result.offset) * 1000 / Double(NLETime.scale)
            options.offset = String(format: "%.6f", ms)
            suggestion = String(format: "Suggested %+.3f ms · envelope correlation %.2f", ms, result.correlation)
                + (result.refined ? " · sample refinement" : " · 5 ms resolution")
            if result.offsets.count == 3 {
                let values = result.offsets.map { v in v.map { String(format:"%+.2f", Double($0)/35280) } ?? "?" }
                let span = result.offsets.compactMap { $0 }
                let drift = (span.max() ?? 0) - (span.min() ?? 0)
                let assessment = span.count < 3 ? "Inconclusive" : drift > 352800 ? "Possible drift · offset alone may not align all sections" : "Likely fixed offset"
                suggestion = (suggestion ?? "") + "\nStart / middle / end (ms) · " + values.joined(separator:" / ") + "\n" + assessment
            }
            prepare()
        }
    }

    private func prepare() {
        guard let input else { return }
        audition.shutdown()
        issue = nil
        reviewed = nil
        guard let value = SequenceInspectorModel.number(options.offset),
              let offset = Int64(exactly: (value * Double(NLETime.scale) / (music ? 1 : 1000)).rounded())
        else { issue = "Enter a valid time."; return }
        do {
            let plan = try SequenceSync.plan(model.project, sequenceID: model.sequence.id, input: input,
                mode: options.mode, reference: options.reference, offset: offset,
                gain: pow(10, options.level / 20), trimMusic: options.trimMusic, duckMusic: options.duckMusic)
            reviewed = Review(options: options, base: model.project, plan: plan)
        } catch { issue = error.localizedDescription }
    }

    private func listen(_ review: Review, proposed: Bool) {
        let project = proposed ? review.plan.project : review.base
        let sequence = project.sequences[model.sequenceIndex]
        let range = review.plan.audition.clamped(to: 0..<sequence.duration)
        guard !range.isEmpty else { return }
        perform("Checking preview sources…") {
            let inputs = Set(sequence.tracks.flatMap(\.clips)
                .filter { $0.start < range.upperBound && $0.end > range.lowerBound }.map(\.sourceID))
            for source in project.sources where inputs.contains(source.id) { try await NLEMedia.verify(source) }
            try Task.checkCancellation()
            guard review.base == model.project else { throw NLEDocument.Failure.conflict }
            audition.load(project, sequenceID: sequence.id, at: range.lowerBound)
            audition.play(ranges: [range])
        }
    }

    private func apply(_ review: Review) {
        guard let input else { return }
        perform("Verifying recording…") {
            try await NLEMedia.verify(input.source)
            try Task.checkCancellation()
            guard review.base == model.project, model.busy == nil, !model.closed else { throw NLEDocument.Failure.conflict }
            try model.commit(review.plan.project)
            model.selection = [review.plan.clip.id]
            dismiss()
        }
    }
}
