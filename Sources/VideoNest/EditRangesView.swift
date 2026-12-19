// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct EditRangesView: View {
    @ObservedObject var editor: ClipEditor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let t = editor.timeline {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Marked ranges").font(.headline)
                    Spacer()
                    Text(editTime(t.ranges.reduce(0) { $0 + ($1.end - $1.start) })).monospacedDigit()
                }
                Text("Set In and Out, then add a range. Exports follow the order below. Overlapping parts play again.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Add Current Selection") { editor.markRange() }.disabled(!t.canMark)
                    Spacer()
                    Button("Clear All") { editor.editRanges { $0.removeAll() } }.disabled(t.ranges.isEmpty)
                }
                Divider()
                ScrollView {
                    LazyVStack {
                        ForEach(Array(t.ranges.enumerated()), id: \.element.id) { index, range in
                            row(index, range, t)
                        }
                    }
                }.frame(height: min(230, CGFloat(max(1, t.ranges.count)) * 34))
                Text("Use as Timeline replaces the timeline with these ranges. Undo restores it.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Button("Use as Timeline") {
                        dismiss()
                        editor.apply { state in
                            state.replace(state.sequence, at: 0)
                            state.ranges = []
                        }
                    }.help("Replace the timeline with these ranges. Undo restores the previous timeline.")
                    Spacer()
                    Button("Save Separately…") { dismiss(); editor.confirmSave(.separate) }
                        .disabled(t.ranges.count < 2)
                    Button("Save Joined…") { dismiss(); editor.confirmSave(.joined) }.amberPrimary()
                }.disabled(t.ranges.isEmpty)
            }.padding(16).frame(width: 500)
        }
    }

    private func row(_ index: Int, _ range: EditRange, _ t: EditTimeline) -> some View {
        HStack {
            Text("\(index + 1)").frame(width: 24)
            Button(editTime(range.start) + " – " + editTime(range.end)) {
                editor.select(start: range.start, end: range.end)
                dismiss()
            }.monospacedDigit().help("Select this range")
            Spacer()
            Button("Update") {
                editor.editRanges { $0[index] = EditRange(id: range.id, start: t.start, end: t.end) }
            }.disabled(t.ranges.contains { $0.start == t.start && $0.end == t.end })
                .help("Replace with the current In and Out times")
            Group {
                Button("Move earlier", systemImage: "chevron.up") {
                    editor.editRanges { $0.swapAt(index, index - 1) }
                }.disabled(index == 0)
                Button("Move later", systemImage: "chevron.down") {
                    editor.editRanges { $0.swapAt(index, index + 1) }
                }.disabled(index == t.ranges.count - 1)
                Button("Remove range", systemImage: "minus.circle") {
                    editor.editRanges { $0.remove(at: index) }
                }
            }.labelStyle(.iconOnly)
        }
    }
}
