// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceMixer: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    var hidden = false
    let close, sync, record: () -> Void
    enum Panel: String, CaseIterable { case effects = "Enhance", tracks = "Mix", master = "Master" }
    @State private var panel = Panel.tracks
    @State private var listening = ""
    @State private var ducking = false
    @State private var preview: NLEPlayback?
    private var clips: [NLEClip] {
        SequenceInspectorModel(model.sequence, selection: model.selection, scope: .selected).clips(.audio)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Audio Mixer").font(EditSurfaceStyle.title)
                    Spacer()
                    actions
                    Button("Done", action: close)
                }
                HStack {
                    Text("Audio").font(EditSurfaceStyle.title)
                    Spacer()
                    actions.labelStyle(.iconOnly)
                    Button("Done", action: close)
                }
            }.frame(height: 32)
            Divider()
            Picker("Mixer section", selection: $panel) {
                ForEach(Panel.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).amberControl().labelsHidden()
            let output = model.sequence.settings
            Text(output.audioName + " Master → " + (output.channels > 2 ? "Stereo downmix" : output.audioName) + " monitor · " + output.audioName + " export")
                .font(.caption).foregroundStyle(.secondary)
            if panel != .tracks {
                SequenceMeters(names: output.outputNames, player: preview ?? player, channels: model.sequence.settings.channels)
            }
            if model.audioDrafts.count > 0 { previews }
            switch panel {
            case .tracks:
                strips
            case .master:
                ScrollView {
                    MasterStrip(model: model, hidden: hidden, preview: $preview,
                                draft: masterBinding(model.sequence))
                        .id(model.sequence.id)
                }
            case .effects:
                ScrollView {
                    if clips.count == 1, let clip = clips.first {
                        processing(clip, in: model.sequence.id).id(clip.id)
                    } else {
                        Label("Select one audio clip", systemImage: "waveform")
                            .font(EditSurfaceStyle.title)
                        Text("Edit fades, pan, levels and EQ. Assign Voice and Music roles to duck the music during speech. Use Inspector for batch levels.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(.horizontal, 12).padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).controlSize(.small)
        .sheet(isPresented: $ducking) { StudioDucking(model: model).guideSection("audio-lower-music-automatically-during-speech") }
        .onAppear { panel = model.mixerSection }
        .onChange(of: panel) { model.mixerSection = panel; stop() }
        .onChange(of: hidden) { _, value in if value { stop() } }
        .onChange(of: clips) { stop() }
        .onChange(of: model.generation) { stop() }
        .onChange(of: model.audioDrafts.count) { stop() }
        .onChange(of: player.playing) { if player.playing { stop() } }
        .onDisappear { stop() }
    }

    @ViewBuilder private var actions: some View {
        Button("Sync or Replace…", systemImage: "waveform.path") { stop(); sync() }
            .help("Sync or replace audio")
        Button("Auto Duck Music…", systemImage: "waveform.badge.minus") { stop(); ducking = true }
            .labelStyle(.iconOnly).help("Auto Duck Music")
        Button("Voice-over…", systemImage: "mic") { stop(); record() }
            .help("Record a voice-over")
    }

    private func masterBinding(_ sequence: NLESequence) -> Binding<NLEMastering> {
        Binding(get: { model.audioDrafts.settings(sequence) }, set: {
            guard sequence.id == model.sequence.id else { return }
            model.audioDrafts.set($0, for: sequence)
        })
    }

    private var previews: some View {
        Menu {
            ForEach(model.audioDrafts.targets.sorted { model.audioLabel($0) < model.audioLabel($1) }, id: \.self) { target in
                Menu(model.audioLabel(target)) {
                    if target.sequence == model.sequence.id {
                        Button("Show in Mixer") {
                            if let id = target.clip {
                                model.selection = [id]
                                panel = .effects
                            } else { panel = .master }
                        }
                    }
                    Button("Apply") { stop(); model.applyAudio([target]) }
                    Button("Discard") { stop(); model.audioDrafts.discard([target]) }
                }
            }
        } label: {
            Label("Preview · Not applied (\(model.audioDrafts.count))", systemImage: "waveform.badge.exclamationmark")
                .foregroundStyle(.orange)
        }.disabled(model.busy != nil)
    }

    private var strips: some View {
        let tracks = model.sequence.tracks.filter { $0.kind == .audio }
        let channels = model.sequence.settings.channels
        return GeometryReader { area in
            let height = max(112, min(390, area.size.height - 188))
            let masterWidth = max(108, min(152, area.size.width * 0.235))
            let perTrack = (area.size.width - masterWidth) / CGFloat(max(1, tracks.count)) - 8
            let stripWidth = max(124, min(196, floor(perTrack)))
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    AudioGroupsPane(model: model, hidden: hidden).disabled(model.busy != nil)
                    HStack(alignment: .top, spacing: 8) {
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 8) {
                                if tracks.isEmpty { Text("Add an audio track to mix.").foregroundStyle(.secondary) }
                                ForEach(tracks) { track in
                                    let locked = model.sequence.lockedMember(of: track) != nil
                                    MixerStrip(track: track, monitor: player, channels: channels,
                                               height: height, width: stripWidth, locked: locked) { action in
                                        if let action {
                                            model.update { doc, i in try doc.sequences[i].changeTrack(track.id, action) }
                                        }
                                        player.useMix(model.sequence)
                                    }.disabled(locked || model.busy != nil)
                                }
                            }.padding(.bottom, 12)
                        }
                        VStack(spacing: 7) {
                            Label("Master", systemImage: "speaker.wave.2").font(EditSurfaceStyle.command)
                                .foregroundStyle(EditSurfaceStyle.text)
                            Text(model.sequence.settings.audioName).frame(height: 17)
                            Text("Output").foregroundStyle(.secondary).frame(height: 16)
                            ChannelBars(peaks: player.playing ? player.channelPeaks : [],
                                        channels: channels, label: "Master output")
                                .frame(height: height)
                            let trim = model.sequence.mastering
                            Text(trim?.bypass == true ? "Bypass" : String(format: "%+.1f dB", trim?.trimDB ?? 0))
                                .font(EditSurfaceStyle.clock)
                            Button("Master FX") { panel = .master }.controlSize(.mini)
                        }
                        .font(.caption).padding(10).frame(width: masterWidth)
                        .background(EditSurfaceStyle.icon.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(EditSurfaceStyle.icon.opacity(0.4)))
                    }
                    HStack {
                        if player.overloaded {
                            Label("Clipping risk · Lower the mix", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        } else {
                            Text("Track peaks · Post-fader, pre-master").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(model.sequence.settings.audioName).foregroundStyle(.secondary)
                    }.font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func processing(_ clip: NLEClip, in sequence: UUID) -> some View {
        let target = SequenceAudioDrafts.Target(sequence, clip: clip.id)
        let changes = Binding(get: { model.audioDrafts.settings(clip, in: sequence) }, set: {
            guard model.sequence.id == sequence else { return }
            stop()
            model.audioDrafts.set($0, for: clip, in: sequence)
        })
        let pending = model.audioDrafts.contains(target)
        return VStack(alignment: .leading, spacing: 8) {
            Text(model.audioLabel(target)).font(EditSurfaceStyle.command)
                .lineLimit(1).truncationMode(.middle).help(model.audioLabel(target))
            if pending { Text("Preview · Not applied").font(.caption).foregroundStyle(.orange) }
            HStack {
                Button("Dry") { listen(clip, settings: nil, label: "Dry") }
                Button("Applied") { listen(clip, settings: clip.audio, label: "Applied") }
                Button("Preview") { listen(clip, settings: changes.wrappedValue, label: "Preview") }
                Button("Stop") { stop() }.disabled(preview == nil)
            }.disabled(!model.ready)
            if let preview { MixStatus(player: preview, label: listening) }
            HStack {
                Button("Reset") { changes.wrappedValue = NLEAudioSettings() }
                Button("Discard") { stop(); model.audioDrafts.discard([target]) }.disabled(!pending)
                Button("Apply") { stop(); model.applyAudio([target]) }
                    .amberPrimary().disabled(!pending)
            }
            Divider()
            Picker("Role", selection: changes.role) {
                ForEach(NLEAudioSettings.Role.allCases, id: \.self) { Text($0.rawValue.capitalized) }
            }
            SoundMappingView(model:model,clip:clip,settings:changes)
            StudioRideView(clip:clip,player:player,settings:changes)
            SoundRackView(settings:changes,rate:model.sequence.settings.sampleRate,model:model,clip:clip)
            number("Low dB", changes.lowDB, -12...12)
            number("High dB", changes.highDB, -12...12)
            number("Pan", changes.pan, -1...1).disabled(model.sequence.settings.channels == 1)
            milliseconds("Fade in", changes.fadeIn)
            milliseconds("Fade out", changes.fadeOut)
            milliseconds("Offset", changes.offset)
            Text("Positive offset delays sound inside the clip. Edges are trimmed or silent.").font(.caption)
            if changes.wrappedValue.role == .music {
                Toggle("Duck under voice tracks", isOn: changes.duck).amberControl()
                if changes.wrappedValue.duck { number("Reduction dB", changes.duckDB, -36...0) }
            }
            Toggle("Auto level", isOn: changes.autoLevel).amberControl()
            if changes.wrappedValue.autoLevel { number("Target dB", changes.targetDB, -36 ... -6) }
            Toggle("Noise Gate", isOn: changes.noiseReduction).amberControl()
            if changes.wrappedValue.noiseReduction { number("Gate dB", changes.noiseFloorDB, -80 ... -20) }
        }.disabled(model.busy != nil)
    }

    private func stop() { preview?.pause(); preview = nil }

    private func listen(_ clip: NLEClip, settings: NLEAudioSettings?, label: String) {
        stop()
        player.pause()
        model.viewer.pause()
        do {
            var copy = model.project
            let target = SequenceInspectorModel(model.sequence, selection: model.selection, scope: .selected)
            copy.sequences[model.sequenceIndex] = try target.changing(.audio) { $0.audio = settings }
            try copy.validate()
            let monitor = NLEPlayback()
            let start = clip.localTime(at: player.position) == nil ? clip.start : player.position
            monitor.load(copy, sequenceID: model.sequence.id, at: start)
            monitor.play(ranges: [start..<clip.end])
            listening = label
            preview = monitor
        } catch { model.report(error) }
    }

    private func number(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range).amberControl().accessibilityLabel(title)
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(2)))).monospacedDigit()
        }
    }

    private func milliseconds(_ title: String, _ ticks: Binding<Int64>) -> some View {
        TextField(title + " (ms)", value: Binding(get: { Double(ticks.wrappedValue) / 35280 },
            set: { v in
                guard v.isFinite, abs(v) <= 86400000 else { return }
                ticks.wrappedValue = Int64((v * 35280).rounded())
            }), format: .number.grouping(.never))
    }
}

private struct MixStatus: View {
    @ObservedObject var player: NLEPlayback
    let label: String
    var body: some View {
        Text(player.error ?? (player.playing ? "Listening · " + label : "Preview stopped"))
            .font(.caption)
    }
}

private struct SequenceMeters: View {
    let names: [String]
    @ObservedObject var player: NLEPlayback
    let channels: Int
    var body: some View {
        VStack {
            ForEach(0..<channels, id: \.self) { ch in
                let peak = player.playing && player.channelPeaks.indices.contains(ch) ? player.channelPeaks[ch] : 0
                let db = 20 * log10(max(peak, 0.0001))
                HStack {
                    Text(names[ch])
                    ProgressView(value: max(0, min(1, (db + 60) / 60)))
                        .tint(db > 0 ? .red : db > -6 ? .yellow : .green)
                    Text(peak == 0 ? "−∞ dB" : String(format: "%.1f dB", db)).monospacedDigit()
                }
            }
            if player.playing { Text(String(format:"Master reduction %.1f dB",player.gainReduction)) }
            if player.overloaded { Text("Clipping risk • Lower the mix").foregroundStyle(.orange) }
        }.font(.caption)
    }
}

/// The same scale applies to both taps. Silence is represented by an empty
/// bar, and an overload is announced numerically as well as by colour.
private struct ChannelBars: View {
    let peaks: [Float]
    let channels: Int
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach([0, -12, -24, -36, -48, -60], id: \.self) { mark in
                    if mark != 0 { Spacer(minLength: 0) }
                    Text("\(mark)")
                }
            }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                .padding(.bottom, 14).accessibilityHidden(true)
            ForEach(0..<channels, id: \.self) { ch in
                let channel = channels > 2 ? String(ch+1) : channels == 1 ? "M" : (ch == 0 ? "L" : "R")
                let peak = peaks.indices.contains(ch) ? peaks[ch] : 0
                let db = 20 * log10(max(peak, 0.0001))
                let value = peak == 0 ? "Silent" : String(format: "%.1f dBFS", db)
                VStack(spacing: 3) {
                    GeometryReader { geo in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(.black.opacity(0.65))
                            Capsule().fill(db > 0 ? Color.red : (db > -6 ? .yellow : EditSurfaceStyle.meter))
                                .frame(height: geo.size.height * CGFloat(min(1, max(0, (db + 60) / 60))))
                        }
                    }.frame(width: 11)
                    Text(channel).font(.caption2.monospaced())
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(label) · \(channel)").accessibilityValue(value)
                    .help(channel + " · " + value)
            }
        }
    }
}

private struct MixerStrip: View {
    let track: NLETrack
    @ObservedObject var monitor: NLEPlayback
    let channels: Int
    let height: CGFloat
    let width: CGFloat
    let locked: Bool
    let change: (NLETrackChange?) -> Void
    @State private var draftLevel: Double?
    @State private var draftPan: Double?
    @State private var dragging = false

    private var db: Double { draftLevel ?? min(12, max(-60, 20 * log10(max(0.001, track.gain ?? 1)))) }
    private var pan: Double { draftPan ?? track.pan ?? 0 }
    private var level: Double {
        guard let draftLevel else { return track.gain ?? 1 }
        return draftLevel <= -60 ? 0 : pow(10, draftLevel / 20)
    }

    private func audition() {
        monitor.audition(track.id, level: level, pan: pan)
    }

    private func commit() {
        guard draftLevel != nil || draftPan != nil else { return }
        let action: NLETrackChange = draftLevel == nil ? .pan(pan) : .level(level)
        draftLevel = nil
        draftPan = nil
        change(action)
    }

    private func gesture(_ active: Bool) {
        dragging = active
        if !active { commit() }
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: 4) {
                if locked { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
                Text(track.name).font(EditSurfaceStyle.command).padding(.horizontal, 6).lineLimit(1).truncationMode(.middle)
            }.help(locked ? track.name + " · Unlock linked tracks to edit" : track.name)
            HStack(spacing: 4) {
                Button(track.muted == true ? "Unmute" : "Mute") { change(.mute(track.muted != true)) }
                    .tint(track.muted == true ? .orange : .secondary)
                Button(track.solo == true ? "Unsolo" : "Solo") { change(.solo(track.solo != true)) }
                    .tint(track.solo == true ? .yellow : .secondary)
            }.controlSize(.mini)
            HStack(spacing: 4) {
                Text("L")
                Slider(value: Binding(get: { pan }, set: { draftPan = $0; audition() }),
                       in: -1...1, onEditingChanged: gesture).amberControl()
                    .accessibilityLabel("Pan on " + track.name)
                Text("R")
            }.disabled(channels == 1).padding(.horizontal, 10)
            HStack(spacing: 12) {
                Slider(value: Binding(get: { db }, set: { draftLevel = $0; audition() }),
                       in: -60...12, onEditingChanged: gesture).amberControl()
                    .accessibilityLabel("Level on " + track.name)
                    .accessibilityValue(db <= -60 ? "Silent" : String(format: "%.1f dB", db))
                    .frame(width: height)
                    .rotationEffect(.degrees(-90)).frame(width: 24, height: height)
                ChannelBars(peaks: monitor.playing ? monitor.trackChannelPeaks[track.id] ?? [] : [],
                            channels: channels, label: track.name)
            }.frame(height: height)
            Text(db <= -60 ? "−∞ dB" : String(format: "%.1f dB", db)).font(EditSurfaceStyle.clock)
            HStack(spacing: 4) {
                Button("0 dB") { change(.level(1)) }
                Button("Center") { change(.pan(0)) }.disabled(channels == 1)
            }.controlSize(.mini)
        }
        .font(.caption).padding(.vertical, 10).frame(width: width)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(track.name)
        // Keyboard and accessibility edits may not start a drag session.
        .onChange(of: draftLevel) { if !dragging { commit() } }
        .onChange(of: draftPan) { if !dragging { commit() } }
        .onDisappear {
            if draftLevel != nil || draftPan != nil {
                draftLevel = nil
                draftPan = nil
                change(nil)
            }
        }
    }
}

private struct MasterStrip: View {
    @ObservedObject var model: SequenceEditor
    let hidden: Bool
    @Binding var preview: NLEPlayback?
    @Binding var draft: NLEMastering
    @State private var listening = ""
    @State private var ducking = false
    private var targetID: SequenceAudioDrafts.Target { .init(model.sequence.id) }
    @State private var report: NLEAudioMixer.Loudness?
    @State private var target = -16.0
    @State private var work: Task<Void, Never>?
    @State private var notice: String?

    private var active: NLEMastering { model.sequence.mastering ?? NLEMastering() }
    private var pending: Bool { draft != active }
    private var available: Bool {
        model.ready && model.sequence.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Master output", systemImage: "waveform.path.ecg").font(EditSurfaceStyle.title)
                Spacer()
                Toggle("Bypass", isOn: $draft.bypass).amberControl()
            }
            HStack {
                Menu("Presets") {
                    Button("Dialogue") {
                        draft = NLEMastering(lowCut: true, presenceDB: 2, compressor: true, thresholdDB: -20,
                                             trimDB: 3, limiter: true)
                    }
                    Button("Music") {
                        draft = NLEMastering(bassDB: 1, airDB: 1, compressor: true, thresholdDB: -12,
                                             ratio: 2, attackMS: 30, limiter: true)
                    }
                    Button("Peak Safety") { draft = NLEMastering(limiter: true) }
                    Divider()
                    Button("Reset to Flat") { draft = NLEMastering() }
                }
                Button("Discard") { invalidate(); model.audioDrafts.discard([targetID]) }.disabled(!pending)
                Button("Apply") { invalidate(); model.applyAudio([targetID]) }
                    .amberPrimary().disabled(!pending || model.busy != nil)
            }
            Text(model.audioLabel(targetID)).font(.caption).lineLimit(1)
            if pending {
                Text("Preview · Not applied").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Dry") { listen(nil, label: "Dry") }
                Button("Applied") { listen(model.sequence.mastering, label: "Applied") }
                Button("Preview") { listen(draft, label: "Preview") }
                Button("Stop") { stop() }.disabled(preview == nil)
            }.disabled(!available)
            if let preview { MixStatus(player: preview, label: listening) }
            Divider()
            loudness
            Divider()
            controls.disabled(draft.bypass)
        }
        .disabled(model.busy != nil)
        .onChange(of: draft) { invalidate() }
        .onChange(of: model.generation) { invalidate() }
        .onChange(of: hidden) { if hidden { invalidate() } }
        .onDisappear { invalidate() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Equalizer", systemImage: "slider.horizontal.3").font(.headline)
            Toggle("Low cut at 80 Hz", isOn: $draft.lowCut).amberControl()
            slider("120 Hz", $draft.bassDB, -12...12)
            slider("2.5 kHz", $draft.presenceDB, -12...12)
            slider("9 kHz", $draft.airDB, -12...12)
            Divider()
            Toggle("Compressor", isOn: $draft.compressor).amberControl().font(.headline)
            if draft.compressor {
                slider("Threshold", $draft.thresholdDB, -48...0)
                slider("Ratio", $draft.ratio, 1...12, unit: "∶1")
                slider("Attack", $draft.attackMS, 1...100, unit: " ms", step: 1)
                slider("Release", $draft.releaseMS, 20...500, unit: " ms", step: 5)
            }
            Divider()
            slider("Output", $draft.trimDB, -24...24)
            Toggle("Sample peak limiter", isOn: $draft.limiter).amberControl().font(.headline)
            if draft.limiter {
                slider("Ceiling", $draft.ceilingDB, -12...0)
                Toggle("True Peak guard",isOn:Binding(get:{draft.truePeakGuard == true},set:{draft.truePeakGuard = $0 ? true : nil}))
                Text("Guard reserves extra intersample headroom. Check the encoded file separately.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var loudness: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Whole sequence").font(.headline)
                Spacer()
                if work != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { invalidate() }
                } else {
                    Button("Analyze Mix") { analyze() }.disabled(!available)
                }
            }
            if work == nil {
                Button("Check exported audio…") { checkExport() }
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(.orange) }
            if let report {
                Text("Integrated   " + display(report.integratedLUFS, " LUFS"))
                Text("Momentary max   " + display(report.momentaryMax," LUFS"))
                Text("Short-term max   " + display(report.shortMax," LUFS"))
                Text("Range   " + display(report.rangeLU," LU"))
                Text("True peak (est.)   " + display(report.truePeakDB," dBTP"))
                    .foregroundStyle((report.truePeakDB ?? -99) > draft.ceilingDB ? Color.orange : Color.secondary)
                Text("Sample peak   " + display(report.samplePeakDB, " dBFS"))
                    .foregroundStyle((report.samplePeakDB ?? -99) > 0 ? Color.orange : Color.secondary)
                if let gain = report.normalizedTrim(target: target, bus: draft) {
                    Picker("Target", selection: $target) {
                        ForEach([-23.0, -18, -16, -14], id: \.self) { value in
                            Text(String(format: "%.0f LUFS", value))
                        }
                    }
                    Button("Normalize to " + display(gain, " dB output")) { draft.trimDB = gain }
                    Text("Estimated trim, bounded by sample headroom. Analyze again to verify before applying.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if report.integratedLUFS == nil {
                    Text("Use at least 400 ms of audible material.").font(.caption)
                }
            }
        }.monospacedDigit()
    }

    private func display(_ value: Double?, _ unit: String) -> String {
        value.map { String(format: "%.1f", $0) + unit } ?? "—"
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        unit: String = " dB", step: Double = 0.1) -> some View {
        HStack(spacing: 6) {
            Text(label).frame(width: 65, alignment: .leading)
            Slider(value: value, in: range, step: step).amberControl()
                .accessibilityLabel(label).accessibilityValue(display(value.wrappedValue, unit))
            Text(display(value.wrappedValue, unit)).monospacedDigit().frame(width: 65, alignment: .trailing)
        }
    }

    private func stop() { preview?.pause(); preview = nil }

    private func invalidate() {
        work?.cancel()
        work = nil
        report = nil
        notice = nil
        stop()
    }

    private func listen(_ settings: NLEMastering?, label: String) {
        stop()
        model.player.pause()
        model.viewer.pause()
        var project = model.project
        project.sequences[model.sequenceIndex].mastering = settings
        listening = label
        let monitor = NLEPlayback()
        let position = model.player.position
        monitor.load(project, sequenceID: model.sequence.id, at: position >= model.sequence.duration ? 0 : position)
        monitor.play()
        preview = monitor
    }

    private func checkExport() {
        let open = NSOpenPanel()
        open.canChooseDirectories = false
        guard open.runModal() == .OK, let url = open.url else { return }
        invalidate()
        let maxDB = draft.ceilingDB
        work = Task {
            do {
                let peak = try await AudioPeakMeter.readFile(url)
                try Task.checkCancellation()
                let label = (peak ?? -160) > maxDB ? "Above ceiling" : "Measured"
                notice = url.lastPathComponent + " · " + label + " · " + display(peak," dBTP (est.)")
            } catch {
                if Task.isCancelled { return }
                notice = error.localizedDescription
            }
            work = nil
        }
    }

    private func analyze() {
        invalidate()
        let generation = model.generation
        let project = model.project
        var sequence = model.sequence
        sequence.mastering = draft
        work = Task {
            defer { if !Task.isCancelled { work = nil } }
            do {
                let mixer = try NLEAudioMixer(project: project, sequence: sequence)
                let result = try await mixer.measure()
                guard !Task.isCancelled, generation == model.generation else { return }
                report = result
            } catch {
                if !Task.isCancelled { notice = "Mix analysis failed. Check source audio and media availability." }
            }
        }
    }
}
