// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceMotion: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    let clip: NLEClip
    @State private var property = NLEKeyframe.Property.scale
    @State private var value = 1.0
    @State private var smooth = false
    @State private var transition = NLETransition.Kind.dissolve
    @State private var seconds = 0.3
    @State private var color = "#000000"
    @State private var useAudio = false
    private var video: NLEClip? { model.inspectorClips(.selected, kind: .video).first }
    private var audio: NLEClip? { model.inspectorClips(.selected, kind: .audio).first }
    private var current: NLEClip? { useAudio ? audio : video }
    private var parameter: NLEKeyframe.Property { useAudio ? .gain : property }

    private func modify(_ item: NLEClip, _ edit: (inout NLEClip) throws -> Void) {
        do {
            try model.inspectorChange(.selected, kind: useAudio ? .audio : .video) { copy in
                if copy.id == item.id { try edit(&copy) }
            }
        } catch { model.report(error) }
    }

    var body: some View {
        VStack(alignment: .leading) {
            if video != nil && audio != nil {
                Picker("Layer", selection: $useAudio) {
                    Text("Picture").tag(false)
                    Text("Audio").tag(true)
                }.pickerStyle(.segmented)
            }
            if let item = current {
                Text(item.name.isEmpty ? (useAudio ? "Audio" : "Video") : item.name).bold()
                if !useAudio {
                    if model.project.sources.first(where: { $0.id == item.sourceID })?.isStill == true {
                        SequenceStillMotion(model: model, item: item)
                        Divider()
                    }
                    Picker("Animate", selection: $property) {
                        ForEach(NLEKeyframe.Property.allCases.filter { $0 != .gain }, id: \.self) {
                            Text($0.rawValue.capitalized)
                        }
                    }
                }
                TextField(useAudio ? "Gain (1 = unity)" : "Value", value: $value, format: .number.grouping(.never))
                Toggle("Ease in and out", isOn: $smooth)
                Button("Set Key at Playhead") { put(item, from: nil) }
                    .disabled(item.localTime(at: player.position) == nil)
                keys(item)
                Divider()
                cutControls(item)
            }
        }.disabled(model.selection.count != 1 || model.busy != nil)
        .onAppear { useAudio = video == nil }
        .onChange(of: current, initial: true) {
            if let t = current?.transition { transition = t.kind; color = t.color }
            if let d = current?.transition?.duration ?? current?.audioCrossfade { seconds = Double(d) / Double(NLETime.scale) }
        }
        .onChange(of: parameter) { value = parameter == .gain || parameter == .opacity || parameter == .scale ? 1 : 0 }
        .overlay(alignment: .top) {
            if model.selection.count != 1 { Text("Select a single clip.").padding(5).background(.regularMaterial) }
        }
    }

    private var duration: Int64? {
        guard seconds.isFinite, seconds > 0, seconds <= 86400 else { return nil }
        let ticks = SequenceImport.ticks(seconds)
        return ticks > 0 ? ticks : nil
    }

    private func draft(_ item: NLEClip, duration: Int64) -> NLEClip {
        var result = item
        if useAudio { result.audioCrossfade = duration }
        else {
            result.transition = NLETransition(kind: transition, duration: duration,
                                              color: transition == .dip ? color : "#000000")
        }
        return result
    }

    @ViewBuilder private func cutControls(_ item: NLEClip) -> some View {
        let applied = item.transition?.duration ?? item.audioCrossfade
        if useAudio { Text("Audio Crossfade").bold() }
        else {
            Picker("Cut", selection: $transition) {
                ForEach(NLETransition.Kind.allCases, id: \.self) { kind in
                    Text(label(kind)).tag(kind)
                }
            }
            if transition == .dip { TextField("Dip color", text: $color).help("Hex color, e.g. #FF8800") }
        }
        TextField("Seconds", value: $seconds, format: .number)
        Text("Starts at this clip’s first frame. Leave extra media after the preceding clip.")
            .font(.caption).foregroundStyle(EditSurfaceStyle.secondary).fixedSize(horizontal: false, vertical: true)
        if let duration, useAudio || transition != .dip || NLETitle.validColor(color) {
            let trial = draft(item, duration: duration)
            if !useAudio && model.selection.count == 1 {
                SequenceMotionPreview(model: model, draft: trial, first: item.start,
                                      last: item.start + min(duration, item.duration - 1), label: label(transition))
            }
            HStack {
                Button("Apply") { modify(item) { $0 = trial } }
                    .amberPrimary().disabled(item == trial)
                Button("Remove") { modify(item) { $0.transition = nil; $0.audioCrossfade = nil } }
                    .disabled(applied == nil)
            }
        } else {
            Text(duration == nil ? "Enter a positive length up to 24 hours." : "Use a color such as #FF8800.")
                .font(.caption)
        }
        if let length = applied {
            Button("Play Applied Transition", systemImage: "play.fill") {
                player.pause()
                let end = item.start + length
                player.play(ranges: [max(0, item.start - NLETime.scale)..<(end + min(item.end - end, NLETime.scale))])
            }
        }
    }

    private func label(_ kind: NLETransition.Kind) -> String {
        switch kind {
        case .black: "Fade to Black"
        case .white: "Fade to White"
        case .dissolve: "Cross Dissolve"
        case .dip: "Dip to Color"
        case .softSweep: "Soft Sweep"
        case .splitOpen: "Split Open"
        case .pushUp: "Push Up"
        case .zoomDissolve: "Zoom Dissolve"
        case .pushDown: "Push Down"
        case .irisClose: "Iris Close"
        case .whipPan: "Whip Pan"
        case .spinFade: "Spin Fade"
        default: kind.rawValue.capitalized
        }
    }

    private func keys(_ item: NLEClip) -> some View {
        let list = (item.keyframes ?? []).filter { $0.property == parameter && item.sequenceTime(for: $0) != nil }
            .sorted { $0.source < $1.source }
        return ForEach(list, id: \.source) { k in
            if let t = item.sequenceTime(for: k) {
                HStack {
                    Button(String(format: "%.3fs · %.3f", Double(t) / Double(NLETime.scale), k.value)) {
                        player.seek(t)
                        value = k.value
                        smooth = k.smooth
                    }
                    Menu("Key") {
                        Button("Move to Playhead") { put(item, from: k) }
                        Button("Copy to Playhead") { put(item, from: k, copy: true) }
                        Button("Delete") {
                            modify(item) { $0.keyframes?.removeAll { $0 == k } }
                        }
                    }.fixedSize()
                }
            }
        }
    }

    private func put(_ item: NLEClip, from key: NLEKeyframe?, copy: Bool = false) {
        guard let source = item.sourceTime(at: player.position) else {
            model.message = "Move the playhead inside the selected clip."
            return
        }
        let v = key?.value ?? value
        guard parameter.bounds.contains(v) else {
            model.message = "Choose a value between \(parameter.bounds.lowerBound) and \(parameter.bounds.upperBound)."
            return
        }
        modify(item) { clip in
            var keys = clip.keyframes ?? []
            keys.removeAll { ($0.source == source && $0.property == parameter) || (!copy && $0 == key) }
            keys.append(NLEKeyframe(property: parameter, source: source, value: v, smooth: key?.smooth ?? smooth))
            clip.keyframes = keys
        }
    }
}
