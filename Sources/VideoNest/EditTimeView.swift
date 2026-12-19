// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct EditTimeView: View {
    @ObservedObject var editor: ClipEditor
    @Environment(\.dismiss) private var dismiss
    @State private var start: String
    @State private var end: String
    let original: EditTimeline

    init(editor: ClipEditor, state: EditTimeline) {
        self.editor = editor
        original = state
        _start = State(initialValue: editTime(state.start))
        _end = State(initialValue: editTime(state.end))
    }

    private var selection: (Double, Double)? {
        // Keep sub-millisecond precision when only the other field changed.
        guard let a = start == editTime(original.start) ? original.start : EditClock.parse(start),
              let b = end == editTime(original.end) ? original.end : EditClock.parse(end),
              a < b, b <= original.duration else { return nil }
        return (a, b)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set exact times").font(.headline)
            Text("Enter seconds or HH:MM:SS.mmm. Out is exclusive.")
            HStack {
                TextField("In", text: $start)
                TextField("Out", text: $end)
            }.monospacedDigit().textFieldStyle(.roundedBorder)
            if let (a, b) = selection {
                Text("Selected duration  " + editTime(b - a)).monospacedDigit()
            } else {
                Text("In must precede Out. The timeline ends at \(editTime(original.duration)).")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Set Selection") {
                    if let (a, b) = selection { editor.select(start: a, end: b); dismiss() }
                }.amberPrimary().keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
        }.padding(16).frame(width: 380)
    }
}
