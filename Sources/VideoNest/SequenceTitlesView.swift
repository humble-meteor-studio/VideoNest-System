// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct SequenceTitlesView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var marks = [NLEMark]()
    @State private var selected: UUID?
    @State private var originals = [NLEMark]()
    @State private var issue: String?
    @State private var job: Task<Void, Never>?
    @State private var overlay = true
    @State private var guides = true
    @State private var cueAudio = false
    @StateObject private var preview = NLEPlayback()
    @State private var times = [UUID: [String]]()

    @State private var autoCaptions = false
    @State private var draftNote: String?
    private typealias Template = SequenceText.Template

    private var remainingMarks: Int {
        let saved = model.project.sequences.reduce(0) { $0 + $1.marks.count }
        return NLEDocument.markLimit - saved + originals.count - marks.count
    }

    private var sequence: NLESequence { model.sequence }
    private func editable(_ mark: NLEMark) -> Bool {
        mark.anchor == .sequence && (mark.isTitle || mark.subtitle == true)
    }
    private var current: NLEMark? { marks.first { $0.id == selected } }

    var body: some View {
        let diagnostics = SequenceText.diagnose(marks, duration: sequence.duration)
        VStack(spacing: 10) {
            HStack {
                Text("Titles and Subtitles").font(.title2.bold())
                Spacer()
                Menu("Add at Playhead") {
                    ForEach(Template.allCases, id: \.self) { template in
                        Button(template.rawValue) { add(template) }
                    }
                }.disabled(sequence.duration == 0)
                Button("Auto Captions…") {
                    preview.pause()
                    autoCaptions = true
                }.disabled(job != nil || model.busy != nil || sequence.duration == 0)
                Button("Import…", action: open)
                Menu("Export Sidecar") {
                    ForEach(SequenceText.Format.allCases, id: \.self) { format in
                        Button(format.rawValue.uppercased()) { export(format) }
                    }
                }.disabled(!marks.contains { $0.subtitle == true })
            }
            HStack(spacing: 14) {
                list(diagnostics).frame(width: 212)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if let mark = current {
                        let binding = cue(mark)
                        SequenceTitlePreview(project: model.project, sequenceIndex: model.sequenceIndex,
                                             marks: marks, cue: mark, overlay: overlay, guides: guides,
                                             offline: !model.used.isDisjoint(with: model.offline),
                                             player: preview, text: binding.text, style: titleBinding(mark))
                            .frame(minHeight: 166, idealHeight: 228, maxHeight: 300)
                        HStack {
                            Toggle("Preview sidecar subtitles", isOn: $overlay).amberControl()
                                .help("Preview only. Burn into Movie controls permanent text in the exported picture.")
                            Spacer()
                            Toggle("Cue audio", isOn: $cueAudio).amberControl()
                                .help("Hear the sequence mix when playing a cue. This does not change the export.")
                                .onChange(of: cueAudio) { _, enabled in preview.muted = !enabled }
                        }
                        HStack {
                            timeField("In", mark, 0)
                            timeField("Out", mark, 1)
                        }.disabled(mark.title?.graphic != nil)
                        if diagnostics.invalidTime.contains(mark.id) {
                            Text("Use HH:MM:SS.mmm. Out must follow In.").foregroundStyle(.orange)
                        }
                        TextEditor(text: binding.text).font(.body).frame(minHeight: 66, idealHeight: 96)
                            .accessibilityLabel("Multiline text")
                            .disabled(mark.title?.graphic != nil)
                            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary) }
                        if mark.start >= 0, mark.start < min(sequence.duration, mark.end) {
                            SequenceTitleLanes(style: titleBinding(mark), player: preview, start: mark.start,
                                end: min(sequence.duration, mark.end), step: model.tick)
                                .id(mark.id).disabled(mark.title?.graphic != nil)
                        }
                        if mark.title?.graphic != nil {
                            Text("Linked graphic · Edit its master or detach it in Sequence Tools.").font(.caption)
                        } else if mark.subtitle == true {
                            Toggle("Burn into Movie", isOn: binding.isTitle).amberControl()
                        } else { Text("Titles always render in the picture.").foregroundStyle(.secondary) }
                    } else {
                        ContentUnavailableView("Add Text", systemImage: "captions.bubble",
                            description: Text("Add a title at the playhead, generate captions from audio or import SRT or WebVTT."))
                    }
                }.frame(minWidth: 354, idealWidth: 420)
                Divider()
                ScrollView {
                    Toggle("Title-safe guides", isOn: $guides).amberControl()
                    if let current {
                        styleFields(current).disabled(current.title?.graphic != nil)
                    }
                }.frame(width: 208)
            }
            Divider()
            HStack {
                if let issue { Text(issue).foregroundStyle(.orange).lineLimit(3).help(issue) }
                else {
                    Text(draftNote ?? "Sidecars contain subtitle text and timing in milliseconds. Styling stays in the project.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if job != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { job?.cancel(); dismiss() }
                Button("Apply to Sequence", action: apply).amberPrimary()
                    .disabled(job != nil || !diagnostics.invalidTime.isEmpty || !diagnostics.empty.isEmpty)
            }
        }
        .padding(16).frame(minWidth: 884, idealWidth: 954, minHeight: 584, idealHeight: 676)
        .controlSize(.small)
        .interactiveDismissDisabled(marks != originals || job != nil)
        .onAppear {
            model.player.pause()
            model.viewer.pause()
            preview.muted = !cueAudio
            originals = sequence.marks.filter(editable)
            marks = originals
            selected = marks.first(where: { $0.start <= model.player.position && $0.end > model.player.position })?.id
                ?? marks.first?.id
        }
        .sheet(isPresented: $autoCaptions) {
            SequenceCaptionSheet(model: model, remaining: remainingMarks,
                                 hasSubtitles: marks.contains { $0.subtitle == true }) { draft in
                marks.append(contentsOf: draft)
                selected = draft.first?.id
                overlay = true
                issue = nil
                draftNote = "Review generated subtitles and timing before applying. Burn into Movie is off for new cues."
            }.guideSection("titles-generate-subtitles-from-speech")
        }
        .onDisappear { job?.cancel() }
    }

    private func list(_ issues: SequenceText.Issues) -> some View {
        VStack(alignment: .leading) {
            Text("Sequence Text · \(marks.count)").font(.headline)
            List(selection: $selected) {
                ForEach(marks) { mark in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(mark.text.isEmpty ? "Empty cue" : mark.text,
                              systemImage: mark.subtitle == true ? "captions.bubble" : "textformat")
                            .lineLimit(2)
                        Text(SequenceText.timestamp(mark.start) + " – " + SequenceText.timestamp(mark.end))
                            .font(.caption2.monospacedDigit())
                        let warnings = [
                            issues.empty.contains(mark.id) ? "Empty" : nil,
                            issues.invalidTime.contains(mark.id) ? "Invalid time" : nil,
                            issues.outside.contains(mark.id) ? "Past end" : nil,
                            issues.overlaps.contains(mark.id) ? "Overlap" : nil
                        ].compactMap { $0 }
                        if !warnings.isEmpty { Text(warnings.joined(separator: " · ")).font(.caption).foregroundStyle(.orange) }
                    }.tag(mark.id)
                }
            }
            HStack {
                Button("Delete Cue") {
                    guard let i = marks.firstIndex(where: { $0.id == selected }) else { return }
                    times[marks[i].id] = nil
                    marks.remove(at: i)
                    selected = marks.isEmpty ? nil : marks[min(i, marks.count-1)].id
                }.disabled(current == nil || current?.title?.graphic != nil)
                Menu("All Subtitles") {
                    Button("Burn into Movie") { burn(true) }
                    Button("Sidecar Only") { burn(false) }
                }.disabled(!marks.contains { $0.subtitle == true })
            }
        }
    }

    private func burn(_ enabled: Bool) {
        for i in marks.indices where marks[i].subtitle == true { marks[i].isTitle = enabled }
    }

    private func cue(_ item: NLEMark) -> Binding<NLEMark> {
        Binding(get: { marks.first { $0.id == item.id } ?? item }, set: { updated in
            if let i = marks.firstIndex(where: { $0.id == item.id }) { marks[i] = updated }
        })
    }

    private func timeField(_ label: String, _ mark: NLEMark, _ index: Int) -> some View {
        let defaults = [SequenceText.timestamp(mark.start), SequenceText.timestamp(mark.end)]
        return TextField(label, text: Binding(get: { (times[mark.id] ?? defaults)[index] }, set: { value in
            var fields = times[mark.id] ?? defaults
            fields[index] = value
            times[mark.id] = fields
            guard let i = marks.firstIndex(where: { $0.id == mark.id }) else { return }
            if index == 0 { marks[i].start = SequenceText.ticks(value) ?? -1 }
            else { marks[i].end = SequenceText.ticks(value) ?? -1 }
        })).monospacedDigit().help("HH:MM:SS.mmm")
    }

    private func defaultStyle(_ subtitle: Bool) -> NLETitle {
        (subtitle ? Template.subtitle : .title).style(sequence.settings)
    }

    private func titleBinding(_ mark: NLEMark) -> Binding<NLETitle> {
        let binding = cue(mark)
        return Binding(get: { binding.wrappedValue.title ?? defaultStyle(mark.subtitle == true) },
                       set: { binding.wrappedValue.title = $0 })
    }

    private func styleFields(_ mark: NLEMark) -> some View {
        let style = titleBinding(mark)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Cinema · Style").font(.headline)
            if NSFont(name: style.wrappedValue.font, size: 12) == nil {
                Label("Font missing. The system will substitute a typeface.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.caption)
            }
            if let warning = GraphicLayout77.warning(mark.text, style: style.wrappedValue, settings: sequence.settings) {
                Text(warning).font(.caption).foregroundStyle(.orange)
            }
            Menu("Apply Template Style") {
                ForEach(Template.allCases, id: \.self) { template in
                    Button(template.rawValue) {
                        preview.pause()
                        let binding = cue(mark)
                        binding.wrappedValue = template.restyle(binding.wrappedValue, settings: sequence.settings)
                    }
                }
            }.help("Change the look and motion. Keep the text, timing, keyframes and burn setting.")
            TextField("Font", text: style.font).help("Font PostScript name")
            Picker("Typeface", selection: style.font) {
                let fonts = Set(["Helvetica-Bold", "AvenirNext-Bold", "Georgia", "Menlo", "TimesNewRomanPSMT", style.wrappedValue.font])
                ForEach(fonts.sorted(), id: \.self) { Text($0).tag($0) }
            }
            TextField("Size", value: style.size, format: .number)
            Toggle("Wrap and fit", isOn: Binding(get: { style.wrappedValue.wrap == true },
                                                 set: { style.wrappedValue.wrap = $0 ? true : nil })).amberControl()
            Picker("Align", selection: style.align) {
                ForEach(["left", "center", "right"], id: \.self) { Text($0.capitalized).tag($0) }
            }
            TextField("Text #RGB", text: style.color).help("Hex value such as #FFFFFF")
            TextField("Box #RGB", text: style.background).help("Hex value such as #000000")
            Text("Box opacity · \(Int(style.wrappedValue.backgroundOpacity * 100))%").font(.caption)
            Slider(value: style.backgroundOpacity, in: 0...1).amberControl().accessibilityLabel("Box opacity")
            Toggle("Shadow", isOn: style.shadow).amberControl()
            TextField("Outline px", value: style.stroke, format: .number)
            Divider()
            if mark.start >= 0, mark.start < min(sequence.duration, mark.end) {
                SequenceTitleValues(style: style, player: preview, start: mark.start,
                                    end: min(sequence.duration, mark.end))
            }
            Picker("Motion", selection: Binding(get: { style.wrappedValue.animation }, set: { style.wrappedValue.animation = $0 })) {
                ForEach(["none", "rise", "fade", "roll"], id: \.self) { Text($0.capitalized).tag($0) }
            }
            GraphicTransitions77(style: style)
            Button("Reset Style") { style.wrappedValue = defaultStyle(mark.subtitle == true) }
            if !style.wrappedValue.valid {
                Text("Check font size (6–512), outline (0–12), position and #RRGGBB colors.").foregroundStyle(.orange)
            }
        }
    }

    private func add(_ template: Template) {
        guard remainingMarks > 0 else { issue = NLEDocument.Failure.capacity.localizedDescription; return }
        guard let item = template.cue(at: model.player.position, duration: sequence.duration, settings: sequence.settings) else {
            issue = "Move the playhead earlier to leave space for the cue."
            return
        }
        marks.append(item)
        selected = item.id
        issue = nil
    }

    private func open() {
        guard job == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import SRT or WebVTT"
        panel.message = "Append cues as plain text and timing. File-specific styling and positioning are omitted."
        panel.allowedContentTypes = ["srt", "vtt", "webvtt"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        job = Task {
            defer { job = nil }
            do {
                let imported = try await Self.read(url)
                try Task.checkCancellation()
                guard imported.count <= remainingMarks
                else { throw NLEDocument.Failure.capacity }
                marks.append(contentsOf: imported)
                selected = imported.first?.id
                issue = nil
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    @concurrent private static func read(_ url: URL) async throws -> [NLEMark] { try SequenceText.input(url) }

    private func export(_ format: SequenceText.Format) {
        guard job == nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Subtitles." + format.rawValue
        panel.message = "Export the current subtitle edits to a new file, including cues set to burn into the movie."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let snapshot = marks
        job = Task {
            defer { job = nil }
            do {
                try await Self.write(snapshot, format, url)
                issue = "Exported " + url.lastPathComponent
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    @concurrent private static func write(_ value: [NLEMark], _ format: SequenceText.Format, _ url: URL) async throws {
        try SequenceText.export(value, format: format, to: url)
    }

    private func apply() {
        do {
            guard sequence.marks.filter(editable) == originals, model.busy == nil, !model.closed else {
                throw NLEDocument.Failure.conflict
            }
            var next = model.project
            next.sequences[model.sequenceIndex].marks = sequence.marks.filter { !editable($0) } + marks
            try model.commit(next)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}

private struct SequenceTitlePreview: View {
    let project: NLEProject
    let sequenceIndex: Int
    let marks: [NLEMark]
    let cue: NLEMark
    let overlay: Bool
    let guides: Bool
    let offline: Bool
    @ObservedObject var player: NLEPlayback
    @Binding var text: String
    @Binding var style: NLETitle
    @State private var issue: String?
    @State private var loaded: UUID?
    @State private var editing = false
    @FocusState private var typing: Bool
    @State private var origin: NLETitle.Key?
    private struct Key: Equatable {
        let marks: [NLEMark]
        let id: UUID
        let overlay, offline: Bool
    }
    private var span: Range<Int64>? {
        let end = min(cue.end, project.sequences[sequenceIndex].duration)
        return cue.start >= 0 && cue.start < end ? cue.start..<end : nil
    }

    var body: some View {
        VStack {
            ZStack {
                Color.black
                if let frame = player.frame { Image(decorative: frame, scale: 1).resizable().scaledToFit() }
                if let span, !offline, overlay || cue.isTitle {
                    if guides {
                        let settings = project.sequences[sequenceIndex].settings
                        Rectangle().strokeBorder(.white.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .aspectRatio(Double(settings.width) / Double(settings.height), contentMode: .fit)
                            .scaleEffect(0.8).allowsHitTesting(false)
                    }
                    if cue.title?.graphic == nil { canvas(span) }
                }
                if let text = issue ?? player.error { Text(text).font(.caption).foregroundStyle(.orange) }
            }
            if let span {
                HStack {
                    Button(editing ? "Finish Text" : "Edit in Picture") {
                        player.pause()
                        editing.toggle()
                    }.disabled((!overlay && !cue.isTitle) || cue.title?.graphic != nil)
                    Button(player.playing ? "Pause" : "Play Cue") {
                        if player.playing { player.pause() } else { player.play(ranges: [span]) }
                    }
                    Slider(value: Binding(get: { Double(player.position) },
                        set: { player.seek(Int64(clamping: Int128($0.rounded()))) }),
                           in: Double(span.lowerBound)...Double(span.upperBound - 1))
                        .amberControl().disabled(span.count < 2).accessibilityLabel("Cue preview position")
                }.disabled(offline || issue != nil)
            }
        }
        .previewScrub {
            guard let span, !editing, !offline, issue == nil else { return nil }
            return player.beginScrub(in:span)
        }
        .task(id: Key(marks: marks, id: cue.id, overlay: overlay, offline: offline)) {
            player.pause()
            if loaded != cue.id { player.shutdown(); editing = false; origin = nil }
            guard let span, !offline else {
                player.shutdown()
                issue = offline ? "Reconnect originals for preview." : "Check the cue times against the sequence."
                return
            }
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            var copy = project
            var sequence = project.sequences[sequenceIndex]
            sequence.marks.removeAll { $0.anchor == .sequence && ($0.isTitle || $0.subtitle == true) }
            for var mark in marks where mark.start >= 0 && mark.end > mark.start && !mark.text.isEmpty {
                if overlay && mark.subtitle == true { mark.isTitle = true }
                sequence.marks.append(mark)
            }
            copy.sequences[sequenceIndex] = sequence
            issue = nil
            let initial = span.lowerBound + (span.upperBound - span.lowerBound)/2
            let tick = loaded == cue.id ? min(span.upperBound - 1, max(span.lowerBound, player.position)) : initial
            loaded = cue.id
            player.load(copy, sequenceID: sequence.id, at: tick)
        }
        .onDisappear { player.shutdown() }
    }

    private func canvas(_ span: Range<Int64>) -> some View {
        let settings = project.sequences[sequenceIndex].settings
        return GeometryReader { geo in
            let ratio = min(geo.size.width / CGFloat(settings.width), geo.size.height / CGFloat(settings.height))
            let local = max(0, min(span.upperBound - 1, player.position) - span.lowerBound)
            let key = style.sample(.position, at: local)
            let x = geo.size.width/2 + key.value * ratio
            let y = geo.size.height/2 + key.y * ratio
            if editing {
                TextEditor(text: $text)
                    .focused($typing).onAppear { typing = true }
                    .font(.system(size: max(12, min(32, style.size * ratio))))
                    .frame(width: min(250, geo.size.width), height: min(80, geo.size.height))
                    .overlay { RoundedRectangle(cornerRadius: 4).stroke(EditSurfaceStyle.overlayAccent, lineWidth: 2) }
                    .position(x: min(max(125, x), max(125, geo.size.width - 125)),
                              y: min(max(40, y), max(40, geo.size.height - 40)))
                    .accessibilityLabel("Edit selected text in picture")
            } else {
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                        guard ratio > 0 else { return }
                        player.pause()
                        if origin == nil { origin = key }
                        guard var move = origin else { return }
                        move.value = min(32768, max(-32768, move.value + drag.translation.width / ratio))
                        move.y = min(32768, max(-32768, move.y + drag.translation.height / ratio))
                        style.set(move)
                    }.onEnded { _ in origin = nil })
                    .onTapGesture(count: 2) { player.pause(); editing = true }
                    .help("Drag to move selected text. Double-click to edit it in the picture.")
                if origin != nil {
                    Image(systemName: "move.3d").foregroundStyle(.white)
                        .padding(3).background(.black.opacity(0.7), in: Circle())
                        .position(x: x, y: y).allowsHitTesting(false)
                }
            }
        }
    }
}

private struct SequenceTitleValues: View {
    @Binding var style: NLETitle
    @ObservedObject var player: NLEPlayback
    let start, end: Int64
    @State private var invalid = false

    private var local: Int64 { max(0, min(end - 1, player.position) - start) }

    private func field(_ channel: NLETitle.Channel, y: Bool = false, factor: Double = 1) -> Binding<Double> {
        Binding(get: {
            let key = style.sample(channel, at: local)
            return (y ? key.y : key.value) * factor
        }, set: { number in
            player.pause()
            var key = style.sample(channel, at: local)
            if y { key.y = number / factor } else { key.value = number / factor }
            invalid = !style.set(key)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Layer at playhead").font(.headline)
            TextField("X px", value: field(.position), format: .number)
            TextField("Y px", value: field(.position, y: true), format: .number)
            TextField("Scale %", value: field(.scale, factor: 100), format: .number)
            TextField("Opacity %", value: field(.opacity, factor: 100), format: .number)
            if invalid {
                Text("Use ±32768 px, 1–1000% scale and 0–100% opacity. Limit 4096 keys.")
                    .foregroundStyle(.orange).font(.caption)
            }
            Text("Drag in the picture to move text. A keyed row adds or updates a key when edited.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct SequenceTitleLanes: View {
    @Binding var style: NLETitle
    @ObservedObject var player: NLEPlayback
    let start, end, step: Int64
    @State private var copied: NLETitle.Key?
    @State private var warning = false

    private var local: Int64 { max(0, min(end - 1, player.position) - start) }
    private var last: Int64 { end - start - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Text keyframes").font(.headline)
                Spacer()
                Text(SequenceText.timestamp(start + local)).monospacedDigit()
                Button("−1") { seek(local - step) }.accessibilityLabel("Previous frame")
                Button("+1") { seek(Int64(clamping: Int128(local) + Int128(step))) }.accessibilityLabel("Next frame")
            }
            ForEach(NLETitle.Channel.allCases, id: \.self) { lane($0) }
            if warning { Text("Check the key position or the 4096 key limit.").foregroundStyle(.orange) }
        }.font(.caption)
    }

    private func seek(_ tick: Int64) { player.seek(start + min(last, max(0, tick))) }

    private func lane(_ channel: NLETitle.Channel) -> some View {
        let keys = (style.keys ?? []).filter { $0.channel == channel && $0.tick <= last }
        let here = keys.first { $0.tick == local }
        let title = channel.rawValue.capitalized
        return HStack(spacing: 5) {
            Text(title).frame(width: 56, alignment: .leading)
            Button {
                player.pause()
                warning = false
                if here != nil { style.remove(channel, at: local) }
                else { warning = !style.set(style.sample(channel, at: local), explicit: true) }
            } label: { Image(systemName: here == nil ? "diamond" : "diamond.fill") }
                .accessibilityLabel((here == nil ? "Add " : "Delete ") + title + " keyframe")
                .help("Add or delete a keyframe at the playhead")
            GeometryReader { geo in
                let width = max(1, geo.size.width - 14)
                let span = Double(max(1, last))
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 4)
                    Rectangle().fill(EditSurfaceStyle.playhead).frame(width: 1.5)
                        .offset(x: 7 + width * Double(local) / span)
                    ForEach(keys, id: \.tick) { key in
                        Image(systemName: key.interpolation == .linear ? "diamond.fill" : "circle.fill")
                            .foregroundStyle(key.tick == local ? EditSurfaceStyle.accent : .primary)
                            .frame(width: 14, height: 18).contentShape(Rectangle())
                            .onTapGesture { seek(key.tick) }
                            .gesture(DragGesture(minimumDistance: 3).onEnded { drag in
                                let shift = Double(drag.translation.width / width) * span
                                let proposed = (Double(key.tick) + shift) / Double(step)
                                let target = Int64(clamping: Int128(proposed.rounded()) * Int128(step))
                                let to = min(last, max(0, target))
                                guard to != key.tick else { return }
                                warning = !style.move(channel, from: key.tick, to: to)
                                if !warning { seek(to) }
                            })
                            .offset(x: width * Double(key.tick) / span)
                            .help("Select or drag key at " + SequenceText.timestamp(start + key.tick))
                            .accessibilityLabel(title + " key at " + SequenceText.timestamp(start + key.tick))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { seek(key.tick) }
                    }
                }
            }.frame(height: 18)
            Menu {
                Button("Previous Key") {
                    if let tick = keys.map(\.tick).filter({ $0 < local }).max() { seek(tick) }
                }
                Button("Next Key") {
                    if let tick = keys.map(\.tick).filter({ $0 > local }).min() { seek(tick) }
                }
                Menu("Curve to Next Key") {
                    ForEach(NLETitle.Curve.allCases, id: \.self) { curve in
                        Button {
                            if var key = here {
                                key.smooth = curve == .ease
                                key.curve = [.linear, .ease].contains(curve) ? nil : curve
                                style.set(key)
                            }
                        } label: {
                            if here?.interpolation == curve { Label(curve.rawValue, systemImage: "checkmark") }
                            else { Text(curve.rawValue) }
                        }
                    }
                }.disabled(here == nil)
                Button("Copy Key") { copied = here }.disabled(here == nil)
                Button("Paste Key") {
                    if var key = copied { key.tick = local; warning = !style.set(key, explicit: true) }
                }.disabled(copied?.channel != channel || here != nil)
                Button("Clear Row") { style.keys?.removeAll { $0.channel == channel } }
            } label: { Image(systemName: "ellipsis.circle") }
            .fixedSize().accessibilityLabel(title + " keyframe actions")
        }
    }
}

private struct SequenceCaptionSheet: View {
    @ObservedObject var model: SequenceEditor
    let remaining: Int
    let hasSubtitles: Bool
    let review: ([NLEMark]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var languages = [SequenceAutoCaptions.Language]()
    @State private var selected: SequenceAutoCaptions.Language?
    @State private var checking = true
    @State private var issue: String?
    @State private var fraction = 0.0
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Auto Captions", systemImage: "captions.bubble").font(.title2.bold())
            Text("Transcribe the full sequence mix on this Mac using an installed speech model. No microphone, uploads or model downloads.")
            if checking {
                ProgressView("Checking installed languages…").controlSize(.small)
            } else if !languages.isEmpty {
                Picker("Spoken language", selection: $selected) {
                    ForEach(languages, id: \.self) { language in
                        Text(language.name).tag(Optional(language))
                    }
                }.disabled(job != nil)
                Text("Review and edit the new sidecar cues in Titles and Subtitles before applying.")
                    .foregroundStyle(.secondary)
                if hasSubtitles {
                    Text("Existing subtitles will stay. Check for overlaps after generation.").foregroundStyle(.orange)
                }
                if let note = model.audioSaveNote {
                    Text(note + ". Only applied audio changes are included.").foregroundStyle(.orange)
                }
            }
            if let issue { Text(issue).foregroundStyle(.orange) }
            if job != nil {
                if fraction < 1 {
                    ProgressView("Processing sequence audio…", value: fraction).amberControl()
                } else {
                    ProgressView("Finishing captions…").controlSize(.small)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Generate Draft", action: generate).amberPrimary()
                    .disabled(job != nil || selected == nil || !model.canPreview)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 446)
        .interactiveDismissDisabled(job != nil)
        .task {
            defer { checking = false }
            do {
                guard remaining > 0 else { throw NLEDocument.Failure.capacity }
                try SequenceAutoCaptions.checkMix(model.sequence, offline: model.offline)
                let installed = await SequenceAutoCaptions.languages()
                try Task.checkCancellation()
                guard !installed.isEmpty else {
                    throw SequenceText.Failure("No compatible on-device speech language is available. You can still import SRT or WebVTT subtitles.")
                }
                languages = installed
                selected = installed.first { $0.locale.language == Locale.current.language } ?? installed.first
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
        .onDisappear { job?.cancel() }
    }

    private func generate() {
        guard job == nil, let selected else { return }
        let project = model.project
        let sequence = model.sequence
        fraction = 0
        issue = nil
        job = Task {
            defer { job = nil }
            do {
                try SequenceAutoCaptions.checkMix(sequence, offline: model.offline)
                let draft = try await SequenceAutoCaptions.transcribe(project: project, sequence: sequence,
                    language: selected, limit: remaining) { fraction = $0 }
                try Task.checkCancellation()
                guard model.project == project, model.sequence.id == sequence.id, !model.closed else {
                    throw NLEDocument.Failure.conflict
                }
                review(draft)
                dismiss()
            } catch is CancellationError {
            } catch is NLEAudioMixer.Failure {
                issue = "Cannot read the mix. Check the original audio files and sequence settings."
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}

private struct GraphicTransitions77: View {
    @Binding var style: NLETitle

    private func picker(_ name: String, _ path: WritableKeyPath<NLETitle, NLETitle.Transition?>) -> some View {
        Picker(name, selection: Binding<NLETitle.Transition>(get: { style[keyPath: path] ?? .none },
            set: { style[keyPath: path] = $0 == .none ? nil : $0 })) {
                ForEach(NLETitle.Transition.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
    }

    var body: some View {
        VStack(alignment: .leading) {
            picker("Entrance", \.entrance)
            picker("Exit", \.exit)
            if style.entrance != nil || style.exit != nil {
                let fraction = Binding(get: { style.transitionFraction ?? 0.2 }, set: { style.transitionFraction = $0 })
                Text("Each transition · \(fraction.wrappedValue.formatted(.percent.precision(.fractionLength(0)))) of cue")
                    .font(.caption)
                Slider(value: fraction, in: 0.01...0.5).amberControl()
            }
        }
    }
}
