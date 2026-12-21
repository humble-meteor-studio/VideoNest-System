// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import CoreImage

extension NLESequence {
    mutating func changePicture(_ ids: Set<UUID>, _ edit: (inout NLEClip) throws -> Void) throws {
        let affected = related(ids)
        guard !tracks.contains(where: { $0.locked && $0.clips.contains { affected.contains($0.id) } })
        else { throw SequenceImport.Issue("Unlock the linked tracks before applying picture changes.") }
        var pending = ids
        for i in tracks.indices where tracks[i].kind == .video {
            for j in tracks[i].clips.indices where pending.remove(tracks[i].clips[j].id) != nil {
                try edit(&tracks[i].clips[j])
            }
        }
        guard !ids.isEmpty && pending.isEmpty else { throw NLEDocument.Failure.conflict }
    }
}

struct SequencePicturePanel: View {
    @ObservedObject var model: SequenceEditor
    let color: Bool
    @State private var applyToLayer = false
    @State private var copiedGrade: NLEAdjustments?
    @State private var copiedEffects: [PictureEffect]?
    @State private var tools77 = false
    @State private var gradeSheet = false
    @State private var titles = false
    @State private var analyzing = false
    @State private var analysis: Task<Void, Never>?

    private var clips: [NLEClip] {
        let linked = model.sequence.related(model.selection)
        return model.sequence.tracks.filter { $0.kind == .video }.flatMap(\.clips).filter { linked.contains($0.id) }
    }
    private var start: Int64 { model.inPoint }
    private var end: Int64 { min(model.outPoint ?? model.sequence.duration, model.sequence.duration) }

    var body: some View {
        let selected = clips
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let clip = selected.first {
                    Button("Motion & Color Match…", systemImage:"viewfinder") {
                        model.player.pause()
                        tools77 = true
                    }.sheet(isPresented:$tools77) {
                        MotionPanel77(model:model,clip:clip,items:selected,color:color).guideSection("transitions-animate-a-zoom")
                    }
                }
                if color {
                    PictureScopes(player: model.player).id(model.sequence.id)
                    Text("8-bit preview · Check final bit depth in Deliver")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Button("Compare, Curves & LUT…") { gradeSheet = true }
                        .disabled(model.sequence.duration == 0)
                    if let first = selected.first {
                        selection(first, count: selected.count)
                        colorTools(first, selected)
                    } else { hint }
                } else {
                    Picker("Apply to", selection: $applyToLayer) {
                        Text("Clip").tag(false)
                        Text("Adjustment Layer").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                    if applyToLayer {
                        Text("After picture layers, before titles. Fixed In–Out range.")
                            .foregroundStyle(.secondary)
                        Text(SequenceText.timestamp(start) + " – " + SequenceText.timestamp(end)).monospacedDigit()
                    } else if let clip = selected.first {
                        selection(clip, count: selected.count)
                    } else { hint }
                    if !applyToLayer, selected.count == 1, let clip = selected.first {
                        EffectComparison(model: model, player: model.player, clip: clip)
                            .id(clip.id)
                    }
                    if !applyToLayer, selected.count == 1, let clip = selected.first {
                        SelectivePictureTools(model: model, player: model.player, clip: clip)
                            .id(clip.id)
                    } else if !applyToLayer && selected.count > 1 {
                        Text("Select one clip to edit Chroma Key and Masks.").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Titles and Subtitles…", systemImage: "textformat") {
                        model.player.pause()
                        titles = true
                    }.disabled(model.sequence.duration == 0)
                    PictureLibrary(model: model, player: model.player) { add($0, to: selected) }
                        .id(model.tabID)
                        .disabled(applyToLayer ? start >= end : selected.isEmpty)
                    if applyToLayer {
                        layerStack
                    } else if let first = selected.first {
                        clipTools(first, selected)
                    }
                }
            }
            .disabled(model.busy != nil || analyzing)
            .padding(12)
            if analyzing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Analyzing motion…")
                    Button("Cancel") { analysis?.cancel() }
                }.padding(.bottom)
            }
        }
        .controlSize(.small)
        .onDisappear { analysis?.cancel() }
        .sheet(isPresented: $titles) { SequenceTitlesView(model: model).guideSection("titles-add-a-lower-third") }
        .sheet(isPresented: $gradeSheet) { SequenceColorView(model: model).guideSection("color-balance-a-shot") }
    }

    private var hint: some View {
        Label("Select a video clip on the timeline.", systemImage: "cursorarrow.click")
            .foregroundStyle(.secondary)
    }

    private func selection(_ first: NLEClip, count: Int) -> some View {
        let name = first.name.isEmpty ? model.project.sources.first { $0.id == first.sourceID }?.url.lastPathComponent : first.name
        return Text(count > 1 ? "\(count) video clips selected" : name ?? "Video").font(.headline)
            .lineLimit(1).truncationMode(.middle).help(name ?? "Video")
    }

    private func edit(_ items: [NLEClip], _ change: (inout NLEClip) throws -> Void) {
        model.player.pause()
        model.update { doc, index in try doc.sequences[index].changePicture(Set(items.map(\.id)), change) }
    }

    private func add(_ effect: PictureEffect.Kind, to items: [NLEClip]) {
        if applyToLayer {
            let item = PictureLayer(start: start, end: end, effect: .init(kind: effect))
            model.player.pause()
            model.update { doc, index in
                var stack = doc.sequences[index].pictureLayers ?? []
                guard stack.count < 16 else { throw SequenceImport.Issue("Remove a layer before adding another.") }
                stack.append(item)
                doc.sequences[index].pictureLayers = stack
            }
        } else {
            edit(items) { clip in
                var stack = clip.pictureEffects ?? []
                guard stack.count < 8 else { throw SequenceImport.Issue("Use up to eight effects per clip.") }
                stack.append(.init(kind: effect))
                clip.pictureEffects = stack
            }
        }
    }

    @ViewBuilder private func clipTools(_ clip: NLEClip, _ items: [NLEClip]) -> some View {
        HStack {
            Button("Copy Stack") { copiedEffects = clip.pictureEffects }
                .disabled(items.count != 1 || clip.pictureEffects == nil)
            Button("Paste Stack") { edit(items) { $0.pictureEffects = copiedEffects } }
                .disabled(copiedEffects == nil).help("Replace the effect stack only. Masks and chroma key stay in place.")
        }
        Picker("Clip blend", selection: Binding(get: { clip.blendMode ?? .normal }, set: { mode in
            edit(items) { $0.blendMode = mode == .normal ? nil : mode }
        })) {
            ForEach(PictureEffect.Blend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.help("Combine this picture with the visible tracks below.")
        if items.count == 1 {
            let stack = clip.pictureEffects ?? []
            PictureRecipes77(effects: stack, blend: clip.blendMode, limit: 8, label: "Replace Stack With…") { recipe in
                edit([clip]) {
                    $0.pictureEffects = recipe.effects
                    $0.blendMode = recipe.clipBlend
                }
            }
            if !stack.isEmpty {
                Button("Reset Effect Stack") { edit([clip]) { $0.pictureEffects = nil } }
            }
            ForEach(stack.indices, id: \.self) { i in
                PictureEffectRow(value: stack[i], index: i) { action in
                    edit([clip]) { target in
                        var list = target.pictureEffects ?? []
                        guard list == stack else { throw NLEDocument.Failure.conflict }
                        switch action {
                        case .delete: list.remove(at: i)
                        case .earlier: list.swapAt(i, i-1)
                        case .change(let value): list[i] = value
                        }
                        target.pictureEffects = list.isEmpty ? nil : list
                    }
                }
            }
            Divider()
            Label("Stabilization", systemImage: "video").font(.headline)
            if let motion = clip.stabilization {
                Text("Stabilized · \(motion.samples.count) frames · \(motion.margin.formatted(.percent.precision(.fractionLength(1)))) edge crop")
                Button("Remove Stabilization") { edit([clip]) { $0.stabilization = nil } }
            } else {
                Text("Smooths horizontal and vertical shake. Crops up to 6% per edge.").foregroundStyle(.secondary)
                Button("Analyze & Stabilize") { stabilize(clip) }
                    .disabled(!model.ready || clip.frozenAt != nil ||
                              model.project.sources.first(where: { $0.id == clip.sourceID })?.isStill == true)
            }
        }
    }

    @ViewBuilder private var layerStack: some View {
        let stack = model.sequence.pictureLayers ?? []
        Divider()
        Text("Adjustment Layers · \(stack.count)").font(.headline)
        PictureRecipes77(effects: stack.map(\.effect), blend: nil, limit: start < end ? 16 - stack.count : 0,
                         label: "Add Combination at In–Out…") { recipe in
            model.player.pause()
            model.update { doc, index in
                guard start < end, (doc.sequences[index].pictureLayers ?? []) == stack,
                      stack.count + recipe.effects.count <= 16 else { throw NLEDocument.Failure.conflict }
                doc.sequences[index].pictureLayers = stack + recipe.effects.map {
                    PictureLayer(start: start, end: end, effect: $0)
                }
            }
        }
        Text("Combinations use the current In–Out range. Up to 16 layers.").font(.caption).foregroundStyle(.secondary)
        ForEach(stack.indices, id: \.self) { i in
            let layer = stack[i]
            Text(SequenceText.timestamp(layer.start) + " – " + SequenceText.timestamp(layer.end))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button("Set Layer to In–Out") {
                model.player.pause()
                model.update { doc,index in
                    guard var list = doc.sequences[index].pictureLayers, list == stack,
                          start < end else { throw NLEDocument.Failure.conflict }
                    list[i].start = start
                    list[i].end = end
                    doc.sequences[index].pictureLayers = list
                }
            }.disabled(start >= end || (layer.start == start && layer.end == end))
            PictureEffectRow(value: layer.effect, index: i) { action in
                model.player.pause()
                model.update { doc, index in
                    guard var list = doc.sequences[index].pictureLayers, list == stack else { throw NLEDocument.Failure.conflict }
                    switch action {
                    case .delete: list.remove(at: i)
                    case .earlier: list.swapAt(i, i-1)
                    case .change(let value): list[i].effect = value
                    }
                    doc.sequences[index].pictureLayers = list.isEmpty ? nil : list
                }
            }
        }
    }

    private func stabilize(_ clip: NLEClip) {
        let generation = model.generation
        let sequenceID = model.sequence.id
        model.player.pause()
        analyzing = true
        analysis = Task {
            defer { analyzing = false; analysis = nil }
            do {
                let reader = try NLEPicture(model.project, sequenceID: sequenceID)
                let motion = try await reader.analyzeMotion(clip)
                try Task.checkCancellation()
                guard model.generation == generation, !model.closed, model.busy == nil else { throw NLEDocument.Failure.conflict }
                edit([clip]) { $0.stabilization = motion }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { model.report(error) }
            }
        }
    }

    @ViewBuilder private func colorTools(_ clip: NLEClip, _ items: [NLEClip]) -> some View {
        HStack {
            Button("Copy Grade") { copiedGrade = clip.adjustments }
                .disabled(items.count != 1 || clip.adjustments == nil)
            Button("Paste Grade") { edit(items) { $0.adjustments = copiedGrade } }
                .disabled(copiedGrade == nil).help("Replace color settings on all selected video clips")
        }
        CinematicMenu(grade: items.count == 1 ? clip.adjustments : nil) { look in
            edit(items) { $0.adjustments = look.grade }
        }
        if items.count == 1 {
            let grade = clip.adjustments ?? NLEAdjustments()
            let wheels = grade.wheels ?? Array(repeating: PictureWheel(), count: 3)
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { index in
                    PictureWheelControl(name: ["Shadows", "Midtones", "Highlights"][index], value: wheels[index]) { value in
                        var colors = wheels
                        colors[index] = value
                        edit([clip]) { item in
                            var next = item.adjustments ?? NLEAdjustments()
                            next.wheels = colors
                            item.adjustments = next
                        }
                    }
                }
            }
            Divider()
            correction("Exposure", \.exposure, clip, -4...4)
            correction("Contrast", \.contrast, clip, 0...2)
            correction("Saturation", \.saturation, clip, 0...2)
            correction("Temperature", \.temperature, clip, 2000...12000)
            correction("Tint", \.tint, clip, -100...100)
            correction("Intensity", \.intensity, clip, 0...1)
            Button("Reset Grade") { edit([clip]) { $0.adjustments = nil } }
        }
    }

    private func correction(_ name: String, _ path: WritableKeyPath<NLEAdjustments, Double>,
                            _ clip: NLEClip, _ range: ClosedRange<Double>) -> some View {
        PictureSlider(name: name, value: (clip.adjustments ?? .init())[keyPath: path], range: range) { value in
            edit([clip]) { item in
                var grade = item.adjustments ?? NLEAdjustments()
                grade[keyPath: path] = value
                item.adjustments = grade
            }
        }
    }
}

struct PictureSlider: View {
    var name: String
    var value: Double
    var range: ClosedRange<Double>
    var commit: (Double) -> Void
    @State private var preview: Double?
    @State private var editing = false
    private func finish() {
        guard let preview else { return }
        self.preview = nil
        if preview != value { commit(preview) }
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(name)
                Spacer()
                Text((preview ?? value).formatted(.number.precision(.fractionLength(0...2)))).monospacedDigit()
            }
            Slider(value: Binding(get: { preview ?? value }, set: { preview = $0 }), in: range) { editing in
                self.editing = editing
                if !editing { finish() }
            }.amberControl().accessibilityLabel(name)
                .onChange(of: preview) { if !editing { finish() } }
                .onChange(of: value) { preview = nil }
        }
    }
}

private struct PictureEffectRow: View {
    enum Action { case delete, earlier, change(PictureEffect) }
    let value: PictureEffect
    let index: Int
    var perform: (Action) -> Void

    var body: some View {
        VStack {
            HStack {
                Toggle(value.kind.rawValue, isOn: Binding(get: { value.enabled }, set: { flag in
                    var next = value
                    next.enabled = flag
                    perform(.change(next))
                })).amberControl()
                Spacer()
                Button("Move earlier", systemImage: "arrow.up") { perform(.earlier) }
                    .labelStyle(.iconOnly).disabled(index == 0).help("Move earlier in processing order")
                Button("Remove", systemImage: "xmark.circle") { perform(.delete) }.labelStyle(.iconOnly)
            }
            Picker("Blend", selection: Binding(get: { value.blendMode ?? .normal }, set: { mode in
                var next = value
                next.blendMode = mode == .normal ? nil : mode
                perform(.change(next))
            })) {
                ForEach(PictureEffect.Blend.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.disabled(!value.enabled)
            if value.kind == .directional {
                PictureSlider(name: "Angle °", value: value.degrees ?? 30, range: -180...180) { degrees in
                    var next = value
                    next.degrees = degrees
                    perform(.change(next))
                }.disabled(!value.enabled)
            }
            PictureSlider(name: "Intensity", value: value.intensity, range: 0...1) { amount in
                var next = value
                next.intensity = amount
                perform(.change(next))
            }.disabled(!value.enabled)
        }
        .padding(8).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct PictureWheelControl: View {
    var name: String
    var value: PictureWheel
    var commit: (PictureWheel) -> Void
    @State private var preview: PictureWheel?

    var body: some View {
        VStack(spacing: 4) {
            let point = preview ?? value
            Circle()
                .fill(AngularGradient(colors: [.red, Color(nsColor: .magenta), .blue, .cyan, .green, .yellow, .red], center: .center))
                .overlay(Circle().fill(RadialGradient(colors: [.gray, .clear], center: .center, startRadius: 0, endRadius: 36)))
                .overlay(Circle().strokeBorder(.white, lineWidth: 2).frame(width: 11, height: 11)
                    .shadow(radius: 2).offset(x: point.x * 32, y: -point.y * 32))
                .frame(width: 72, height: 72)
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    let x = ($0.location.x - 36) / 32
                    let y = (36 - $0.location.y) / 32
                    let r = max(1, hypot(x, y))
                    preview = PictureWheel(x: x / r, y: y / r)
                }.onEnded { _ in
                    if let preview { commit(preview); self.preview = nil }
                })
                .accessibilityLabel(name)
            Text(name).font(.caption)
            Button("Reset") { commit(.init()) }.buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Reset " + name)
        }.frame(maxWidth: .infinity)
    }
}

/// Compare two renders of this occurrence at the same sequence tick. The
/// preview is isolated so other layers never conceal a change to this clip.
private struct EffectComparison: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    let clip: NLEClip
    @State private var pair: (Request, CGImage, CGImage)?
    @State private var issue: String?
    struct Request: Equatable {
        let tab, sequence, clip, source: UUID
        let tick: Int64
        let generation: UInt64
    }

    var body: some View {
        if player.playing {
            Text("Pause to compare effects on this clip.").font(.caption)
        } else if clip.localTime(at: player.position) == nil {
            Button("Go to selected clip") { player.seek(clip.start) }
        } else if model.offline.contains(clip.sourceID) {
            Text("Reconnect the original to compare effects.").foregroundStyle(.orange)
        } else if clip.pictureEffects?.isEmpty == false {
            let request = Request(tab: model.tabID, sequence: model.sequence.id, clip: clip.id,
                                  source: clip.sourceID, tick: player.position, generation: model.generation)
            VStack(alignment: .leading, spacing: 5) {
                Text("Isolated clip · " + SequenceText.timestamp(request.tick)).font(.caption)
                HStack {
                    if let pair, pair.0 == request {
                        sample(pair.1, "FX off")
                        sample(pair.2, "Current")
                    } else if let issue {
                        Text(issue).font(.caption).foregroundStyle(.orange)
                    } else {
                        ProgressView("Comparing…").controlSize(.small)
                    }
                }
            }.task(id: request) {
                issue = nil
                do {
                    try await Task.sleep(for: .milliseconds(90))
                    var solo = clip
                    solo.linkID = nil
                    solo.groupID = nil
                    solo.transition = nil
                    solo.audioCrossfade = nil
                    let seq = NLESequence(name: "Compare", settings: model.sequence.settings,
                                          tracks: [.init(name: "Clip", kind: .video, clips: [solo])])
                    var project = NLEProject(sources: model.project.sources.filter { $0.id == solo.sourceID }, sequences: [seq])
                    let current = try NLEPicture(project, sequenceID: seq.id)
                    project.sequences[0].tracks[0].clips[0].pictureEffects = nil
                    let original = try NLEPicture(project, sequenceID: seq.id)
                    async let before = original.frame(at: request.tick)
                    async let after = current.frame(at: request.tick)
                    let images = try await (before, after)
                    try Task.checkCancellation()
                    guard model.tabID == request.tab, model.sequence.id == request.sequence,
                          model.generation == request.generation, player.position == request.tick else { return }
                    pair = (request, images.0, images.1)
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription }
                }
            }
        }
    }

    private func sample(_ image: CGImage, _ label: String) -> some View {
        VStack {
            Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxHeight: 108)
            Text(label).font(.caption)
        }
    }
}

private struct PictureLibrary: View {
    @ObservedObject var model: SequenceEditor
    @State private var query = ""
    @State private var category: PictureEffect.Category?
    @State private var favoritesOnly = false
    @State private var motion: PictureEffect.Kind?
    @AppStorage("Studio10.pictureFavorites") private var saved = ""
    private var favorites: Set<String> { Set(saved.components(separatedBy: "|")) }
    private var visible: [PictureEffect.Kind] {
        PictureEffect.Kind.allCases.filter { kind in
            (!favoritesOnly || favorites.contains(kind.rawValue)) &&
            (category == nil || kind.category == category) &&
            (query.isEmpty || kind.rawValue.localizedCaseInsensitiveContains(query))
        }
    }

    private func controls(_ kind: PictureEffect.Kind) -> some View {
        let favorite = favorites.contains(kind.rawValue)
        return HStack {
            Button {
                var values = favorites
                if favorite { values.remove(kind.rawValue) } else { values.insert(kind.rawValue) }
                saved = values.filter { !$0.isEmpty }.sorted().joined(separator: "|")
            } label: { Image(systemName: favorite ? "star.fill" : "star") }
                .foregroundStyle(favorite ? EditSurfaceStyle.accent : .primary)
                .help(favorite ? "Remove from favorites" : "Add to favorites")
            Button { motion = motion == kind ? nil : kind } label: {
                Image(systemName: motion == kind ? "xmark.circle" : "play.circle")
            }.disabled(frame == nil || player.playing).help("Preview this effect on Program")
        }.buttonStyle(.plain)
    }
    @ObservedObject var player: NLEPlayback
    var add: (PictureEffect.Kind) -> Void
    @State private var images: [PictureEffect.Kind: CGImage] = [:]
    @State private var sampled: CGImage?
    private var frame: CGImage? {
        player.frameTick == player.position ? player.frame : nil
    }
    var body: some View {
        VStack(alignment: .leading) {
            Text(player.playing ? "Pause for samples" : (frame == nil ? "Waiting for Program" :
                (sampled === frame ? "Sampled from Program · 8-bit SDR" : "Sampling Program…")))
                .font(.caption).foregroundStyle(.secondary)
            TextField("Find effect", text: $query)
            HStack {
                Picker("Category", selection: $category) {
                    Text("All Effects").tag(Optional<PictureEffect.Category>.none)
                    ForEach(PictureEffect.Category.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.labelsHidden()
                Toggle("Favorites", isOn: $favoritesOnly).amberControl()
            }
            if let motion, !player.playing, visible.contains(motion) {
                PictureMotionSample77(model: model, player: player, kind: motion)
            }
            if visible.isEmpty { Text("No matching effects").foregroundStyle(.secondary) }
            LazyVGrid(columns: [.init(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                ForEach(visible, id: \.self) { kind in
                    VStack(spacing: 4) {
                    Button { add(kind) } label: {
                        VStack(spacing: 4) {
                            Color.black.aspectRatio(16/9, contentMode: .fit).overlay {
                                if !player.playing, sampled === frame, let image = images[kind] {
                                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                                } else {
                                    Image(systemName: "photo")
                                }
                            }.clipShape(RoundedRectangle(cornerRadius: 4))
                            Text(kind.rawValue)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Add " + kind.rawValue)
                    controls(kind)
                    }
                }
            }
        }
        .task(id: player.playing ? nil : frame.map(ObjectIdentifier.init)) {
            guard !player.playing else { return }
            guard let frame else { sampled = nil; images = [:]; return }
            let thumbnails = await PictureSamples.effects(frame)
            if !Task.isCancelled, frame === self.frame, !player.playing {
                images = thumbnails
                sampled = frame
            }
        }
    }
}

private struct PictureScopes: View {
    @ObservedObject var player: NLEPlayback
    @State private var image: CGImage?
    @State private var mode = PictureSamples.Scope.wave
    @State private var sampled: CGImage?
    @State private var sampledMode: PictureSamples.Scope?
    @State private var tick: Int64 = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Video scope", selection: $mode) {
                ForEach(PictureSamples.Scope.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }.amberControl().pickerStyle(.segmented).labelsHidden()
            Color.black.overlay {
                if let image, sampledMode == mode, player.frameTick != nil, player.playing || sampled === player.frame {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else if player.frame == nil {
                    Text("No picture").foregroundStyle(.secondary)
                } else { ProgressView("Measuring…").controlSize(.small) }
            }.frame(height: 124).clipShape(RoundedRectangle(cornerRadius: 5))
            Text(mode == .vector ? "Program · Rec.709 Cb / Cr" : "Program · 0–100% · Rec.709")
                .font(.caption).foregroundStyle(.secondary)
            if let sampled, sampledMode == mode, player.frameTick != nil, player.playing || sampled === player.frame {
                Text(SequenceText.timestamp(tick) + " · \(sampled.width) × \(sampled.height) · 8-bit SDR")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }.task(id: mode) {
            // Do not schedule a new image processing task for every frame.
            var last: CGImage?
            while !Task.isCancelled {
                if let frame = player.frame, let time = player.frameTick {
                    if last !== frame {
                        let selected = mode
                        let scope = await PictureSamples.scope(frame, selected)
                        guard !Task.isCancelled, selected == mode else { return }
                        if player.frame === frame, player.frameTick == time || player.playing {
                            image = scope
                            sampledMode = selected
                            sampled = frame
                            tick = time
                            last = frame
                        }
                    }
                } else { image = nil; sampled = nil; last = nil }
                try? await Task.sleep(for: .milliseconds(130))
            }
        }
    }
}

enum PictureSamples {
    enum Scope: String, CaseIterable, Sendable {
        case wave = "Waveform", parade = "RGB Parade", vector = "Vectorscope"
    }

    @concurrent static func effects(_ frame: CGImage) async -> [PictureEffect.Kind: CGImage] {
        let context = CIContext(options: [.cacheIntermediates: false])
        let ratio = min(1, 256 / Double(max(frame.width, frame.height)))
        let small = CIImage(cgImage: frame).transformed(by: .init(scaleX: ratio, y: ratio))
        guard let downsampled = context.createCGImage(small, from: small.extent) else { return [:] }
        let source = CIImage(cgImage: downsampled)
        var result: [PictureEffect.Kind: CGImage] = [:]
        for kind in PictureEffect.Kind.allCases {
            if Task.isCancelled { break }
            let effect = PictureEffect(kind: kind).applied(to: source)
            result[kind] = context.createCGImage(effect, from: source.extent)
        }
        return result
    }

    @concurrent static func scope(_ frame: CGImage, _ mode: Scope) async -> CGImage? {
        let w = mode == .vector ? 256 : 510
        let h = 256
        let ratio = min(1, 512 / Double(max(frame.width, frame.height)))
        let sx = max(1, Int(round(ratio * Double(frame.width))))
        let sy = max(1, Int(round(ratio * Double(frame.height))))
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.itur_709),
              let image = CGContext(data: nil, width: sx, height: sy, bitsPerComponent: 8, bytesPerRow: sx*4,
                                    space: space, bitmapInfo: format),
              let samples = image.data?.assumingMemoryBound(to: UInt8.self),
              let out = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                  space: space, bitmapInfo: format),
              let pixels = out.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // The samples pointer borrows the bitmap context’s storage.
        defer { withExtendedLifetime(image) {} }
        image.draw(frame, in: CGRect(x: 0, y: 0, width: sx, height: sy))
        out.setFillColor(gray: 0, alpha: 1)
        out.fill(.init(x: 0, y: 0, width: w, height: h))
        out.setStrokeColor(gray: 0.26, alpha: 1)
        out.setLineWidth(1)
        if mode == .vector {
            for r in [48, 96, 126] { out.strokeEllipse(in: CGRect(x: 128-r, y: 128-r, width: r*2, height: r*2)) }
            out.strokeLineSegments(between: [.init(x: 128, y: 0), .init(x: 128, y: 256),
                                             .init(x: 0, y: 128), .init(x: 256, y: 128)])
        } else {
            for y in [1,64,128,192,255] { out.strokeLineSegments(between: [.init(x: 0, y: y), .init(x: w, y: y)]) }
        }
        func trace(_ x: Int, _ level: Int, _ channel: Int) {
            let at = 4*((255 - min(255, max(0,level)))*w + min(w-1,max(0,x))) + channel
            pixels[at] = UInt8(clamping: Int(pixels[at]) + 58)
        }
        for y in 0..<sy {
            for x in 0..<sx {
                let i = (y*sx+x)*4
                let r = Double(samples[i]), g = Double(samples[i+1]), b = Double(samples[i+2])
                let luma = 0.2126*r + 0.7152*g + 0.0722*b
                switch mode {
                case .wave:
                    let px = x*w/sx
                    trace(px, Int(luma.rounded()), 1)
                    trace(px, Int(luma.rounded()), 2)
                case .parade:
                    for c in 0..<3 { trace(c*170+x*170/sx, Int(samples[i+c]), c) }
                case .vector:
                    let u = Int((128 + (b-luma)/1.8556).rounded())
                    let v = Int((128 + (r-luma)/1.5748).rounded())
                    trace(u, v, 1)
                    trace(u, v, 2)
                }
            }
        }
        return out.makeImage()
    }
}
