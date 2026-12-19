// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceTracksView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var chosenClip: UUID?
    @State private var name = ""
    @State private var removing: NLETrack?
    @State private var problem: String?

    private var sequence: NLESequence { model.sequence }
    private var track: NLETrack? {
        sequence.tracks.first { $0.id == selected } ?? sequence.tracks.first
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Tracks", systemImage: "rectangle.stack").font(.title2.bold())
                Text(sequence.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Video", systemImage: "plus") { append(.video) }.help("Add video track")
                Button("Audio", systemImage: "plus") { append(.audio) }.help("Add audio track")
            }
            Divider()
            HStack(spacing: 16) {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(sequence.tracks) { item in
                                Button { selected = item.id } label: { row(item) }
                                    .id(item.id).buttonStyle(.plain)
                            }
                        }
                    }
                    .onChange(of: selected, initial: true) { if let selected { reader.scrollTo(selected) } }
                }.frame(width: 246)
                Divider()
                if let track {
                    inspector(track)
                } else {
                    ContentUnavailableView("Add a track", systemImage: "plus.rectangle.on.rectangle")
                }
            }
            .disabled(model.busy != nil)
            Divider()
            HStack {
                if let problem { Text(problem).foregroundStyle(.orange).lineLimit(2) }
                else { Text("Changes are saved in the project history.").foregroundStyle(.secondary) }
                Spacer()
                Button("Undo") { model.undo(redo: false) }.disabled(!model.history.canUndo)
                Button("Redo") { model.undo(redo: true) }.disabled(!model.history.canRedo)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18).frame(width: 744, height: 480)
        .onAppear {
            let ids = model.linked(model.selection, in: sequence)
            let matches = sequence.tracks.filter { row in row.clips.contains { ids.contains($0.id) } }
            selected = (matches.first(where: { $0.kind == .audio }) ?? matches.first ?? track)?.id
        }
        .onChange(of: track?.id, initial: true) {
            problem = nil
            name = track?.name ?? ""
            let ids = model.linked(model.selection, in: sequence)
            chosenClip = track?.clips.first(where: { ids.contains($0.id) })?.id ?? track?.clips.first?.id
        }
        .onChange(of: track?.name) { name = track?.name ?? "" }
        .alert("Remove track?", isPresented: Binding(get: { removing != nil }, set: {
            if !$0 { removing = nil }
        }), presenting: removing) { target in
            Button("Remove Track", role: .destructive) { change(target, .remove) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            let marks = sequence.attachedMarks(target)
            let titles = marks.prefix(8).map(\.text).joined(separator: ", ")
            Text("“\(target.name)” contains \(target.clips.count) clips and \(marks.count) clip marks. " +
                 "These will be removed. Other tracks keep their clips. Original files stay in place." +
                 (titles.isEmpty ? "" : "\n" + titles))
        }
    }

    private func row(_ track: NLETrack) -> some View {
        HStack(spacing: 8) {
            Image(systemName: track.kind == .audio ? "waveform" : "film")
                .foregroundStyle(track.kind == .audio ? Color.teal : .blue).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.name).fontWeight(.medium).lineLimit(1)
                Text("\(track.clips.count) clips").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if track.hidden == true { Image(systemName: "eye.slash").accessibilityLabel("Hidden") }
            if track.muted == true { Image(systemName: "speaker.slash").accessibilityLabel("Muted") }
            if track.solo == true { Image(systemName: "headphones").accessibilityLabel("Solo") }
            if track.locked { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
        }
        .padding(9)
        .background(self.track?.id == track.id ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeControlFill) :
                        Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if self.track?.id == track.id {
                RoundedRectangle(cornerRadius: 8).strokeBorder(EditSurfaceStyle.accent, lineWidth: 2)
            }
        }
        .accessibilityAddTraits(self.track?.id == track.id ? .isSelected : [])
        .contentShape(Rectangle())
    }

    private func inspector(_ track: NLETrack) -> some View {
        let locked = sequence.lockedMember(of: track)
        let index = sequence.tracks.firstIndex { $0.id == track.id } ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(track.kind == .video ? "Video track" : "Audio track").font(.headline)
                Spacer()
                Button(track.locked ? "Unlock" : "Lock", systemImage: track.locked ? "lock.open" : "lock") {
                    change(track, .lock(!track.locked))
                }
            }
            if let locked, let owner = sequence.tracks.first(where: { $0.id == locked }) {
                Text("Unlock “\(owner.name)” to change this track or its linked clips.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                TextField("Track name", text: $name).textFieldStyle(.roundedBorder)
                    .onSubmit { change(track, .rename(name)) }
                Button("Rename") { change(track, .rename(name)) }
                    .disabled(name == track.name || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(locked != nil)
            HStack {
                Button("Move up", systemImage: "arrow.up") { change(track, .move(-1)) }.disabled(index == 0)
                Button("Move down", systemImage: "arrow.down") { change(track, .move(1)) }
                    .disabled(index + 1 == sequence.tracks.count)
                Spacer()
                Button("Remove…", systemImage: "minus.circle", role: .destructive) { removing = track }
            }.disabled(locked != nil).controlSize(.small)
            Divider()
            Toggle("Sync Lock · Follow inserts and ripple edits", isOn: Binding(
                get: { track.syncLocked == true }, set: { change(track, .syncLock($0)) })).amberControl()
                .disabled(locked != nil)
                .help("Move later clips with edits on other tracks. A locked track blocks conflicting edits.")
            if track.kind == .audio {
                HStack {
                    Toggle("Mute", systemImage: "speaker.slash", isOn: Binding(
                        get: { track.muted == true }, set: { change(track, .mute($0)) })).amberControl()
                    Toggle("Solo", systemImage: "headphones", isOn: Binding(
                        get: { track.solo == true }, set: { change(track, .solo($0)) })).amberControl()
                    Text("Mute overrides solo.").font(.caption).foregroundStyle(.secondary)
                }.toggleStyle(.button).disabled(locked != nil)
                TrackLevel(title: "Track", gain: track.gain ?? 1) { change(track, .level($0)) }
                    .disabled(locked != nil).id(track.id)
                if let clip = track.clips.first(where: { $0.id == chosenClip }) ?? track.clips.first {
                    Picker("Clip", selection: Binding(get: { clip.id }, set: { chosenClip = $0 })) {
                        ForEach(track.clips) { item in
                            Text(clipName(item)).tag(item.id)
                        }
                    }
                    TrackLevel(title: "Clip", gain: clip.gain) { change(track, .clipLevel(clip.id, $0)) }
                        .disabled(sequence.lockedMember(of: track, clipID: clip.id) != nil).id(clip.id)
                }
            } else {
                Toggle("Hide picture", systemImage: "eye.slash", isOn: Binding(
                    get: { track.hidden == true }, set: { change(track, .hide($0)) })).amberControl()
                    .disabled(locked != nil)
                Text("Later video tracks are drawn over earlier tracks. Hiding a picture leaves its linked audio unchanged.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func clipName(_ clip: NLEClip) -> String {
        let file = model.project.sources.first { $0.id == clip.sourceID }?.url.lastPathComponent
        return VisualTimeline.time(Double(clip.start) / Double(NLETime.scale), precise: true) +
            "   " + (clip.name.isEmpty ? file ?? "Unavailable" : clip.name)
    }

    private func append(_ kind: NLETrack.Kind) {
        guard model.busy == nil else { return }
        var copy = model.project
        let id = copy.sequences[model.sequenceIndex].addTrack(kind)
        do {
            try model.commit(copy)
            selected = id
        } catch { problem = error.localizedDescription }
    }

    private func change(_ track: NLETrack, _ action: NLETrackChange) {
        guard model.busy == nil else { return }
        do {
            var copy = model.project
            try copy.sequences[model.sequenceIndex].changeTrack(track.id, action)
            try model.commit(copy)
            problem = nil
        } catch NLEProject.Failure.locked {
            problem = "Unlock the affected tracks before changing their order or linked clips."
        } catch NLEProject.Failure.invalidEdit {
            problem = "Check the track name, position or level."
        } catch { problem = error.localizedDescription }
    }
}

/// Keep each fader gesture to a single history entry.
private struct TrackLevel: View {
    let title: String
    let gain: Double
    let commit: (Double) -> Void
    @State private var pending: Double?
    @State private var dragging = false

    var body: some View {
        let db = pending ?? (gain > 0 ? 20 * log10(gain) : -61)
        let silent = pending.map { $0 <= -61 } ?? (gain == 0)
        HStack {
            Text(title).frame(width: 40, alignment: .leading)
            Slider(value: Binding(get: { min(12, max(-61, db)) }, set: { value in
                // Keyboard and accessibility adjustments may arrive without
                // a corresponding mouse-down / mouse-up editing gesture.
                if dragging { pending = value } else { apply(value) }
            }), in: -61...12, step: 0.5) { editing in
                dragging = editing
                if !editing, let pending {
                    apply(pending)
                    self.pending = nil
                }
            }
            .amberControl().accessibilityLabel(title + " volume in decibels")
            .accessibilityValue(silent ? "Silent" : String(format: "%+.1f dB", db))
            Text(silent ? "−∞ dB" : String(format: "%+.1f dB", db))
                .monospacedDigit().lineLimit(1).frame(width: 76, alignment: .trailing)
            Button("Reset") { pending = nil; commit(1) }.controlSize(.small).disabled(gain == 1)
        }
    }

    private func apply(_ value: Double) {
        commit(value <= -61 ? 0 : pow(10, value / 20))
    }
}
