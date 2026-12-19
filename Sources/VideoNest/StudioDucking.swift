// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Store ordinary clip roles. Preview and output share the sample-driven envelope in NLEAudioMixer.
extension NLESequence {
    func duckedMusic(voice: UUID?, music: UUID, reduction: Double?) throws -> Self {
        guard voice != music, let bed = tracks.firstIndex(where: { $0.id == music && $0.kind == .audio && !$0.clips.isEmpty })
        else { throw SequenceSync.Failure("Choose a separate music track with audio.") }
        var copy = self
        func editable(_ track: NLETrack) throws {
            if let locked = lockedMember(of: track) { throw NLEProject.Failure.locked(locked) }
        }
        try editable(tracks[bed])
        if let reduction {
            guard (1...36).contains(reduction) else { throw NLEProject.Failure.invalidEdit }
            if let voice {
                guard let row = tracks.firstIndex(where: { $0.id == voice && $0.kind == .audio && !$0.clips.isEmpty })
                else { throw SequenceSync.Failure("Choose a voice track with audio.") }
                if tracks[row].clips.contains(where: { $0.audio?.role != .voice }) {
                    try editable(tracks[row])
                    for j in tracks[row].clips.indices {
                        var settings = tracks[row].clips[j].audio ?? NLEAudioSettings()
                        settings.role = .voice
                        settings.duck = false
                        copy.tracks[row].clips[j].audio = settings
                    }
                }
            }
            guard copy.tracks.contains(where: { track in
                track.kind == .audio && track.id != music && track.clips.contains { $0.audio?.role == .voice }
            }) else { throw SequenceSync.Failure("Choose a voice track or record a voice-over first.") }
        }
        for j in tracks[bed].clips.indices {
            var settings = tracks[bed].clips[j].audio ?? NLEAudioSettings()
            if let reduction {
                settings.role = .music
                settings.duckDB = -reduction
            } else if settings.role != .music || !settings.duck { continue }
            settings.duck = reduction != nil
            copy.tracks[bed].clips[j].audio = settings
        }
        return copy
    }
}

struct StudioDucking: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var voice: UUID?
    @State private var music: UUID?
    @State private var depth = 12.0
    @State private var issue: String?
    @StateObject private var monitor = NLEPlayback()
    private var tracks: [NLETrack] { model.sequence.tracks.filter { $0.kind == .audio && !$0.clips.isEmpty } }
    private var selectedMusic: NLETrack? { tracks.first { $0.id == music } }
    private var pending: Bool { model.audioDrafts.targets.contains { $0.sequence == model.sequence.id } }
    private var existing: Bool { selectedMusic?.clips.contains { $0.audio?.duck == true && $0.audio?.role == .music } == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Auto Duck Music", systemImage: "waveform.badge.minus").font(.title2.bold())
            Text("Lower background music while speech is audible. The music returns between phrases.")
            Picker("Voice", selection: $voice) {
                Text("Existing Voice clips only").tag(nil as UUID?)
                ForEach(tracks) { track in
                    Text(track.name).tag(Optional(track.id)).disabled(track.id == music)
                }
            }
            Picker("Music", selection: $music) {
                Text("Choose a track").tag(nil as UUID?)
                ForEach(tracks) { track in
                    Text(track.name).tag(Optional(track.id)).disabled(track.id == voice)
                }
            }
            HStack {
                Text("Reduction")
                Slider(value: $depth, in: 1...36, step: 1).amberControl().accessibilityLabel("Reduction in decibels")
                Text("−\(Int(depth)) dB").monospacedDigit().frame(width: 60)
            }
            Text("Sets roles for all clips on the chosen tracks. Every audible Voice clip triggers ducking, including room noise. Use a separate dialogue track.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if pending { Text("Apply or discard your pending mix changes first.").foregroundStyle(.orange) }
            else if tracks.count < 2 { Text("Add voice and music on separate tracks first.").foregroundStyle(.secondary) }
            if let error = issue ?? monitor.error { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button(monitor.playing ? "Stop" : "Preview") {
                    if monitor.playing { monitor.pause() } else { perform(preview: true) }
                }.disabled(pending || !model.canPreview || music == nil || tracks.count < 2)
                if existing { Button("Disable Ducking") { perform(disable: true) }.disabled(pending) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { perform() }.amberPrimary().disabled(music == nil || tracks.count < 2 || pending || model.busy != nil)
            }
        }
        .padding(22).frame(width: 490)
        .onAppear {
            model.player.pause()
            music = tracks.first { $0.clips.contains { $0.audio?.role == .music } }?.id
            if !tracks.contains(where: { $0.clips.contains { $0.audio?.role == .voice } }) {
                voice = tracks.first { $0.id != music }?.id
            }
        }
        .onChange(of: voice) { reset() }
        .onChange(of: music) {
            reset()
            if let db = selectedMusic?.clips.first(where: { $0.audio?.duck == true })?.audio?.duckDB {
                depth = max(1, -db)
            }
        }
        .onChange(of: depth) { reset() }
        .onDisappear { monitor.shutdown() }
    }

    private func reset() { monitor.pause(); issue = nil }

    private func perform(preview: Bool = false, disable: Bool = false) {
        guard let music, !pending, !model.closed, model.busy == nil else { return }
        reset()
        do {
            var candidate = model.project
            let mix = try model.sequence.duckedMusic(voice: voice, music: music, reduction: disable ? nil : depth)
            candidate.sequences[model.sequenceIndex] = mix
            if preview {
                let position = model.player.position < mix.duration ? model.player.position : 0
                monitor.load(candidate, sequenceID: mix.id, at: position)
                monitor.play(ranges: [position..<min(mix.duration, position + 15 * NLETime.scale)])
            } else {
                try model.commit(candidate)
                dismiss()
            }
        } catch { issue = error.localizedDescription }
    }
}
