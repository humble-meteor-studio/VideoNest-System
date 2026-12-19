// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A voluntary, project-local guide. The editor remains usable between steps.
struct StudioGuide: View {
    enum Step: String, CaseIterable {
        case media = "Add clips", cut = "Trim", motion = "Motion", look = "Effects", color = "Color", titles = "Titles"
        case music = "Add audio", mix = "Duck music", save = "Save", export = "Export"

        var help: String {
            switch self {
            case .media: "Choose clips in order. Some MKV, AVI, WebM and ASF files need separate Studio copies."
            case .cut: "Drag clip edges to trim. Press S to split and ⌘Z to undo."
            case .motion: "Select the incoming clip for a transition, or a photo for Ken Burns. Open Keyframes & Transitions."
            case .look: "Select a picture clip to try an effect, a chroma key or a mask."
            case .color: "Try a cinematic look on a selected clip. Compare it with the original."
            case .titles: "Add a title at the playhead or generate a subtitle draft from the mix."
            case .music: "Choose Background Music to add a soundtrack on its own track."
            case .mix: "Choose voice and music tracks. Preview the balance before applying."
            case .save: "Save the editable project and keep its media together. ⌘S saves later changes."
            case .export: "Review the whole sequence and audio. Choose Share MP4 for a movie you can send."
            }
        }
        var symbol: String {
            switch self {
            case .media: "plus.rectangle.on.folder"
            case .cut: "scissors"
            case .motion: "rectangle.on.rectangle"
            case .look: "wand.and.stars"
            case .color: "circle.lefthalf.filled"
            case .titles: "textformat"
            case .music: "music.note"
            case .mix: "waveform"
            case .save: "square.and.arrow.down"
            case .export: "square.and.arrow.up"
            }
        }
    }

    @ObservedObject var model: SequenceEditor
    let choose: (Step) -> Void
    @State private var step = Step.media
    private var steps: [Step] { Step.allCases }
    private var index: Int { steps.firstIndex(of: step) ?? 0 }
    private var blocked: String? {
        switch step {
        case .media, .save: return nil
        case .mix where model.sequence.tracks.filter({ $0.kind == .audio && !$0.clips.isEmpty }).count < 2:
            return "Add separate voice and music tracks first."
        case .export where !model.canReviewExport:
            return "Add clips and wait for media checks to finish."
        default: return model.indexed.duration == 0 ? "Start with Add clips." : nil
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Menu("Guide \(index + 1)/\(steps.count)") {
                ForEach(steps, id: \.self) { item in
                    Button(item.rawValue, systemImage: item.symbol) { step = item }
                }
            }.fixedSize().help("Jump to any step")
            Button("Previous step", systemImage: "chevron.left") { step = steps[max(0, index - 1)] }
                .labelStyle(.iconOnly).disabled(index == 0)
            Text(blocked ?? step.help).font(.callout).lineLimit(2).help(blocked ?? step.help)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(step.rawValue, systemImage: step.symbol) { choose(step) }
                .fixedSize().amberPrimary().disabled(blocked != nil)
            if index < steps.count - 1 {
                Button("Next step", systemImage: "chevron.right") { step = steps[min(steps.count - 1, index + 1)] }
                    .labelStyle(.iconOnly).help("Next step")
            }
            Button("Close guide", systemImage: "xmark") { model.guideVisible = false }
                .labelStyle(.iconOnly).help("Reopen in Project → Guided Edit")
        }
        .padding(.horizontal, 12).frame(height: 44).background(EditSurfaceStyle.toolbar)
        .onChange(of: model.indexed.duration) { previous, current in
            if previous == 0 && current > 0 && step == .media { step = .cut }
        }
    }
}
