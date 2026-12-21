// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceAudioInspector: View {
    @ObservedObject var model: SequenceEditor
    let scope: SequenceInspectorScope
    @State private var menu: SequenceAudioTracks.Menu?
    @State private var unavailable = false
    @State private var db = 0.0
    @State private var problem: String?

    private var clips: [NLEClip] { model.inspectorClips(scope, kind: .audio) }

    private func inputs(_ clips: [NLEClip]) -> [SequenceAudioTracks.Input]? {
        let ids = Set(clips.map(\.sourceID))
        guard model.offline.isDisjoint(with: ids) else { return nil }
        return model.project.sources.filter { ids.contains($0.id) }.map {
            SequenceAudioTracks.Input(url: $0.url, fingerprint: $0.fingerprint)
        }
    }

    var body: some View {
        let target = clips
        let files = inputs(target)
        VStack(alignment: .leading, spacing: 7) {
            if target.isEmpty {
                Text("Choose an audio clip or a picture with linked audio.").foregroundStyle(.secondary)
            } else {
                Text("\(target.count) audio clips · " + (scope == .all ? "All" : "Selection"))
                    .font(.caption).foregroundStyle(.secondary)
                tracks(target, files)
                if target.count == 1, let clip = target.first {
                    let seq = model.sequence.id
                    let key = SequenceAudioDrafts.Target(seq,clip:clip.id)
                    SoundMappingView(model:model,clip:clip,settings:Binding(get:{
                        model.audioDrafts.settings(clip,in:seq)
                    },set:{ model.audioDrafts.set($0,for:clip,in:seq) }))
                    if model.audioDrafts.contains(key) {
                        Button("Apply Audio Preview") { model.applyAudio([key]) }
                        Button("Discard Audio Preview") { model.audioDrafts.discard([key]) }
                    }
                }
                Divider()
                levels(target)
                if target.contains(where: { $0.frozenAt != nil }) {
                    Text("Frozen clips render silence.").foregroundStyle(.secondary)
                }
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
        }
        .controlSize(.small).font(.callout)
        .disabled(model.busy != nil)
        .task(id: files) {
            menu = nil
            unavailable = false
            guard let files, !files.isEmpty else { return }
            do {
                let loaded = try await SequenceAudioTracks.common(files)
                try Task.checkCancellation()
                menu = loaded
            } catch { if !Task.isCancelled { unavailable = true } }
        }
        .onChange(of: target, initial: true) {
            problem = nil
            if case let .single(value) = InspectorValue(target, read: { $0.gain }), value > 0 {
                db = 20 * log10(value)
            } else { db = 0 }
        }
    }

    @ViewBuilder private func tracks(_ target: [NLEClip], _ files: [SequenceAudioTracks.Input]?) -> some View {
        let track = InspectorValue(target, read: { $0.audioIndex ?? 0 })
        if unavailable || files == nil {
            Text("Reconnect the sources to select an audio track.").foregroundStyle(.secondary)
        } else if let menu, menu.inputs == files {
            if menu.options.isEmpty {
                Text("No audio track is available in every source.").foregroundStyle(.secondary)
            } else {
                Menu {
                    ForEach(menu.options) { option in
                        Button(option.title) { setTrack(option.id, menu) }
                    }
                    Divider()
                    Button("Reset to Track 1") { setTrack(0, menu) }
                } label: { Text("Source Track") }
                switch track {
                case let .single(index):
                    if let option = menu.options.first(where: { $0.id == index }) {
                        Text(option.title).font(.caption).fixedSize(horizontal: false, vertical: true)
                    } else { Text("Track unavailable").foregroundStyle(.orange) }
                case .mixed: Text("Mixed tracks").foregroundStyle(.secondary)
                case .empty: EmptyView()
                }
                if menu.inputs.count > 1 {
                    Text("Only track numbers present in every source are shown.").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else { ProgressView("Reading audio tracks…") }
    }

    @ViewBuilder private func levels(_ target: [NLEClip]) -> some View {
        let level = InspectorValue(target, read: { $0.gain })
        HStack {
            Text("Volume")
            Spacer()
            switch level {
            case let .single(gain):
                Text(gain > 0 ? String(format: "%+.2f dB", 20 * log10(gain)) : "Silent").monospacedDigit()
            case .mixed: Text("Mixed").foregroundStyle(.secondary)
            case .empty: EmptyView()
            }
        }
        HStack {
            Slider(value: Binding(get: { min(12, max(-60, db)) }, set: { db = $0 }),
                   in: -60...12, step: 0.5).amberControl().accessibilityLabel("New clip volume in decibels")
            TextField("dB", value: $db, format: .number.precision(.fractionLength(0...3)))
                .frame(width: 58).monospacedDigit().onSubmit { setGain(pow(10, db/20)) }
            Text("dB").font(.caption)
        }
        HStack {
            Button("Apply") { setGain(pow(10, db/20)) }.help("Apply only clip volume")
            Button("Silence") { setGain(0) }
            Button("Reset") { setGain(1) }.help("Reset clip volume to 0 dB")
        }
    }

    private func setTrack(_ index: Int, _ menu: SequenceAudioTracks.Menu) {
        guard menu.inputs == inputs(clips), menu.current, menu.options.indices.contains(index) else {
            problem = "The audio sources changed. Check them before selecting a track."
            return
        }
        guard !clips.contains(where:{ model.audioDrafts.contains(.init(model.sequence.id,clip:$0.id)) }) else {
            problem = "Apply or discard your audio preview before changing streams."
            return
        }
        apply { clip in
            clip.audioIndex = index == 0 ? nil : index
            clip.audio?.studio?.mapping = .automatic
        }
    }

    private func setGain(_ value: Double) {
        guard Float(value).isFinite, value >= 0 else { problem = "Enter a finite level."; return }
        apply { $0.gain = value }
    }

    private func apply(_ change: (inout NLEClip) -> Void) {
        do {
            try model.inspectorChange(scope, kind: .audio, change: change)
            problem = nil
        } catch NLEProject.Failure.locked {
            problem = "Unlock all linked tracks to change these clips."
        } catch { problem = error.localizedDescription }
    }
}
