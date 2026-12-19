// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

extension SequenceEditor {
    /// Detect only when appending to a new blank sequence. The format and
    /// media must enter history together so a single Undo restores the layout.
    func commitImport(_ value: NLEProject, baseline: UInt64,
                      choose: @MainActor (NLESettings, NLESettings) -> Bool? = SequenceEditor.confirmFormat) async throws {
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard !closed, generation == baseline else { throw NLEDocument.Failure.conflict }
        }
        try checkCurrent()
        let index = sequenceIndex
        guard let automatic = sequence.matchFirstVideo,
              sequence.duration == 0, sequence.marks.isEmpty,
              value.sequences.indices.contains(index), value.sequences[index].id == sequence.id,
              let first = value.sequences[index].tracks.lazy.filter({ $0.kind == .video })
                .flatMap(\.clips).first(where: { clip in
                    value.sources.contains { $0.id == clip.sourceID && $0.isStill != true && $0.audioOnly != true }
                }),
              let source = value.sources.first(where: { $0.id == first.sourceID }) else {
            try commit(value)
            return
        }
        guard let stamp = NLEImport.identity(source.url) else { throw NLEImport.Failure.changed }
        let format: NLESettings?
        do { format = try await ProjectFormat.detect(source.url) }
        catch is SequenceImport.Issue { format = nil }
        try checkCurrent()
        var next = value
        if let format, !ProjectFormat.matches(sequence.settings, format) {
            guard let match = automatic ? true : choose(sequence.settings, format) else { throw CancellationError() }
            if match { ProjectFormat.apply(format, to: &next.sequences[index].settings) }
        }
        try checkCurrent()
        guard NLEImport.identity(source.url) == stamp else { throw NLEImport.Failure.changed }
        try commit(next)
        if format == nil {
            notice = "This clip could not set the timeline format. Kept " + ProjectFormat.label(sequence.settings) + "."
        }
    }

    private static func confirmFormat(_ timeline: NLESettings, _ video: NLESettings) -> Bool? {
        let dialog = NSAlert()
        dialog.messageText = "Match the timeline to your first video?"
        dialog.informativeText = "Project   " + ProjectFormat.label(timeline)
            + "\nVideo      " + ProjectFormat.label(video)
            + "\n\nMatching changes only the resolution and frame rate."
        dialog.addButton(withTitle: "Keep Project Settings")
        dialog.addButton(withTitle: "Match Video")
        dialog.addButton(withTitle: "Cancel")
        switch dialog.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertSecondButtonReturn: return true
        default: return nil
        }
    }
}
