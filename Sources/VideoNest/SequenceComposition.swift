// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension SequenceEditor {
    func arrange(panel: String?, inset: Bool = false) {
        let w = Double(sequence.settings.width), h = Double(sequence.settings.height)
        do {
            try inspectorChange(.selected, kind: .video) { clip in
                var transform = clip.transform ?? NLETransform()
                transform.panel = panel
                transform.fill = panel != nil
                clip.transform = transform
                clip.x = inset ? 0.3 * w : 0
                clip.y = inset ? 0.3 * h : 0
                clip.scale = inset ? 0.33 : 1
            }
        } catch { report(error) }
    }

    /// Add a silent image above the program at this instant. Preserve the
    /// entire original occurrence, its links and its uninterrupted audio.
    func freezeFrame(seconds: Double) throws {
        guard seconds.isFinite, (0.01...86400).contains(seconds), busy == nil else {
            throw SequenceImport.Issue("Choose a freeze duration between 0.01 and 86400 seconds.")
        }
        let target = SequenceInspectorModel(sequence, selection: selection, scope: .selected)
        let at = player.position
        guard let chosen = target.clips(.video).last(where: { $0.localTime(at: at) != nil }),
              let tick = chosen.frozenAt ?? chosen.sourceTime(at: at),
              let source = project.sources.first(where: { $0.id == chosen.sourceID }),
              let frame = source.presentationTime(at: tick) else {
            throw SequenceImport.Issue("Select a visible video clip at the playhead.")
        }
        var copy = project
        var still = chosen.animated(at: at)
        still.transition = nil
        still.keyframes = nil
        // A held frame can be displayed at a source tick between two
        // presentation timestamps. Preserve the mask at that exact instant.
        still.masks = chosen.masks?.map { mask in
            var snapshot = mask
            snapshot.box = mask.sample(at: tick)
            snapshot.keys = []
            return snapshot
        }
        still.id = UUID()
        still.start = at
        still.frozenAt = frame
        still.duration = SequenceImport.ticks(seconds)
        still.linkID = nil
        still.groupID = nil
        still.syncID = nil
        still.syncOffset = nil
        still.name = "Freeze Frame"
        let track = NLETrack(name: "Freeze Frame", kind: .video, clips: [still])
        copy.sequences[sequenceIndex].tracks.append(track)
        try commit(copy)
        selection = [still.id]
    }
}

struct SequenceComposition: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    @State private var offset = CGSize.zero
    @State private var seconds = 2.0
    @State private var freeze = false
    @State private var moveCurve = false
    private struct LayerRequest: Equatable {
        let sequence: UUID
        let revision: UInt64
        let settings: NLESettings
        let clip: NLEClip?
        let tick: Int64?
    }
    @State private var layer: (request: LayerRequest, image: CGImage, extent: CGRect)?
    private var sequence: NLESequence { model.sequence }
    private var target: NLEClip? {
        SequenceInspectorModel(sequence, selection: model.selection, scope: .selected)
            .clips(.video).last { $0.localTime(at: player.position) != nil }
    }

    // Keep the selected layer legible even over a bright or amber image.
    private var layerOutline: some View {
        Rectangle().stroke(.black.opacity(0.78), lineWidth: 3)
            .overlay {
                Rectangle().stroke(EditSurfaceStyle.overlayAccent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 3]))
            }
            .allowsHitTesting(false)
    }

    var body: some View {
        let request = LayerRequest(sequence: sequence.id, revision: model.generation, settings: sequence.settings,
                                   clip: player.playing ? nil : target, tick: player.playing ? nil : player.position)
        VStack(spacing: 5) {
            HStack {
                Text("Composition").font(.headline)
                Spacer()
                if target?.keyframes?.contains(where: { $0.property == .x || $0.property == .y }) == true {
                    Picker("Drag position", selection: $moveCurve) {
                        Text("Key Here").tag(false)
                        Text("Entire Path").tag(true)
                    }.labelsHidden().fixedSize().help("Edit at the playhead or offset every position key")
                }
                Menu("Layout") {
                    Button("Fit") { model.arrange(panel: nil) }
                    Button("Picture in Picture") { model.arrange(panel: nil, inset: true) }
                    Button("Left Half") { model.arrange(panel: "left") }
                    Button("Right Half") { model.arrange(panel: "right") }
                }.disabled(target == nil).fixedSize()
                Button("Freeze…") { freeze = true }.disabled(target == nil)
                    .guideOverlay(freeze ? "inspector-hold-a-frame-while-sound-continues" : "")
                    .popover(isPresented: $freeze) {
                        VStack(alignment: .leading) {
                            Text("Freeze on a new video track").font(.headline)
                            Text("Sound continues underneath.")
                            TextField("Seconds", value: $seconds, format: .number)
                            Button("Add Freeze Frame") {
                                freeze = false
                                do { try model.freezeFrame(seconds: seconds) } catch { model.report(error) }
                            }
                        }.padding().frame(width: 260)
                    }
                Button("Done") { model.composing = false }
            }
            GeometryReader { geo in
                let size = CGSize(width: sequence.settings.width, height: sequence.settings.height)
                let factor = max(0.001, 0.8 * min(geo.size.width / size.width, geo.size.height / size.height))
                let width = size.width * factor, height = size.height * factor
                ZStack {
                    Color(white: 0.13)
                    ZStack {
                        Color.black
                        if let frame = player.frame {
                            Image(decorative: frame, scale: 1).resizable().scaledToFit()
                        }
                    }
                    .frame(width: width, height: height)
                    .overlay { Rectangle().stroke(.white.opacity(0.7)) }
                    if let layer, layer.request == request, request.clip != nil {
                        let outline = layer.extent
                        Image(decorative: layer.image, scale: 1).resizable()
                            .opacity(offset == .zero ? 0.4 : 0.8)
                            .frame(width: outline.width * factor, height: outline.height * factor)
                            .overlay { layerOutline }
                            .offset(x: (outline.midX - size.width / 2) * factor + offset.width,
                                    y: (size.height / 2 - outline.midY) * factor + offset.height)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .mask {
                                Rectangle().overlay {
                                    if offset == .zero {
                                        Rectangle().frame(width: width, height: height).blendMode(.destinationOut)
                                    }
                                }.compositingGroup()
                            }
                        if offset == .zero {
                            layerOutline
                                .frame(width: outline.width * factor, height: outline.height * factor)
                                .offset(x: (outline.midX - size.width / 2) * factor,
                                        y: (size.height / 2 - outline.midY) * factor)
                        }
                    }
                }.frame(width: geo.size.width, height: geo.size.height)
                    .clipped().contentShape(Rectangle())
                    .gesture(DragGesture().onChanged { drag in
                        guard target != nil else { return }
                        player.pause()
                        offset = drag.translation
                    }.onEnded { drag in
                        offset = .zero
                        guard target != nil else { return }
                        do {
                            try model.inspectorChange(.selected, kind: .video) { clip in
                                guard clip.id == target?.id else { return }
                                try TimelineKeys.translate(&clip, dx: drag.translation.width / factor,
                                    dy: drag.translation.height / factor, at: player.position, whole: moveCurve)
                            }
                        } catch { model.report(error) }
                    })
            }
            Text(target == nil ? "Select a clip at the playhead." : "Drag to move. Only the area inside the white frame is exported.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(9)
        .onAppear { player.pause(); model.viewer.pause() }
        .task(id: request) {
            layer = nil
            guard let clip = request.clip, let tick = request.tick else { return }
            do {
                try await Task.sleep(for: .milliseconds(50))
                let picture = try NLEPicture(model.project, sequenceID: request.sequence)
                let value = try await picture.layer(at: tick, clipID: clip.id)
                try Task.checkCancellation()
                guard request.revision == model.generation else { return }
                layer = (request, value.image, value.extent)
            } catch { /* Leave the real program frame visible when a layer is offline. */ }
        }
    }
}
