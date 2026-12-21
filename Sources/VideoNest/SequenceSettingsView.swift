// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension NLESequence {
    func duplicate() -> Self {
        var next = self
        next.id = UUID()
        next.name += " Copy"
        var replacements: [UUID: UUID] = [:]
        func fresh(_ id: UUID) -> UUID {
            if let value = replacements[id] { return value }
            let value = UUID()
            replacements[id] = value
            return value
        }
        next.tracks = tracks.map { input in
            var track = input
            track.id = UUID()
            track.clips = input.clips.map { item in
                var copy = item
                copy.id = fresh(item.id)
                copy.linkID = item.linkID.map(fresh)
                copy.syncID = item.syncID.map(fresh)
                copy.groupID = item.groupID.map(fresh)
                return copy
            }
            return track
        }
        next.marks = marks.map { mark in
            var copy = mark
            copy.id = UUID()
            if case let .clip(id) = mark.anchor { copy.anchor = .clip(fresh(id)) }
            return copy
        }
        return next
    }
}

extension SequenceEditor {
    func copySequence() {
        update { doc, index in
            var copy = doc.sequences[index].duplicate()
            copy.resumePosition = player.position
            doc.sequences.append(copy)
            doc.activeSequenceID = copy.id
        }
    }
}

struct SequenceTargets: View {
    @ObservedObject var model: SequenceEditor
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            destination("Video", .video, $model.routing.video)
            destination("Audio", .audio, $model.routing.audio)
        }.disabled(model.busy != nil)
    }

    private func destination(_ label: String, _ kind: NLETrack.Kind, _ binding: Binding<NLETrackRouting.Target>) -> some View {
        let tracks = TimelineTrackRow.rows(model.sequence, routing: model.routing).filter { $0.track.kind == kind }
        return Picker(label, selection: binding) {
            Text(kind == .video ? "First · V1" : "Match Video").tag(NLETrackRouting.Target.automatic)
            Text("Off").tag(NLETrackRouting.Target.off)
            if case .track(let id) = binding.wrappedValue, !tracks.contains(where: { $0.id == id }) {
                Text("Missing").tag(NLETrackRouting.Target.track(id)).disabled(true)
            }
            ForEach(tracks) { row in
                Text(row.title + (row.track.locked ? " · Locked" : ""))
                    .tag(NLETrackRouting.Target.track(row.id)).disabled(row.track.locked)
            }
        }.help(kind == .video ? "Destination for source picture. Off inserts only sound."
               : "Match Video follows its track number or uses A1 for audio only. Off inserts only picture.")
    }
}

/// The summary stays visible with either sidebar hidden. The same pickers are
/// also used by Source and Media Library, so all three edit the same routing.
struct SequenceTargetMenu: View {
    @ObservedObject var model: SequenceEditor
    let rows: [TimelineTrackRow]
    let manage: () -> Void
    @State private var choosing = false

    private func label(_ kind: NLETrack.Kind) -> String {
        if let row = rows.first(where: { $0.track.kind == kind && $0.targeted }) {
            return row.code + (row.track.locked ? " !" : "")
        }
        let target = kind == .video ? model.routing.video : model.routing.audio
        return (kind == .video ? "Video" : "Audio") + (target == .off ? " Off" : " ?")
    }

    var body: some View {
        let summary = label(.video) + " · " + label(.audio)
        Button { choosing = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                Text(summary).font(EditSurfaceStyle.clock)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .fixedSize().accessibilityLabel("Track Targets").accessibilityValue(summary)
        .help("Picture and sound destinations · ! locked · ? missing. Match Video uses A1 for audio alone.")
        .guideOverlay(choosing ? "tracks-put-a-cutaway-above-dialogue" : "")
        .popover(isPresented: $choosing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Track Targets").font(EditSurfaceStyle.title)
                SequenceTargets(model: model)
                Text("Match Video follows the video track number or uses A1 for audio alone.")
                    .font(EditSurfaceStyle.metadata).foregroundStyle(.secondary)
                Divider()
                Button("Manage Tracks…") { choosing = false; manage() }
            }.frame(width: 248).padding(16)
        }
    }
}

struct SequenceSettingsView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var settings = NLESettings()
    @State private var error: String?
    var body: some View {
        VStack {
            Text("Sequence Settings").font(.title2.bold())
            Form {
                TextField("Name", text: $name)
                HStack {
                    Button("Landscape") { settings.width = 1920; settings.height = 1080 }
                    Button("Portrait") { settings.width = 1080; settings.height = 1920 }
                    Button("Square") { settings.width = 1080; settings.height = 1080 }
                }
                TextField("Width", value: $settings.width, format: .number.grouping(.never))
                TextField("Height", value: $settings.height, format: .number.grouping(.never))
                ColorPicker("Background", selection: Binding(get: {
                    let bg = settings.background ?? NLEBackground()
                    return Color(red: bg.red, green: bg.green, blue: bg.blue)
                }, set: { color in
                    guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                    settings.background = NLEBackground(red: min(1,max(0,c.redComponent)),
                        green: min(1,max(0,c.greenComponent)), blue: min(1,max(0,c.blueComponent)))
                }), supportsOpacity: false)
                Toggle("Blur background video", isOn: Binding(get: { settings.background?.blur ?? false },
                    set: { value in
                        var bg = settings.background ?? NLEBackground()
                        bg.blur = value
                        settings.background = bg
                    })).amberControl()
                Picker("Frame rate", selection: Binding(
                    get: { "\(settings.fpsNumerator)/\(settings.fpsDenominator)" },
                    set: { value in
                        let numbers = value.split(separator: "/").compactMap { Int($0) }
                        if numbers.count == 2 { settings.fpsNumerator = numbers[0]; settings.fpsDenominator = numbers[1] }
                    })) {
                    ForEach(ProjectFormat.rateChoices, id: \.key) { choice in
                        Text(choice.label).tag(choice.key)
                    }
                }
                Picker("Color", selection: $settings.signal) {
                    ForEach(NLESettings.Signal.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if settings.isHLG {
                    Text("HDR uses originals and HEVC Main 10. Monitoring and stills are tone-mapped to SDR.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Audio Settings") { StudioSoundSettings(settings:$settings) }
                if settings.channels > 2 && settings.surround != true {
                    DisclosureGroup("Channel names") {
                        ForEach(settings.outputNames.indices, id: \.self) { i in
                            TextField("Output "+String(i+1),text:Binding(get:{
                                settings.outputNames.indices.contains(i) ? settings.outputNames[i] : ""
                            },set:{ value in
                                var names = settings.outputNames
                                if names.indices.contains(i) { names[i] = value; settings.channelNames = names }
                            }))
                        }
                    }
                }
            }
            Text("Changing the frame rate keeps edit times and resamples pictures on export.").font(.caption)
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          [settings.width, settings.height].allSatisfy({ (16...8192).contains($0) && $0.isMultiple(of: 2) }),
                          settings.frameDuration != nil else {
                        error = "Enter a name and even dimensions between 16 and 8192."
                        return
                    }
                    guard settings.validAudioLayout else {
                        error = "Enter a name for every output channel."
                        return
                    }
                    model.update { doc, i in
                        doc.sequences[i].name = name
                        if doc.sequences[i].matchFirstVideo == true,
                           !ProjectFormat.matches(settings, doc.sequences[i].settings) {
                            doc.sequences[i].matchFirstVideo = false
                        }
                        doc.sequences[i].settings = settings
                    }
                    dismiss()
                }.amberPrimary().keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 420)
            .onAppear { name = model.sequence.name; settings = model.sequence.settings }
    }
}
