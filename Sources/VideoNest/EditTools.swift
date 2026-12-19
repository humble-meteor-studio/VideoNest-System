// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later


import SwiftUI

struct EditTools: View {
    @ObservedObject var editor: ClipEditor
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EditTimeline
    @State private var previewIndex: Int

    init(editor: ClipEditor, state: EditTimeline) {
        self.editor = editor
        _draft = State(initialValue: state)
        _previewIndex = State(initialValue: editor.editStripSelection(state))
    }

    private var source: EditCropSource {
        let i = min(previewIndex, draft.clips.count - 1)
        let clip = draft.clips[i]
        let offset = draft.clips.prefix(i).reduce(0) { $0 + ($1.endSeconds - $1.startSeconds) }
        let time = draft.time - offset + clip.startSeconds
        return EditCropSource(clip: clip, assetURL: editor.preparedURLs[clip.url] ?? clip.url,
                              time: time >= clip.startSeconds && time < clip.endSeconds ? time : clip.startSeconds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clips, picture and sound").font(.title3.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Sequence").bold()
                    ForEach(draft.clips.indices, id: \.self) { i in
                        clipRow(i)
                    }
                    Divider()
                    if draft.clips.count > 1 {
                        Picker("Preview source", selection: $previewIndex) {
                            ForEach(draft.clips.indices, id: \.self) { i in
                                Text("\(i + 1) · " + draft.clips[i].url.lastPathComponent).tag(i)
                            }
                        }
                        .onChange(of: draft.clips.count) { previewIndex = min(previewIndex, draft.clips.count - 1) }
                    }
                    EditCropPanel(source: source, crop: $draft.settings.crop)
                    Text("The same relative crop applies to all clips. Check each orientation.")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Rotate", selection: $draft.settings.quarterTurns) {
                        ForEach(0..<4) { Text("\($0 * 90)°").tag($0) }
                    }.pickerStyle(.segmented)
                    Toggle("Mirror horizontally", isOn: $draft.settings.flipHorizontal).tint(EditSurfaceStyle.accent)
                    Divider()
                    Picker("Audio", selection: $draft.settings.audioIndex) {
                        Text("Mute").tag(nil as Int?)
                        ForEach(0..<max(1, editor.audioTracks), id: \.self) { i in
                            Text(i == 0 ? "Track 1 where available" : "Track \(i + 1)").tag(Optional(i))
                        }
                    }
                    Toggle("Save audio only", isOn: $draft.settings.audioOnly).tint(EditSurfaceStyle.accent)
                        .disabled(draft.settings.audioIndex == nil)
                    Text("Settings apply to all clips. Reordering or removing clips resets the selection. Subtitles are not exported.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.trailing, 10)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply to Preview") {
                    var value = draft
                    if value.settings.audioIndex == nil { value.settings.audioOnly = false }
                    if value.clips != editor.timeline?.clips { value.replace(value.clips, at: 0) }
                    let result = value
                    dismiss()
                    editor.apply { $0 = result }
                }.amberPrimary().keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 470, height: 546)
    }

    private func clipRow(_ index: Int) -> some View {
        let clip = draft.clips[index]
        return HStack {
            Text("\(index + 1)").foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Text(clip.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text("\(editTime(clip.startSeconds)) – \(editTime(clip.endSeconds))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Earlier", systemImage: "chevron.up") { draft.clips.swapAt(index, index - 1) }
                .disabled(index == 0)
            Button("Later", systemImage: "chevron.down") { draft.clips.swapAt(index, index + 1) }
                .disabled(index + 1 == draft.clips.count)
            Button("Remove from sequence", systemImage: "minus.circle") { draft.clips.remove(at: index) }
                .disabled(draft.clips.count == 1)
        }.labelStyle(.iconOnly)
    }
}
