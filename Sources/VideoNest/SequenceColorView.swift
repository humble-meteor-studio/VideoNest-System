// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct SequenceColorView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var draft = [UUID: NLEAdjustments]()
    @State private var position: Int64 = 0
    @State private var playing = false
    @State private var before: CGImage?
    @State private var after: CGImage?
    @State private var split = true
    @State private var divider: CGFloat = 0.5
    @State private var histogram = [[Int]]()
    @State private var channel = 0
    @State private var job: Task<Void, Never>?
    @State private var issue: String?
    @State private var renderError: String?
    @State private var rendering = false

    private var clips: [NLEClip] { model.sequence.tracks.filter { $0.kind == .video }.flatMap(\.clips) }
    private var current: NLEClip? { clips.first { $0.id == selected } }

    private func binding(_ clip: NLEClip) -> Binding<NLEAdjustments> {
        Binding(get: { draft[clip.id] ?? clip.adjustments ?? NLEAdjustments() },
                set: { draft[clip.id] = $0; playing = false })
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("Color", systemImage: "paintpalette").font(.title2.bold())
                Spacer()
                Picker("Clip", selection: $selected) {
                    if selected == nil { Text("Select a clip").tag(nil as UUID?) }
                    ForEach(clips) { clip in
                        Text(label(clip)).tag(Optional(clip.id))
                    }
                }.frame(maxWidth: 350)
            }
            if let clip = current {
                let value = binding(clip)
                HStack(alignment: .top, spacing: 14) {
                    comparison(clip, value)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            CinematicMenu(grade: value.wrappedValue) { value.wrappedValue = $0.grade }
                            parameters(value)
                            Divider()
                            curves(value)
                            Divider()
                            lut(value)
                        }.padding(.trailing, 5)
                    }.frame(width: 310)
                }
            } else {
                ContentUnavailableView("Select Video", systemImage: "film")
            }
            Divider()
            HStack {
                if let text = issue ?? renderError {
                    Text(text).foregroundStyle(.orange).lineLimit(3).help(text)
                } else {
                    Text(model.sequence.settings.isHLG
                         ? "Rec.2100 HLG · 10-bit HEVC. SDR LUTs may clip highlights."
                         : "Rec.709 SDR · 8-bit preview. ProRes and HEVC Main 10 support 10-bit SDR output.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { job?.cancel(); dismiss() }
                Button("Apply Changes", action: commit).amberPrimary()
                    .disabled(draft.isEmpty || job != nil || model.busy != nil)
            }
        }
        .padding(16).controlSize(.small)
        .frame(minWidth: 815, idealWidth: 995, minHeight: 525, idealHeight: 615)
        .interactiveDismissDisabled(!draft.isEmpty)
        .onAppear {
            model.player.pause()
            model.viewer.pause()
            let chosen = model.sequence.related(model.selection)
            selected = clips.first { chosen.contains($0.id) }?.id ??
                clips.last { $0.localTime(at: model.player.position) != nil }?.id ?? clips.first?.id
        }
        .onChange(of: selected) { _, _ in
            playing = false
            before = nil
            after = nil
            histogram = []
            issue = nil
            if let clip = current { position = clip.localTime(at: model.player.position) ?? 0 }
        }
        .onDisappear { job?.cancel(); playing = false }
    }

    private func label(_ clip: NLEClip) -> String {
        let name = clip.name.isEmpty ? model.project.sources.first { $0.id == clip.sourceID }?.url.lastPathComponent : clip.name
        return (name ?? "Clip") + " · " + SequenceText.timestamp(clip.start)
    }

    private struct Request: Equatable {
        let tab: UUID
        let sequence: UUID
        let source: UUID
        let revision: UInt64
        let id: UUID
        let tick: Int64
        let playing: Bool
        let grade: NLEAdjustments
        let offline: Bool
    }

    private func comparisonScrub(_ clip: NLEClip, offline: Bool) -> PreviewScrub? {
        guard !offline, clip.duration > 0 else { return nil }
        return PreviewScrub.frames(position,in:0..<clip.duration,move:{ tick, _ in
            guard selected == clip.id else { return }
            playing = false
            position = tick
        })
    }

    private func comparison(_ clip: NLEClip, _ value: Binding<NLEAdjustments>) -> some View {
        let request = Request(tab: model.tabID, sequence: model.sequence.id, source: clip.sourceID,
                              revision: model.generation, id: clip.id, tick: playing ? -1 : position, playing: playing,
                              grade: value.wrappedValue, offline: model.offline.contains(clip.sourceID))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Isolated clip · same frame").font(.headline)
                Spacer()
                if split {
                    Button("50%") { divider = 0.5 }
                        .help("Center comparison divider")
                        .accessibilityLabel("Center comparison divider")
                }
                Picker("Compare", selection: $split) {
                    Text("Split").tag(true)
                    Text("Side by Side").tag(false)
                }.pickerStyle(.segmented).amberControl().labelsHidden().fixedSize()
            }
            Group {
                if split {
                    splitImage
                } else {
                    HStack(spacing: 3) {
                        picture(before, "Original")
                        picture(after, "Adjusted")
                    }
                }
            }.frame(maxHeight: 315)
                .previewScrub { comparisonScrub(clip, offline:request.offline) }
            HStack {
                Button(playing ? "Pause" : "Play Comparison") {
                    if !playing && position >= clip.duration - 1 { position = 0 }
                    playing.toggle()
                }.disabled(request.offline)
                Slider(value: Binding(get: { Double(position) }, set: {
                    playing = false
                    position = min(clip.duration - 1, Int64(clamping: Int128($0.rounded())))
                }), in: 0...Double(max(1, clip.duration - 1))).amberControl().accessibilityLabel("Clip time")
                    .previewScrub { comparisonScrub(clip, offline:request.offline) }
                Text(SequenceText.timestamp(position)).monospacedDigit()
            }
            HStack {
                Text("Clip · Adjusted RGB").font(.headline)
                Spacer()
                Text(model.sequence.settings.isHLG ? "Tone-mapped · 8-bit Rec.709 SDR" : "8-bit Rec.709 SDR").font(.caption).foregroundStyle(.secondary)
                if rendering && !playing { ProgressView().controlSize(.small) }
            }
            SwiftUI.Canvas { context, size in
                let peak = Double(max(1, histogram.compactMap { $0.max() }.max() ?? 1))
                for (i, bins) in histogram.prefix(3).enumerated() {
                    var path = Path()
                    for (n, count) in bins.enumerated() {
                        let x = Double(n) / 255 * size.width
                        path.move(to: CGPoint(x: x, y: size.height))
                        path.addLine(to: CGPoint(x: x, y: size.height * (1 - sqrt(Double(count) / peak))))
                    }
                    context.stroke(path, with: .color([Color.red, .green, .blue][i].opacity(0.78)), lineWidth: 1.5)
                }
            }.frame(height: 94).background(.black)
                .accessibilityLabel("Adjusted clip histogram, excludes other tracks and titles")
            HStack {
                Button("Auto Exposure and Contrast") {
                    guard let before else { return }
                    let adjusted = NLEPicture.automatic(before)
                    var next = value.wrappedValue
                    next.exposure = adjusted.exposure
                    next.contrast = adjusted.contrast
                    value.wrappedValue = next
                }.disabled(before == nil || rendering || playing)
                Button("Restore Original Color") { value.wrappedValue = NLEAdjustments() }
            }
            if let warning = model.formatWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
        }.task(id: request) { await display(clip, request) }
    }

    // Clip only the display layer. Moving the divider should neither seek
    // nor schedule another render, even during comparison playback.
    private var splitImage: some View {
        Color.black.overlay {
            if let before, let after {
                Image(decorative: after, scale: 1).resizable().scaledToFit()
                    .overlay {
                        GeometryReader { area in
                            let width = area.size.width
                            let x = width * divider
                            ZStack {
                                Image(decorative: before, scale: 1).resizable()
                                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                                HStack {
                                    Text("Original")
                                    Spacer()
                                    Text("Adjusted")
                                }.font(.caption).foregroundStyle(.white).padding(5)
                                    .background(.black.opacity(0.65))
                                    .frame(maxHeight: .infinity, alignment: .top)
                                Rectangle().fill(.white).frame(width: 1)
                                    .overlay { Image(systemName: "arrow.left.and.right.circle.fill")
                                        .font(.title2).foregroundStyle(.white, .black)
                                        .fixedSize() }
                                    .position(x: x, y: area.size.height / 2)
                            }
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged {
                                divider = min(1, max(0, $0.location.x / max(1, width)))
                            })
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Original and adjusted split")
        .accessibilityValue("\(Int((divider * 100).rounded())) percent original")
        .accessibilityAdjustableAction { direction in
            divider = min(1, max(0, divider + (direction == .increment ? 0.05 : -0.05)))
        }
    }

    private func picture(_ image: CGImage?, _ label: String) -> some View {
        Color.black.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }.overlay(alignment: .topLeading) {
            Text(label).font(.caption).foregroundStyle(.white).padding(5).background(.black.opacity(0.65))
        }.accessibilityLabel(label)
    }

    /// Keep timeline position and all timing decisions, but omit other layers,
    /// transitions and titles so the user can see this occurrence in isolation.
    private func renderer(_ clip: NLEClip, _ grade: NLEAdjustments?) throws -> NLEPicture {
        var item = clip
        item.adjustments = grade
        item.linkID = nil
        item.groupID = nil
        item.transition = nil
        item.audioCrossfade = nil
        let sequence = NLESequence(name: "Compare", settings: model.sequence.settings, tracks: [
            .init(name: "Preview", kind: .video, clips: [item])
        ])
        let project = NLEProject(sources: model.project.sources.filter { $0.id == item.sourceID }, sequences: [sequence])
        return try NLEPicture(project, sequenceID: sequence.id)
    }

    private func display(_ clip: NLEClip, _ request: Request) async {
        guard !Task.isCancelled else { return }
        rendering = true
        renderError = nil
        if !request.playing { before = nil; after = nil; histogram = [] }
        defer { if !Task.isCancelled { rendering = false } }
        guard !request.offline else { renderError = "Reconnect the original for accurate color."; before = nil; after = nil; return }
        do {
            if !request.playing { try await Task.sleep(for: .milliseconds(95)) }
            let raw = try renderer(clip, nil)
            let corrected = try renderer(clip, request.grade)
            var cursor = min(clip.duration-1, position)
            let step = max(model.tick, NLETime.scale / 12)
            repeat {
                try Task.checkCancellation()
                let time = clip.start + cursor
                async let original = raw.frame(at: time)
                async let adjusted = corrected.frame(at: time)
                let pair = try await (original, adjusted)
                try Task.checkCancellation()
                let bins = await Self.bins(pair.1)
                try Task.checkCancellation()
                guard model.tabID == request.tab, model.sequence.id == request.sequence,
                      model.generation == request.revision, current?.id == request.id,
                      current?.sourceID == request.source, playing == request.playing,
                      playing || request.tick == position else { return }
                before = pair.0
                after = pair.1
                position = cursor
                histogram = bins
                if !request.playing { break }
                if clip.duration - cursor <= step { position = clip.duration - 1; playing = false; break }
                cursor += step
                try await Task.sleep(for: .milliseconds(83))
            } while !Task.isCancelled
        } catch {
            if !Task.isCancelled {
                playing = false
                renderError = error.localizedDescription
                before = nil
                after = nil
                histogram = []
            }
        }
    }

    @concurrent private static func bins(_ image: CGImage) async -> [[Int]] { NLEPicture.histogram(image) }

    private func parameters(_ grade: Binding<NLEAdjustments>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Correction").font(.headline)
            number("Exposure EV", grade.exposure, -4...4)
            number("Brightness", grade.brightness, -1...1)
            number("Contrast", grade.contrast, 0...2)
            Text("White Balance").font(.headline)
            number("Kelvin", grade.temperature, 2000...12000)
            number("Tint", grade.tint, -100...100)
            number("Saturation", grade.saturation, 0...2)
            number("Highlights", grade.highlights, -1...1)
            number("Shadows", grade.shadows, -1...1)
            number("Blacks", grade.blacks, -1...1)
            number("Sharpness", grade.sharpness, 0...2)
            number("Intensity", grade.intensity, 0...1)
        }
    }

    private func number(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        let bounded = Binding(get: { value.wrappedValue }, set: { next in
            if next.isFinite { value.wrappedValue = min(range.upperBound, max(range.lowerBound, next)) }
        })
        return HStack(spacing: 6) {
            Text(label).frame(width: 88, alignment: .leading)
            Slider(value: bounded, in: range).amberControl().accessibilityLabel(label)
            TextField(label, value: bounded, format: .number.grouping(.never).precision(.fractionLength(0...4)))
                .labelsHidden().frame(width: 66).multilineTextAlignment(.trailing)
        }
    }

    private func curves(_ grade: Binding<NLEAdjustments>) -> some View {
        let binding = [grade.red, grade.green, grade.blue][channel]
        let points = binding.wrappedValue
        return VStack(alignment: .leading) {
            Text("RGB Curves").font(.headline)
            Picker("Channel", selection: $channel) {
                Text("Red").tag(0)
                Text("Green").tag(1)
                Text("Blue").tag(2)
            }.labelsHidden().pickerStyle(.segmented).amberControl()
            SwiftUI.Canvas { context, size in
                var path = Path()
                for (i, value) in points.enumerated() {
                    let p = CGPoint(x: Double(i) * size.width / 4, y: size.height * (1 - value))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    context.fill(Path(ellipseIn: CGRect(x: p.x-3, y: p.y-3, width: 6, height: 6)), with: .color(.white))
                }
                context.stroke(path, with: .color([Color.red, .green, .blue][channel]), lineWidth: 2)
            }.frame(height: 85).background(.black)
            ForEach(points.indices, id: \.self) { i in
                number("Input \(i*25)%", binding[i], 0...1)
            }
            Button("Reset Channel") { binding.wrappedValue = NLEAdjustments().red }
        }
    }

    private func lut(_ grade: Binding<NLEAdjustments>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("3D LUT").font(.headline)
            if let cube = grade.wrappedValue.cube {
                Text("\(cube.name) · \(cube.dimension)³").lineLimit(1).truncationMode(.middle)
                if cube.rgba == nil {
                    Label("Missing LUT", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("Locate Matching LUT…") { choose(grade, replacing: cube) }
                } else {
                    Toggle("Include in portable copies", isOn: Binding(get: {
                        grade.wrappedValue.cube?.allowPortable == true
                    }, set: { grade.wrappedValue.cube?.allowPortable = $0 })).amberControl()
                    Text("Enable only if redistribution is permitted. Otherwise portable projects require the original LUT.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Remove LUT") { grade.wrappedValue.cube = nil }
            } else {
                Button("Load .cube…") { choose(grade, replacing: nil) }
                Text("Normalized 3D RGB, size 2–33. The local project stores the table. Use a LUT you may embed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(job != nil)
    }

    private func choose(_ grade: Binding<NLEAdjustments>, replacing cube: NLEColorCube?) {
        playing = false
        let panel = NSOpenPanel()
        panel.title = cube == nil ? "Load Color LUT" : "Locate Matching LUT"
        if let type = UTType(filenameExtension: "cube") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        issue = nil
        job = Task {
            defer { job = nil }
            do {
                let value = try await SequenceColorCube.read(url, replacing: cube)
                try Task.checkCancellation()
                grade.wrappedValue.cube = value
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    private func commit() {
        var next = model.project
        var seq = model.sequence
        let affected = seq.related(Set(draft.keys))
        do {
            guard !model.closed, model.busy == nil else { throw NLEDocument.Failure.conflict }
            for i in seq.tracks.indices {
                guard !seq.tracks[i].locked || !seq.tracks[i].clips.contains(where: { affected.contains($0.id) })
                else { throw SequenceColorCube.Issue("Unlock the affected tracks before applying color.") }
                for j in seq.tracks[i].clips.indices {
                    guard let grade = draft[seq.tracks[i].clips[j].id] else { continue }
                    if let cube = grade.cube { try SequenceColorCube.check(cube) }
                    seq.tracks[i].clips[j].adjustments = grade == NLEAdjustments() ? nil : grade
                }
            }
            next.sequences[model.sequenceIndex] = seq
            try model.commit(next)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

/// Explicit, editable grades travel as ordinary color settings. Applying a
/// look replaces the previous grade, just like Paste Grade.
enum CinematicLook: String, CaseIterable, Sendable {
    case teal = "Teal & Amber", print = "Soft Film Print", dusk = "Blue Hour"
    case desert = "Desert Sun", noir = "Silver Noir", bleach = "Bleach Bypass"

    var grade: NLEAdjustments {
        var a = NLEAdjustments()
        switch self {
        case .teal:
            a.contrast = 1.08
            a.red = [0,0.19,0.51,0.81,1]
            a.green = [0.025,0.27,0.51,0.75,0.99]
            a.blue = [0.05,0.31,0.49,0.68,0.94]
        case .print:
            a.saturation = 0.82
            a.red = [0.06,0.26,0.53,0.76,0.97]
            a.green = [0.05,0.24,0.51,0.74,0.96]
            a.blue = [0.09,0.26,0.48,0.70,0.92]
        case .dusk:
            a.exposure = -0.32
            a.saturation = 0.78
            a.red = [0,0.20,0.45,0.71,0.97]
            a.blue = [0.06,0.34,0.57,0.79,1]
        case .desert:
            a.exposure = 0.17
            a.red = [0.025,0.30,0.56,0.83,1]
            a.blue = [0,0.20,0.41,0.66,0.91]
        case .noir:
            a.saturation = 0
            a.contrast = 1.18
            a.red = [0,0.19,0.49,0.81,1]
            a.green = a.red
            a.blue = a.red
        case .bleach:
            a.saturation = 0.44
            a.contrast = 1.21
            a.sharpness = 0.38
            a.exposure = 0.11
        }
        return a
    }
}

struct CinematicMenu: View {
    let grade: NLEAdjustments?
    let choose: (CinematicLook) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach(CinematicLook.allCases, id: \.self) { look in
                    Button { choose(look) } label: {
                        if grade == look.grade { Label(look.rawValue, systemImage: "checkmark") }
                        else { Text(look.rawValue) }
                    }
                }
            } label: {
                Label(CinematicLook.allCases.first { $0.grade == grade }?.rawValue ?? "Cinematic Looks", systemImage: "film")
            }.accessibilityLabel("Cinematic Looks")
            Text("Replaces the grade and LUT. Fine-tune with Intensity.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
