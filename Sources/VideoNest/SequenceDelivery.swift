// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SequenceDelivery: View {
    @ObservedObject var model: SequenceEditor
    var initialMode: NLEExportOptions.Mode = .render
    let queued: () -> Void
    @Environment(\.dismiss) private var dismiss
    private typealias Scope = SequenceDeliveryPlan.Scope
    struct Profile: Codable, Equatable {
        var width = 1920, height = 1080, rate = "25/1", mbps = 8.0
        init(_ s: NLESettings) {
            width = s.width; height = s.height; rate = "\(s.fpsNumerator)/\(s.fpsDenominator)"
        }
    }
    struct Preferences {
        let input: NLESettings
        let profile: Profile
        let template: String
        let scope: SequenceDeliveryPlan.Scope
        let generation: UInt64
    }

    private struct Analysis: Equatable {
        let span: Range<Int64>?
        let size: Profile
    }
    @AppStorage("deliveryProfiles") private var saved = Data()
    @State private var profiles = [String: Profile]()
    @State private var profile = Profile(NLESettings())
    @State private var name = ""
    @State private var scope = Scope.whole
    @State private var mode = NLEExportOptions.Mode.render
    @State private var template = "{name}-{n}"
    @State private var smart = NLESmartRender.Options()
    @State private var inspected: Analysis?
    @State private var message: String?
    @State private var busy = false
    @State private var setPresented = false
    @State private var start: Int64 = 0
    @State private var end: Int64 = 0

    private struct Target {
        let url: URL
        let scope: Scope
        let mode: NLEExportOptions.Mode
    }
    @State private var target: Target?
    private var destination: URL? {
        target?.scope == scope && target?.mode == mode ? target?.url : nil
    }
    @State private var transport = NLEPlayback()
    @State private var active = false
    @State private var returning = DeliveryFocus()

    private var seq: NLESequence { model.sequence }
    private var settings: NLESettings {
        guard mode.rendered else { return seq.settings }
        var s = seq.settings
        s.width = profile.width; s.height = profile.height
        let ratio = profile.rate.split(separator: "/").compactMap { Int($0) }
        if ratio.count == 2 { s.fpsNumerator = ratio[0]; s.fpsDenominator = ratio[1] }
        return s
    }
    private var plan: [(String, Range<Int64>)] {
        switch scope {
        case .whole: return [(seq.name, 0..<seq.duration)]
        case .marked: return start < end ? [(seq.name, start..<end)] : []
        case .selected:
            guard let item = model.selected else { return [] }
            return [(item.name, item.start..<item.end)]
        case .join, .split:
            var labels = [Int64: String]()
            for mark in seq.marks where mark.anchor == .sequence && !mark.isTitle && mark.subtitle != true {
                if labels[mark.start] == nil { labels[mark.start] = mark.text }
            }
            return model.regions.map { (labels[$0.lowerBound] ?? seq.name, $0) }
        case .clips:
            let shots = seq.tracks.first { $0.kind == .video }?.clips ?? []
            return shots.sorted { $0.start < $1.start }.map { ($0.name, $0.start..<$0.end) }
        }
    }
    private var exportGuideSection: String {
        if scope.separate { return "deliver-export-several-intervals" }
        switch mode {
        case .audio, .copy, .remix: return "deliver-copy-compatible-footage-or-export-audio-alone"
        case .hevc, .proRes, .proResHQ: return "deliver-keep-a-10-bit-master"
        case .mp4: return "deliver-export-an-mp4"
        case .render: return "formats-choose-a-studio-output"
        }
    }

    var body: some View {
        let intervals = plan
        let single = intervals.count == 1 && scope != .join ? intervals.first?.1 : nil
        let request = Analysis(span: single, size: profile)
        let output = SequenceDeliveryPlan(sequence: seq, sources: model.project.sources, offline: model.offline,
                                          scope: scope, intervals: intervals, template: template, settings: settings,
                                          mbps: profile.mbps, mode: mode, smart: inspected == request ? smart : .init())
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Label("Review Export", systemImage: "square.and.arrow.up").font(EditSurfaceStyle.title)
                Spacer()
                Text([model.document?.revision.url.deletingPathExtension().lastPathComponent, seq.name].compactMap { $0 }.joined(separator: "  /  ")).font(EditSurfaceStyle.command).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(seq.name)
            }
            Divider()
            HStack(alignment: .top, spacing: 16) {
                if active && output.canPreview && !busy {
                    DeliveryPreview(project: model.project, sequenceIndex: model.sequenceIndex,
                                    settings: output.settings, intervals: output.intervals, joined: scope == .join,
                                    audioOnly: mode == .audio, position: model.player.position,
                                    transport: transport)
                        .frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView("No Preview", systemImage: "film",
                                           description: Text("Choose a valid range and output."))
                        .frame(maxWidth: .infinity)
                }
                Divider()
                options(output)
            }
            summary(output)
            HStack {
                Button("Back to Edit") {
                    active = false
                    transport.shutdown()
                    dismiss()
                    returning.restore()
                }.keyboardShortcut(.cancelAction).disabled(busy)
                Spacer()
                Button("Delivery Set…") { transport.pause(); setPresented = true }
                    .help("Queue multiple versions, subtitles, WAV master and stems")
                    .disabled(busy || seq.duration == 0)
                Button(destination == nil ? "Choose Destination…" : "Change Destination…") {
                    chooseDestination(output)
                }.buttonStyle(SetupActionStyle(primary: destination == nil))
                    .disabled(output.issue != nil || busy)
                Button("Add to Queue") { enqueue(output) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(output.issue != nil || destination == nil || busy).buttonStyle(SetupActionStyle(primary: destination != nil))
            }
        }.padding(18)
        .frame(width: min(840, max(660, (NSScreen.main?.visibleFrame.width ?? 940) - 64)),
               height: min(620, max(460, (NSScreen.main?.visibleFrame.height ?? 700) - 80)))
        .background(EditSurfaceStyle.panel)
        .modifier(EditSystemAppearance())
        .interactiveDismissDisabled(busy)
        .guideSection(exportGuideSection)
        .sheet(isPresented: $setPresented) {
            StudioDeliverySet(project: model.project, activeIndex: model.sequenceIndex,
                interval: scope == .marked ? plan.first?.1 : nil, cursor: transport.position, preferredMovie: mode, queued: queued)
                .guideSection("delivery-set-compare-landscape-and-portrait")
        }
        .onDisappear {
            if mode.rendered || mode == .audio { model.deliveryChoice = mode.rawValue }
            model.outputChoice.sequence = seq.id
            model.outputChoice.mode = mode
            model.outputChoice.marked = scope == .marked
            model.outputChoice.deliveryInterval = scope == .marked ? plan.first?.1 : nil
            model.outputChoice.deliveryGeneration = model.generation
            model.outputChoice.scope = scope
            model.outputChoice.settings = settings
            model.outputChoice.destination = !scope.separate ? destination : nil
            model.deliveryPreferences[seq.id] = Preferences(input: seq.settings, profile: profile,
                template: template, scope: scope, generation: model.generation)
            active = false
            transport.shutdown()
        }
        .onAppear {
            mode = model.initialDelivery ?? initialMode
            returning.capture()
            model.player.pause()
            model.viewer.pause()
            if let prior = model.deliveryPreferences[seq.id], prior.input == seq.settings {
                profile = prior.profile
                template = prior.template
                if prior.generation == model.generation { scope = prior.scope }
            } else { profile = Profile(seq.settings) }
            if model.outputChoice.sequence == seq.id {
                if model.outputChoice.marked { scope = .marked }
                else if scope == .marked || (model.outputChoice.scope == .whole && model.outputChoice.destination != nil) {
                    scope = .whole
                }
            }
            if model.separateDelivery { scope = .clips }
            start = min(model.inPoint, seq.duration)
            end = min(model.outPoint ?? seq.duration, seq.duration)
            if model.outputChoice.sequence == seq.id, scope == .marked,
               model.outputChoice.deliveryGeneration == model.generation,
               let span = model.outputChoice.deliveryInterval {
                start = span.lowerBound
                end = span.upperBound
            }
            profiles = (try? JSONDecoder().decode([String: Profile].self, from: saved)) ?? [:]
            let prior = model.outputChoice
            if prior.sequence == seq.id, prior.mode == mode, prior.scope == scope,
               !scope.separate, let url = prior.destination, !FileManager.default.fileExists(atPath: url.path) {
                target = Target(url: url, scope: scope, mode: mode)
            }
            active = true
        }
        .onChange(of: scope) { message = nil; if target?.scope != scope { target = nil } }
        .onChange(of: mode) { message = nil; if target?.mode != mode { target = nil } }
        .onChange(of: template) { message = nil }
        .onChange(of: profile) { message = nil }
        .onChange(of: single) { message = nil }
        .task(id: request) {
            inspected = nil
            smart = NLESmartRender.Options()
            guard let span = single, span.lowerBound >= 0, !span.isEmpty,
                  settings == seq.settings else { if mode == .copy || mode == .remix { mode = .render }; return }
            do {
                let info = try await NLESmartRender.inspect(model.project, sequenceID: seq.id, range: span)
                try Task.checkCancellation()
                smart = info
                inspected = request
                if (mode == .copy && !info.passthrough) || (mode == .remix && !info.copyVideo) { mode = .render }
            } catch { if !Task.isCancelled { smart.reason = error.localizedDescription } }
        }
    }

    private func summary(_ output: SequenceDeliveryPlan) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 12) {
                Text(output.scope.rawValue).fontWeight(.semibold)

                Spacer(minLength: 4)
                Label(output.fileCount == 1 ? "1 file" : "\(output.fileCount) files", systemImage: "doc")
                Label(VisualTimeline.time(output.totalSeconds, precise: true), systemImage: "clock")
                    .monospacedDigit().help("Total duration of all output files")
                Label(output.audio + (output.audio == "No audio track" ? "" : " · \(settings.sampleRate) Hz"), systemImage: "waveform")
            }.font(EditSurfaceStyle.command).lineLimit(1).minimumScaleFactor(0.9)
            Text(output.specification).font(.callout).monospacedDigit().textSelection(.enabled)
            if let destination {
                Label(destination.path, systemImage: output.scope.separate ? "folder" : "doc")
                    .lineLimit(1).truncationMode(.middle).help(destination.path).textSelection(.enabled)
            }
            if let issue = output.issue ?? message {
                HStack {
                    Label { Text(issue) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        .lineLimit(2).truncationMode(.middle).help(issue)
                    if let source = output.blockedSource {
                        Button("Relink…") {
                            model.relinkAfterExportReview = source.id
                            active = false
                            transport.shutdown()
                            dismiss()
                        }.help("Close export review and locate \(source.url.path)")
                            .disabled(busy || model.checkingMedia || model.busy != nil)
                    }
                }
            } else if busy {
                Label("Adding to the export queue…", systemImage: "hourglass")
            } else {
                Label("The queue locks this edit and rechecks originals, names and available space.",
                      systemImage: "clock").foregroundStyle(.secondary)
            }
        }.font(EditSurfaceStyle.metadata)
    }

    private func options(_ output: SequenceDeliveryPlan) -> some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Range", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    if scope == .marked {
                        snap("In", $start)
                        snap("Out", $end)
                    }
                    if scope.separate {
                        TextField("Template", text: $template)
                        Text("Use {name} and {n} for the title and sequence number.").font(.caption)
                    }
                    DisclosureGroup("Intervals · \(output.intervals.count)") {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                ForEach(output.intervals.indices, id: \.self) { index in
                                    let interval = output.intervals[index]
                                    let name = output.scope.separate ? output.files[index].0 : interval.0
                                    Text(name).lineLimit(1).truncationMode(.middle).help(name)
                                    Text(String(format: "%.6f – %.6f s", Double(interval.1.lowerBound) / Double(NLETime.scale),
                                                Double(interval.1.upperBound) / Double(NLETime.scale)))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }.frame(maxHeight: 100)
                    }
                    Divider()
                    presets(valid: output.canPreview)
                    Picker("Output", selection: $mode) {
                        if !seq.settings.isHLG {
                            Text("MP4 • H.264 + AAC").tag(NLEExportOptions.Mode.mp4)
                            Text("MOV • H.264 + PCM").tag(NLEExportOptions.Mode.render)
                        }
                        Text(seq.settings.bitDepth == 10 ? "MOV • HEVC Main 10 + PCM" : "MOV • HEVC + PCM").tag(NLEExportOptions.Mode.hevc)
                        if !seq.settings.isHLG {
                            Text("MOV • ProRes 422 + PCM").tag(NLEExportOptions.Mode.proRes)
                            Text("MOV • ProRes 422 HQ + PCM").tag(NLEExportOptions.Mode.proResHQ)
                            Text("Original Quality • copy streams").tag(NLEExportOptions.Mode.copy).disabled(!smart.passthrough)
                            Text("Copy Video • mix PCM audio").tag(NLEExportOptions.Mode.remix).disabled(!smart.copyVideo)
                        }
                        Text("Audio Only • PCM").tag(NLEExportOptions.Mode.audio)
                    }.amberControl()
                    if !seq.settings.isHLG, let reason = smart.reason {
                        Text("Stream copy unavailable. " + reason).font(EditSurfaceStyle.metadata).foregroundStyle(.secondary)
                    }
                    if mode.rendered { sizing }
                    if mode.professional {
                        Text("ProRes uses 10-bit 4:2:2 at a variable bit rate. The timeline is Rec.709 SDR. Export does not recover lost source detail.").font(.caption).foregroundStyle(.secondary)
                    }
                    if mode.rendered || mode == .audio {
                        Text(String(format: "Estimated %.1f MB • allow at least %.1f MB plus free space for other work.", output.estimatedMB, output.estimatedMB * 1.15 + 64))
                    } else { Text("Size unknown until the original variable-rate video packets have been copied.") }
                    Text(seq.settings.isHLG
                         ? "Rec.2100 HLG · Rec.2020 primaries. HEVC Main 10 uses original media. Preview is tone-mapped to SDR. No dynamic HDR metadata."
                         : "Render includes visible layers, active effects, burned-in text and the audible mix. SDR Rec.709. H.264 and the preview are 8-bit. Resizing changes canvas framing. Source metadata and extra tracks are omitted. Each staged movie is decoded before delivery.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(6)
        }.frame(minWidth: 350, maxWidth: 440)
    }

    private func snap(_ label: String, _ point: Binding<Int64>) -> some View {
        HStack {
            Text(label + String(format: "  %.4f s", Double(point.wrappedValue)/Double(NLETime.scale)))
            if let nearest = smart.nearest(point.wrappedValue) {
                Button(String(format: "Snap to Keyframe  %.4f s", Double(nearest)/Double(NLETime.scale))) {
                    point.wrappedValue = nearest
                }.disabled(label == "In" ? nearest >= end : nearest <= start)
            }
        }
    }
    private func presets(valid: Bool) -> some View {
        HStack {
            Menu("Profiles") {
                Button("Original Quality") { mode = .copy }.disabled(!smart.passthrough)
                Button("High Quality") { use(32) }
                Button("Balanced") { use(8) }
                Button("Small File") { use(2) }
                Button("Landscape") { use(12); profile.width = 1920; profile.height = 1080 }
                Button("Portrait") { use(12); profile.width = 1080; profile.height = 1920 }
                if !seq.settings.isHLG { Button("Share MP4") { use(8); mode = .mp4 } }
                Button("Audio Only") { mode = .audio }
                Divider()
                ForEach(profiles.keys.sorted(), id: \.self) { key in
                    Button(key) { if let p = profiles[key] { profile = p; mode = seq.settings.isHLG ? .hevc : .render } }
                }
            }
            TextField("Custom profile name", text: $name)
            Button("Save Profile") {
                profiles[name] = profile
                if let data = try? JSONEncoder().encode(profiles) { saved = data }
                name = ""
            }.disabled(name.isEmpty || !valid || mode != .render)
        }
    }
    private func use(_ mbps: Double) { profile = Profile(seq.settings); profile.mbps = mbps; if seq.settings.isHLG { mode = .hevc } else if !mode.rendered || mode.professional { mode = .render } }
    private var sizing: some View {
        VStack {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Width (px)").font(.caption)
                    TextField("Width", value: $profile.width, format: .number.grouping(.never))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Height (px)").font(.caption)
                    TextField("Height", value: $profile.height, format: .number.grouping(.never))
                }
                if !mode.professional {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bitrate (Mbit/s)").font(.caption)
                        TextField("Mbps", value: $profile.mbps, format: .number)
                    }
                }
            }
            Picker("Frames per second", selection: $profile.rate) {
                ForEach(ProjectFormat.rateChoices, id: \.key) { choice in
                    Text(choice.label).tag(choice.key)
                }
            }
        }
    }

    private func chooseDestination(_ output: SequenceDeliveryPlan) {
        guard active && output.issue == nil && !busy else { return }
        message = nil
        transport.pause()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Folder"
        let save = NSSavePanel()
        save.nameFieldStringValue = seq.name + "." + mode.fileExtension
        save.allowedContentTypes = mode == .mp4 ? [.mpeg4Movie] : [.quickTimeMovie]
        let dialog: NSSavePanel = output.scope.separate ? panel : save
        dialog.message = "Choose an unused name. No existing files will be replaced."
        if let destination {
            dialog.directoryURL = output.scope.separate ? destination : destination.deletingLastPathComponent()
            if !output.scope.separate { save.nameFieldStringValue = destination.lastPathComponent }
        }
        guard dialog.runModal() == .OK, let url = dialog.url, active, !model.closed else { return }
        target = Target(url: url, scope: scope, mode: mode)
    }

    private func enqueue(_ output: SequenceDeliveryPlan) {
        guard active, output.issue == nil, !busy, !model.closed, let url = destination else { return }
        message = nil
        transport.pause()
        let revision = model.project, sequenceIndex = model.sequenceIndex
        do {
            let job = try output.job(project: revision, sequenceIndex: sequenceIndex, to: url)
            busy = true
            Task {
                do {
                    try await NLEExportQueue.shared.enqueueTogether([job], checkingCapacity: true)
                    if active && !model.closed { queued() }
                } catch { message = error.localizedDescription }
                busy = false
            }
        } catch { message = error.localizedDescription }
    }
}

/// Only return focus inside the original window, after AppKit has detached the sheet.
@MainActor private final class DeliveryFocus {
    private weak var window: NSWindow?
    private weak var responder: NSResponder?

    func capture() {
        window = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow
        responder = window?.firstResponder
    }

    func restore() {
        guard let window, let responder else { return }
        Task { @MainActor [weak window, weak responder] in
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(20))
                guard let window, let responder, window.isVisible else { return }
                if window.attachedSheet != nil { continue }
                if window.isKeyWindow, window.firstResponder !== responder,
                   let view = responder as? NSView, view.window === window {
                    window.makeFirstResponder(view)
                }
                return
            }
        }
    }
}

/// A private transport reads the same originals and output-sized canvas as the writer.
/// It never writes to the editor's playhead, history, source viewer or selection.
private struct DeliveryPreview: View {
    let project: NLEProject
    let sequenceIndex: Int
    let settings: NLESettings
    let intervals: [(String, Range<Int64>)]
    let joined: Bool
    let audioOnly: Bool
    let position: Int64
    @ObservedObject var transport: NLEPlayback
    @State private var selected = 0
    @State private var comparing = false
    @State private var alternate: CGImage?
    @State private var comparisonError: String?
    @State private var ready = false

    private struct Input: Equatable {
        let settings: NLESettings
        let spans: [Range<Int64>]
        let audio: Bool
    }
    private var index: Int { min(selected, intervals.count - 1) }
    private var span: Range<Int64> { intervals[index].1 }
    private var sequenceID: UUID { project.sequences[sequenceIndex].id }
    private var step: Int64 { max(1, settings.frameDuration ?? 1) }
    private var last: Int64 { (span.upperBound - span.lowerBound - 1) / step }
    private var frame: Int64 { min(last, max(0, (transport.position - span.lowerBound) / step)) }
    private var compareAt: Int64? {
        guard ready, comparing, !audioOnly, !transport.playing, transport.frame != nil,
              settings.width != settings.height else { return nil }
        return transport.position
    }

    private func revision(swapped: Bool = false) -> NLEProject {
        var copy = project
        var output = settings
        if swapped { output.width = settings.height; output.height = settings.width }
        if audioOnly {
            // Keep the output clock and mix but avoid decoding pictures during audio review.
            output.width = 16
            output.height = 16
            for i in copy.sequences[sequenceIndex].tracks.indices
                where copy.sequences[sequenceIndex].tracks[i].kind == .video {
                copy.sequences[sequenceIndex].tracks[i].hidden = true
            }
            copy.sequences[sequenceIndex].marks.removeAll()
        }
        copy.sequences[sequenceIndex].settings = output
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(audioOnly ? "Preview" : "Preview · 8-bit SDR").font(.headline)
                Spacer()
                if intervals.count > 1 {
                    Stepper("\(index + 1) of \(intervals.count)", value: Binding(
                        get: { index }, set: { i in selected = i; transport.seek(intervals[i].1.lowerBound) }
                    ), in: 0...(intervals.count - 1))
                    .disabled(!ready || transport.playing)
                }
            }
            Text(intervals[index].0).lineLimit(1).truncationMode(.middle)
            if audioOnly {
                Label("Audio Only", systemImage: "waveform").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 8) {
                    canvas(transport.frame, width: settings.width, height: settings.height, selected: true)
                    if compareAt != nil {
                        canvas(alternate, width: settings.height, height: settings.width, selected: false)
                    }
                }
            }
            if let issue = transport.error ?? comparisonError {
                Text(issue).foregroundStyle(.orange).lineLimit(3)
            }
            Slider(value: Binding(get: { Double(frame) }, set: { value in
                transport.seek(span.lowerBound + min(last, Int64(value.rounded())) * step)
            }), in: 0...Double(max(1, last)), step: 1)
                .amberControl().accessibilityLabel("Output frame")
                .disabled(last == 0 || !ready || transport.playing)
            HStack {
                Button(transport.playing ? "Pause" : "Play", action: toggle).disabled(!ready)
                Button("Restart") { transport.seek(span.lowerBound) }.disabled(!ready)
                Spacer()
                Text(String(format: "%.3f s", Double(transport.position) / Double(NLETime.scale)))
                    .monospacedDigit().help("Sequence position")
            }
            if !audioOnly && settings.width != settings.height {
                Toggle("Compare portrait and landscape", isOn: $comparing).amberControl()
                    .disabled(transport.playing)
                Text("Comparison uses the same frame at swapped dimensions while paused. Only the selected size is queued.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .previewScrub {
            guard ready, last > 0, !transport.playing else { return nil }
            return transport.beginScrub(in:span,step:step)
        }
        .task(id: Input(settings: settings, spans: intervals.map(\.1), audio: audioOnly)) {
            ready = false
            transport.shutdown()
            selected = intervals.firstIndex(where: { $0.1.contains(position) }) ?? 0
            let tick = span.contains(position) ? position : span.lowerBound
            let initial = span.lowerBound + (tick - span.lowerBound) / step * step
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            transport.load(revision(), sequenceID: sequenceID, at: initial)
            ready = transport.error == nil
        }
        .task(id: compareAt) {
            alternate = nil
            comparisonError = nil
            guard let tick = compareAt else { return }
            do {
                try await Task.sleep(for: .milliseconds(160))
                let picture = try NLEPicture(revision(swapped: true), sequenceID: sequenceID)
                let image = try await picture.frame(at: tick)
                try Task.checkCancellation()
                alternate = image
            } catch { if !Task.isCancelled { comparisonError = error.localizedDescription } }
        }
        .onChange(of: transport.position) { _, value in
            if joined && !span.contains(value), let current = intervals.firstIndex(where: { $0.1.contains(value) }) {
                selected = current
            }
        }
        .onDisappear { transport.shutdown() }
    }

    private func canvas(_ image: CGImage?, width: Int, height: Int, selected: Bool) -> some View {
        VStack(spacing: 5) {
            ZStack {
                EditSurfaceStyle.monitor
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else if transport.error == nil && comparisonError == nil {
                    ProgressView().controlSize(.small)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("\(selected ? "Selected" : "Compare") · \(width) × \(height)")
                .font(.caption).monospacedDigit().minimumScaleFactor(0.75)
        }
    }

    private func toggle() {
        if transport.playing { transport.pause(); return }
        let start = frame >= last ? span.lowerBound : span.lowerBound + frame * step
        var ranges = [start..<span.upperBound]
        if joined { ranges.append(contentsOf: intervals.dropFirst(index + 1).map(\.1)) }
        transport.play(ranges: ranges)
    }
}
