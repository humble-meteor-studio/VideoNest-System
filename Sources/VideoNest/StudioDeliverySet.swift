// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A delivery set contains independent snapshots. Framing changes are
/// restricted to a temporary copy and never mutate the timeline.
struct StudioDeliverySet: View {
    @Environment(\.dismiss) private var dismiss
    let project: NLEProject
    let activeIndex: Int
    let interval: Range<Int64>?
    let cursor: Int64
    var preferredMovie: NLEExportOptions.Mode = .mp4
    let queued: () -> Void
    var startPortrait = false
    @State private var portraitIndex: Int?
    @State private var mode = NLEExportOptions.Mode.mp4
    @State private var landscape = true
    @State private var portrait = true
    @State private var crop = true
    @State private var captions = false
    @State private var audio = Set<Int>()
    @State private var bits = 24
    @State private var name = ""
    @State private var folder: URL?
    @State private var error: String?
    @State private var busy = false
    @State private var marked = false
    @State private var previewPosition: Double?

    private var sequence: NLESequence { project.sequences[activeIndex] }
    private var targets: [AudioWaveTarget] { AudioWaveTarget.targets(sequence) }
    private var base: Range<Int64> { marked ? interval ?? 0..<sequence.duration : 0..<sequence.duration }
    private var alternate: Int { portraitIndex ?? activeIndex }
    private var short: Range<Int64> { alternate == activeIndex ? base : 0..<project.sequences[alternate].duration }
    private var requiresHLG: Bool {
        (landscape && sequence.settings.isHLG) || (portrait && project.sequences[alternate].settings.isHLG)
    }
    private var total: Int { (landscape ? 1 : 0) + (portrait ? 1 : 0) + (captions ? 1 : 0) + audio.count }

    static func framed(_ project: NLEProject, index: Int, portrait: Bool, fill: Bool) -> NLEProject {
        var copy = project, seq = copy.sequences[index]
        seq.settings.width = portrait ? 1080 : 1920
        seq.settings.height = portrait ? 1920 : 1080
        if fill {
            for i in seq.tracks.indices where seq.tracks[i].kind == .video {
                for j in seq.tracks[i].clips.indices {
                    var framing = seq.tracks[i].clips[j].transform ?? NLETransform()
                    framing.fill = true
                    seq.tracks[i].clips[j].transform = framing
                }
            }
        }
        copy.sequences[index] = seq
        return copy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Delivery Set").font(.title2.bold())
                Spacer()
                Text(total == 1 ? "1 file · frozen edit" : "\(total) files · frozen together").foregroundStyle(.secondary)
            }
            HStack {
                TextField("File prefix", text: $name)
                Button("Destination…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK { folder = panel.url }
                }
                Text(folder?.path ?? "Choose a folder").lineLimit(1).truncationMode(.middle)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading) {
                    HStack {
                        preview(activeIndex, false, base)
                        preview(alternate, true, short)
                    }.frame(height: 175)
                    HStack {
                        Text("Preview").font(.caption)
                        Slider(value: Binding(get: { fraction }, set: { previewPosition = $0 }), in: 0...1)
                            .accessibilityLabel("Compare at relative position")
                        Text(EditSurfaceStyle.time(position(base))).monospacedDigit().font(.caption)
                    }
                    Toggle("16:9 master · 1920 × 1080", isOn: $landscape)
                    Toggle("9:16 version · 1080 × 1920", isOn: $portrait)
                    Picker("Portrait", selection: Binding(get: { alternate }, set: { portraitIndex = $0 })) {
                        ForEach(project.sequences.indices, id: \.self) { i in Text(project.sequences[i].name).tag(i) }
                    }.disabled(!portrait)
                    Toggle("Fill portrait frame · crop edges", isOn: $crop).disabled(!portrait)
                    if portrait && crop {
                        Label("Cropping can cut off text in the source picture.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Picker("Movie", selection: $mode) {
                        ForEach(requiresHLG ? [.hevc] : [NLEExportOptions.Mode.mp4, .render, .hevc, .proRes, .proResHQ], id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("Each version uses its sequence’s applied mix and text. A different portrait sequence uses its full duration.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                VStack(alignment: .leading) {
                    Text(sequence.name).font(.headline)
                    Toggle("In to Out", isOn: $marked).disabled(interval == nil)
                    Text(EditSurfaceStyle.time(base.lowerBound) + " – " + EditSurfaceStyle.time(base.upperBound)).monospacedDigit()
                    Toggle("Subtitle file · SRT", isOn: $captions)
                        .disabled(!hasCues)
                        .onChange(of: hasCues) { if !hasCues { captions = false } }
                    Divider()
                    Picker("WAV", selection: $bits) {
                        Text("16-bit").tag(16)
                        Text("24-bit").tag(24)
                        Text("32-bit float").tag(32)
                    }
                    Button("Select Master and Groups") {
                        audio = Set(targets.indices.filter { targets[$0].track == nil })
                    }.disabled(!hasAudio)
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(targets.indices, id: \.self) { i in
                                Toggle(targets[i].label, isOn: Binding(get: { audio.contains(i) }, set: { enabled in
                                    if enabled { audio.insert(i) } else { audio.remove(i) }
                                }))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.disabled(!hasAudio)
                    Text(targets.contains(where: \.isFXReturn)
                         ? "Sum Direct, groups and FX Return once. Exclude Master and tracks."
                         : "Sum Direct and groups once. Exclude Master and tracks.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }.frame(width: 256)
            }
            if let error { Text(error).foregroundStyle(.orange).lineLimit(3) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(total == 1 ? "Queue 1 File" : "Queue \(total) Files") { submit() }.amberPrimary()
                    .disabled(total == 0 || folder == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(18).frame(width: 780, height: 554).disabled(busy).interactiveDismissDisabled(busy)
        .modifier(EditSystemAppearance())
        .onAppear {
            name = sequence.name
            if startPortrait { landscape = false; portrait = true }
            mode = sequence.settings.channels > 2 || sequence.settings.sampleRate > 48_000 ? .render : .mp4
            if preferredMovie.rendered && (preferredMovie != .mp4 || mode == .mp4) { mode = preferredMovie }
            if requiresHLG { mode = .hevc }
            marked = interval != nil
        }
        .onChange(of: requiresHLG) { _, needsHLG in
            if needsHLG { mode = .hevc }
        }
    }

    private var hasAudio: Bool { sequence.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty } }
    private var hasCues: Bool { sequence.marks.contains { $0.subtitle == true && $0.start < base.upperBound && $0.end > base.lowerBound } }

    private var fraction: Double {
        previewPosition ?? (base.contains(cursor) ? Double(cursor - base.lowerBound) / Double(max(1, base.count)) : 0)
    }
    private func position(_ span: Range<Int64>) -> Int64 {
        span.isEmpty ? span.lowerBound : span.lowerBound + min(Int64(span.count) - 1, Int64(Double(span.count) * fraction))
    }

    private func preview(_ index: Int, _ vertical: Bool, _ span: Range<Int64>) -> some View {
        let copy = Self.framed(project, index: index, portrait: vertical, fill: vertical && crop)
        let seq = copy.sequences[index]
        let warnings = StudioCheck.titleRisks(seq, settings: seq.settings, span: span)
        return StudioOutputFrame(project: copy, sequence: seq, tick: position(span),
                          key: "\(index)-\(span)-\(vertical && crop)-\(position(span))", warn: !warnings.isEmpty)
    }

    private func submit() {
        guard let folder else { return }
        busy = true
        error = nil
        do {
            var jobs = [NLEExportJob]()
            let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            guard !safe.hasPrefix("."), safe.utf8.count < 150 else { throw NLEExportJob.Failure.destination }
            func add(_ snapshot: NLEProject, _ index: Int, _ span: Range<Int64>, _ suffix: String, _ options: NLEExportOptions) throws {
                let filename = safe + "-" + suffix.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + "." + options.fileExtension
                let seq = snapshot.sequences[index]
                if options.mode == .mp4 && (seq.settings.channels > 2 || seq.settings.sampleRate > 48_000) {
                    throw SequenceText.Failure("Choose MOV with PCM for this audio layout.")
                }
                guard filename.utf8.count <= 250 else { throw NLEExportJob.Failure.destination }
                var frozenOptions = options
                frozenOptions.editRevision = try NLEExportQueue.editID(project, project.sequences[index])
                jobs.append(try NLEExportJob(project: snapshot, sequenceID: seq.id,
                    to: folder.appendingPathComponent(filename), range: span, options: frozenOptions))
            }
            if landscape { try add(Self.framed(project, index: activeIndex, portrait: false, fill: false), activeIndex, base, "16x9", .init(mode: mode)) }
            if portrait { try add(Self.framed(project, index: alternate, portrait: true, fill: crop), alternate, short, "9x16", .init(mode: mode)) }
            if captions { try add(project, activeIndex, base, "Subtitles", .init(sidecar: true, mode: .audio)) }
            for i in audio.sorted() {
                var target = targets[i]
                target.bits = bits
                try add(project, activeIndex, base, target.label, .init(wav: target, mode: .audio))
            }
            Task {
                do {
                    try await NLEExportQueue.shared.enqueueTogether(jobs, checkingCapacity: true)
                    dismiss()
                    queued()
                } catch { self.error = error.localizedDescription }
                busy = false
            }
        } catch { self.error = error.localizedDescription; busy = false }
    }
}

private struct StudioOutputFrame: View {
    let project: NLEProject
    let sequence: NLESequence
    let tick: Int64
    let key: String
    let warn: Bool
    @State private var image: CGImage?
    @State private var issue: String?
    var body: some View {
        VStack {
            ZStack {
                Color.black
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
                else if let issue { Text(issue).font(.caption).padding() }
                else { ProgressView() }
            }.clipShape(RoundedRectangle(cornerRadius: 6))
            if warn { Text("Check text near edges").font(.caption).foregroundStyle(.orange) }
        }.task(id: key) {
            image = nil
            issue = nil
            do {
                try await Task.sleep(for: .milliseconds(90))
                let picture = try NLEPicture(project, sequenceID: sequence.id)
                let frame = try await picture.frame(at: tick)
                try Task.checkCancellation()
                image = frame
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
