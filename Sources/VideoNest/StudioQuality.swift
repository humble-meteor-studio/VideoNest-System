// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AVFoundation

/// Session state, never serialized into an edit or a delivery snapshot.
struct StudioOutputChoice {
    var sequence: UUID?
    var destination: URL?
    var marked = false
    var deliveryInterval: Range<Int64>?
    var deliveryGeneration: UInt64?
    var scope: SequenceDeliveryPlan.Scope = .whole
    var settings: NLESettings?
    var mode: NLEExportOptions.Mode?
    var accepted = Set<String>()
    var acceptedRevision: String?
    var filter = "All"
    var returnID: String?
    var result: StudioCheck.Report?
    var cache = StudioCheck.Cache()
}

enum StudioCheck {
    struct Finding: Identifiable, Sendable {
        let text: String
        let tick: Int64
        let clip: UUID?
        let tool: StudioTool
        var blocking = false
        var id: String { "\(clip?.uuidString ?? "")-\(tick)-\(text)" }
    }
    struct Report: Sendable {
        var findings: [Finding] = []
        var notes = [String]()
        var stamps = [UUID: [Int64]]()
        var revision = ""
        var key = ""
    }
    struct Input: Sendable {
        var project: NLEProject
        var index: Int
        var span: Range<Int64>
        var settings: NLESettings
        var mode: NLEExportOptions.Mode
        var destination: URL?
        var offline: Set<UUID>
        var bitrate = 8_000_000
        var seq: NLESequence { project.sequences[index] }
        var key: String {
            "\(seq.id)-\(span)-\(mode.rawValue)-\(settings.width)x\(settings.height)-\(settings.frameRateLabel)-\(settings.channels)-\(settings.sampleRate)-\(settings.colorSpace)-\(settings.bitDepth)-\(bitrate)-\(destination?.path ?? "")"
        }
    }

    /// Cache only the most recent audio measurement. Moving the destination
    /// or changing the output framing cannot change the measured samples.
    actor Cache {
        private var pictureKey: NLESequence?
        private var pictureSpan: Range<Int64>?
        private var pictureStamps = [UUID: [Int64]]()
        private var recentPictures: ([Finding], Int)?
        private(set) var pictureRuns = 0, audioRuns = 0

        func inspectFrames(_ input: Input, stamps: [UUID: [Int64]]) async throws -> ([Finding], Int) {
            var key = input.seq
            key.settings = input.settings
            key.tracks.removeAll { $0.kind == .audio }
            key.mastering = nil
            key.audioGroups = nil
            key.audioReturn = nil
            key.resumePosition = nil
            let videoIDs = Set(key.tracks.flatMap(\.clips).map(\.sourceID))
            let inputs = stamps.filter { videoIDs.contains($0.key) }
            if key == pictureKey, pictureSpan == input.span, pictureStamps == inputs, let recentPictures {
                return recentPictures
            }
            let result = try await StudioCheck.pictures(input)
            try Task.checkCancellation()
            pictureRuns += 1
            pictureKey = key
            pictureStamps = inputs
            pictureSpan = input.span
            recentPictures = result
            return result
        }
        private var mix: NLESequence?
        private var interval: Range<Int64>?
        private var inputs = [UUID: [Int64]]()
        private var reading: NLEAudioMixer.Loudness?
        func levels(_ input: Input, stamps: [UUID: [Int64]]) async throws -> NLEAudioMixer.Loudness {
            var key = input.seq
            key.tracks.removeAll { $0.kind != .audio }
            key.marks = []
            key.pictureLayers = nil
            key.resumePosition = nil
            if key == mix, interval == input.span, stamps == inputs, let reading { return reading }
            let mixer = try NLEAudioMixer(project: input.project, sequence: input.seq, range: input.span)
            let result = try await mixer.measure()
            try Task.checkCancellation()
            inputs = stamps
            mix = key
            interval = input.span
            audioRuns += 1
            reading = result
            return result
        }
    }

    static func titleRisks(_ seq: NLESequence, settings: NLESettings, span: Range<Int64>) -> [NLEMark] {
        seq.marks.filter { mark in
            guard mark.isTitle || mark.subtitle == true, mark.start < span.upperBound, mark.end > span.lowerBound else { return false }
            let style = mark.title ?? NLETitle()
            let size = style.size * (style.scale ?? 1)
            let longest = mark.text.split(separator: "\n").map(\.count).max() ?? 0
            return abs(style.x) * 2 + size * Double(longest) * 0.56 > Double(settings.width) ||
                   abs(style.y) * 2 + size > Double(settings.height)
        }
    }

    static func timeline(_ input: Input) -> [Finding] {
        let seq = input.seq, span = input.span
        var result = [Finding]()
        if input.mode != .audio {
            let video = seq.tracks.filter { $0.kind == .video && $0.hidden != true }
                .flatMap(\.clips).sorted { $0.start < $1.start }
            var end = span.lowerBound
            for clip in video where clip.end > span.lowerBound && clip.start < span.upperBound {
                if clip.ramp?.multiPoint?.method == .flow {
                    let info = clip.masks == nil ? "Optical flow · check overlaps and fast movement. Frame blend on unavailable frames." : "Frame blend replaces optical flow for protected masks."
                    result.append(.init(text: info, tick: clip.start, clip: clip.id, tool: .edit))
                }
                if let uncertain = clip.motion77?.warnings(clip).first {
                    let time = clip.sequenceTime(for:.init(property:.x,source:uncertain.lowerBound,value:0)) ?? clip.start
                    result.append(.init(text: "Uncertain tracking · review every marked interval before sharing", tick: time, clip: clip.id, tool: .effects))
                }
                if clip.motion77?.maskID != nil {
                    result.append(.init(text: "Review tracked mask coverage including transition tails before sharing.", tick: clip.start, clip: clip.id, tool: .effects))
                }
                if clip.start > end {
                    result.append(.init(text: "Possible gap before \(clip.name)", tick: end, clip: clip.id, tool: .edit))
                }
                end = max(end, clip.end)
            }
            if end < span.upperBound {
                result.append(.init(text: "No video clip to the end of this range", tick: end, clip: nil, tool: .edit))
            }
            let cues = seq.marks.filter { $0.start < span.upperBound && $0.end > span.lowerBound }
            let issues = SequenceText.diagnose(cues, duration: seq.duration)
            for cue in cues where issues.overlaps.contains(cue.id) || issues.empty.contains(cue.id) ||
                issues.outside.contains(cue.id) || issues.invalidTime.contains(cue.id) {
                result.append(.init(text: "Review timing or text · \(cue.text.prefix(40))", tick: cue.start, clip: nil, tool: .titles))
            }
            for mark in titleRisks(seq, settings: input.settings, span: span) {
                result.append(.init(text: "Text may extend beyond the frame · \(mark.text.prefix(40))", tick: mark.start, clip: nil, tool: .titles))
            }
        }
        let audio = seq.tracks.filter { $0.kind == .audio }.flatMap(\.clips)
        if !audio.contains(where: { $0.start < span.upperBound && $0.end > span.lowerBound }) {
            result.append(.init(text: "No audio in this range", tick: span.lowerBound, clip: nil, tool: .audio, blocking: input.mode == .audio))
        }
        if input.mode == .mp4 && (input.settings.channels > 2 || input.settings.sampleRate > 48_000) {
            result.append(.init(text: "Choose MOV with PCM for this audio layout", tick: span.lowerBound, clip: nil, tool: .exportFilm, blocking: true))
        }
        if let target = input.destination {
            let fm = FileManager.default
            if fm.fileExists(atPath: target.path) || !fm.isWritableFile(atPath: target.deletingLastPathComponent().path) {
                result.append(.init(text: "Choose an unused file in a writable folder", tick: span.lowerBound, clip: nil, tool: .exportFilm, blocking: true))
            }
        }
        return result
    }

    // Sample the rendered frame at the chosen dimensions. Keep Check bounded
    // on long edits. A dark frame requires judgement, never an automatic edit.
    private static func dark(_ image: CGImage) -> Bool {
        guard let ctx = CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8,
              bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 18))
        guard let data = ctx.data else { return false }
        return UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 576)
            .filter { $0 > 12 }.count <= 4
    }

    private static func pictures(_ input: Input) async throws -> ([Finding], Int) {
        let span = input.span
        var project = input.project
        project.sequences[input.index].settings = input.settings
        let image = try NLEPicture(project, sequenceID: input.seq.id)
        let clips = input.seq.tracks.filter { $0.kind == .video && $0.hidden != true }
            .flatMap(\.clips).filter { $0.end > span.lowerBound && $0.start < span.upperBound }
            .sorted { $0.start < $1.start }
        var issues = [Finding](), times = Set<Int64>()
        let count = min(clips.count, 12)
        for i in 0..<count {
            let clip = clips[i * (clips.count - 1) / max(1, count - 1)]
            let start = max(span.lowerBound, clip.start)
            let tick = start + (min(clip.end, span.upperBound) - start) / 2
            guard times.insert(tick).inserted else { continue }
            try Task.checkCancellation()
            do {
                if dark(try await image.frame(at: tick)) {
                    issues.append(.init(text: "Very dark frame · check if intentional", tick: tick, clip: clip.id, tool: .edit))
                }
            } catch {
                try Task.checkCancellation()
                issues.append(.init(text: "Could not render picture · \(clip.name)", tick: tick, clip: clip.id, tool: .edit, blocking: true))
            }
        }
        return (issues, times.count)
    }

    @concurrent static func run(_ input: Input, cache: Cache,
                                freeBytes: @Sendable (URL) -> Int64? = { NLEExportOptions.availableSpace(at: $0) }) async throws -> Report {
        let seq = input.seq
        guard !input.span.isEmpty, input.span.upperBound <= seq.duration else { throw NLEExportJob.Failure.range }
        var report = Report(findings: timeline(input), revision: try NLEExportQueue.editID(input.project, seq), key: input.key)
        if let target = input.destination {
            let options = NLEExportOptions(mode: input.mode, bitrate: input.bitrate)
            let hasAudio = seq.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
            let estimate = options.estimatedBytes(seconds: Double(input.span.count) / Double(NLETime.scale),
                                                  format: input.settings, hasAudio: hasAudio)
            let needed = NLEExportOptions.requiredSpace(estimate: estimate)
            if let space = freeBytes(target) {
                let need = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                let have = ByteCountFormatter.string(fromByteCount: space, countStyle: .file)
                report.notes.append("Estimated need \(need) · \(have) available")
                if space < needed {
                    report.findings.append(.init(text: "Insufficient space · choose another destination", tick: input.span.lowerBound,
                                                  clip: nil, tool: .exportFilm, blocking: true))
                }
            } else {
                report.findings.append(.init(text: "Free space unknown · check the destination", tick: input.span.lowerBound,
                                              clip: nil, tool: .exportFilm))
            }
        } else {
            report.notes.append("Destination and free space pending · choose a file.")
        }
        let sources = NLEExportJob.SourceMap(seq, sources: input.project.sources, audioOnly: input.mode == .audio).sources(in: [input.span])
        for source in sources {
            try Task.checkCancellation()
            guard let stamp = NLEImport.identity(source.url), !input.offline.contains(source.id), source.fingerprint?.isEmpty == false else {
                let clip = seq.tracks.lazy.flatMap(\.clips).first { $0.sourceID == source.id }
                report.findings.append(.init(text: "Locate original · \(source.url.lastPathComponent)", tick: clip?.start ?? 0,
                                             clip: clip?.id, tool: .media, blocking: true))
                continue
            }
            report.stamps[source.id] = stamp
        }
        report.notes.append("\(sources.count) required originals · full content verification at export.")
        if report.stamps.count == sources.count && seq.tracks.contains(where: { $0.kind == .audio && !$0.clips.isEmpty }) {
            let audioIDs = Set(seq.tracks.filter { $0.kind == .audio }.flatMap(\.clips).map(\.sourceID))
            let levels = try await cache.levels(input, stamps: report.stamps.filter { audioIDs.contains($0.key) })
            if let peak = levels.truePeakDB ?? levels.samplePeakDB {
                report.notes.append(String(format: "Peak %.2f dB", peak))
                if peak > -1 { report.findings.append(.init(text: "Check mix headroom", tick: input.span.lowerBound, clip: nil, tool: .audio)) }
            } else {
                report.findings.append(.init(text: "Possible silence", tick: input.span.lowerBound, clip: nil, tool: .audio))
            }
            if let value = levels.integratedLUFS { report.notes.append(String(format: "%.1f LUFS", value)) }
        }
        if input.mode != .audio && !report.findings.contains(where: \.blocking) {
            let (issues, count) = try await cache.inspectFrames(input, stamps: report.stamps)
            report.findings += issues
            report.notes.append("\(count) picture samples · spot check only")
        }
        try Task.checkCancellation()
        // A system thumbnail or last-opened attribute can update ctime.
        // Accept metadata-only changes only on the same inode with a full
        // hash match. A path swap or any change during rechecking is unsafe.
        for source in sources {
            guard let before = report.stamps[source.id] else { continue }
            let after = NLEImport.identity(source.url)
            if before != after {
                guard let after, after.prefix(3) == before.prefix(3) else { throw NLEImport.Failure.changed }
                try await NLEMedia.verify(source)
                report.stamps[source.id] = after
            }
        }
        guard sources.allSatisfy({ report.stamps[$0.id] == nil || report.stamps[$0.id] == NLEImport.identity($0.url) })
        else { throw NLEImport.Failure.changed }
        var seen = Set<String>()
        report.findings = report.findings.filter { seen.insert($0.id).inserted }
        return report
    }
}

extension SequenceEditor {
    var studioCheckInput: StudioCheck.Input {
        let seq = sequence, choice = outputChoice
        let valid = choice.sequence == seq.id
        let mode = initialDelivery ?? .mp4
        let marked = valid && choice.marked
        let end = marked ? min(outPoint ?? seq.duration, seq.duration) : seq.duration
        let custom = marked && choice.deliveryGeneration == generation ? choice.deliveryInterval : nil
        var output = seq.settings
        var bitrate = 8_000_000
        if mode.rendered, let prior = deliveryPreferences[seq.id], prior.input == seq.settings {
            let profile = prior.profile
            output.width = profile.width
            output.height = profile.height
            let rate = profile.rate.split(separator: "/").compactMap { Int($0) }
            if rate.count == 2 { output.fpsNumerator = rate[0]; output.fpsDenominator = rate[1] }
            if (0.1...200).contains(profile.mbps) { bitrate = Int(profile.mbps * 1_000_000) }
        }
        let sameFile = valid && choice.mode == mode && (choice.scope == .whole || choice.scope == .marked)
        return .init(project: project, index: sequenceIndex,
                     span: custom ?? ((marked ? min(inPoint, end) : 0)..<end),
                     settings: output, mode: mode,
                     destination: sameFile ? choice.destination : nil, offline: offline, bitrate: bitrate)
    }
}

struct StudioQualityView: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var work: Task<Void, Never>?
    @State private var message: String?
    @State private var request: UUID?
    private var choice: StudioOutputChoice { model.outputChoice }
    private var input: StudioCheck.Input { model.studioCheckInput }

    private func chooseTarget() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = input.seq.name + "." + input.mode.fileExtension
        panel.allowedContentTypes = input.mode == .mp4 ? [.mpeg4Movie] : [.quickTimeMovie]
        panel.directoryURL = input.destination?.deletingLastPathComponent()
        panel.message = "Choose a new file to check available space. This does not start an export."
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.deliveryChoice = input.mode.rawValue
        model.outputChoice.mode = input.mode
        model.outputChoice.scope = choice.marked ? .marked : .whole
        model.outputChoice.destination = url
        model.outputChoice.result = nil
        message = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("04 Check", systemImage: "checkmark.seal").font(.title2.bold())
                Spacer()
                Button("Back to Edit") { model.guideJump = .edit; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Review Export…") { model.guideJump = .exportFilm; dismiss() }
                    .disabled(!model.canReviewExport || work != nil)
            }
            HStack {
                Picker("Delivery", selection: Binding(get: { input.mode }, set: { value in
                    model.deliveryChoice = value.rawValue
                    model.outputChoice.mode = value
                    model.outputChoice.destination = nil
                    model.outputChoice.result = nil
                })) {
                    ForEach(input.settings.isHLG ? [.hevc, .audio] : [NLEExportOptions.Mode.mp4, .render, .hevc, .proRes, .proResHQ, .audio], id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                Toggle("In to Out", isOn: $model.outputChoice.marked)
                    .onChange(of: model.outputChoice.marked) {
                        model.outputChoice.deliveryInterval = nil
                        model.outputChoice.destination = nil
                    }
                Button(input.destination == nil ? "Destination…" : "Change…") { chooseTarget() }
                    .disabled(work != nil)
                Button(work == nil ? "Run Check" : "Stop", action: run).amberPrimary()
                    .disabled(work == nil && (input.span.isEmpty || model.checkingMedia))
            }
            Text(input.seq.name + " · " + input.settings.frameRateLabel + " · " +
                 EditSurfaceStyle.time(input.span.lowerBound) + " – " + EditSurfaceStyle.time(input.span.upperBound) +
                 " · " + (input.destination?.lastPathComponent ?? "Destination pending")).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary)
            if choice.sequence == model.sequence.id && ![SequenceDeliveryPlan.Scope.whole, .marked].contains(choice.scope) {
                Text("Check covers the displayed range. Review split or selected outputs individually in Export.").font(.caption)
            }
            if model.audioDrafts.count > 0 {
                Label("Unapplied changes · measuring the applied mix", systemImage: "waveform").foregroundStyle(.orange)
            }
            if let message { Text(message).foregroundStyle(.orange) }
            if model.checkingMedia {
                ProgressView("Checking original media…").frame(maxHeight: .infinity)
            } else if work != nil {
                ProgressView("Checking originals, timeline and applied mix…").frame(maxHeight: .infinity)
            } else if let result = choice.result, result.key == input.key {
                report(result)
            } else {
                ContentUnavailableView("Not checked", systemImage: "list.bullet.clipboard",
                    description: Text("Check the timeline, titles, required originals and audio. You can also go straight to Export."))
            }
            Text("Review picture, sync and creative choices yourself. Technical checks do not certify a finished file.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(18).frame(width: 710, height: 480).modifier(EditSystemAppearance())
        .onAppear {
            model.player.pause()
            if choice.sequence != model.sequence.id {
                model.outputChoice = StudioOutputChoice(sequence: model.sequence.id)
                if let summary = model.studioPage.lastCheck {
                    // History supplies navigation, never an approval for new media or an unverified destination.
                    model.outputChoice.filter = summary.filter == "Open" ? "Open" : "All"
                    model.outputChoice.returnID = summary.lastIssue
                    message = summary.summary + ". Run Check to refresh."
                }
            } else if let report = choice.result,
                      report.revision != (try? NLEExportQueue.editID(model.project, model.sequence)) ||
                        report.stamps.contains(where: { id, stamp in
                            guard let src = model.project.sources.first(where: { $0.id == id }) else { return true }
                            return NLEImport.identity(src.url) != stamp || model.offline.contains(id)
                        }) {
                model.outputChoice.result = nil
                message = "Changed since the last check. Run Check to refresh."
            }
        }
        .onChange(of: model.generation) { model.outputChoice.result = nil; stop() }
        .onChange(of: input.key) { stop() }
        .onChange(of: model.checkingMedia) {
            if model.checkingMedia { stop(); model.outputChoice.result = nil }
        }
        .onDisappear { model.leaveCheck(); stop() }
    }

    private func report(_ value: StudioCheck.Report) -> some View {
        VStack(alignment: .leading) {
            let open = value.findings.filter { $0.blocking || !choice.accepted.contains($0.id) }
            let blocked = open.filter(\.blocking).count
            HStack {
                Label(blocked > 0 ? "\(blocked) blocking · \(open.count) open" :
                    open.isEmpty ? "No open findings" : "\(open.count) to review",
                    systemImage: blocked > 0 ? "xmark.octagon" : open.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(blocked > 0 ? Color.red : open.isEmpty ? Color.primary : Color.orange)
                Spacer()
                Text(input.destination == nil ? "Destination pending" : "Destination selected")
                    .foregroundStyle(.secondary)
            }
            Text(value.notes.joined(separator: " · ")).font(.caption).fixedSize(horizontal: false, vertical: true)
            Picker("Show", selection: $model.outputChoice.filter) {
                ForEach(["All", "Open", "Accepted"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.segmented)
            let filtered = value.findings.filter { item in
                let accepted = choice.accepted.contains(item.id) && !item.blocking
                return choice.filter == "All" || (choice.filter == "Accepted") == accepted
            }
            ScrollViewReader { reader in
                List(filtered) { issue in
                    let accepted = choice.accepted.contains(issue.id) && !issue.blocking
                    Group {
                        HStack {
                            Image(systemName: issue.blocking ? "xmark.octagon" : accepted ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(issue.blocking ? Color.red : accepted ? Color.green : Color.orange)
                            Text(EditSurfaceStyle.time(issue.tick)).monospacedDigit()
                            Text(issue.text)
                            Spacer()
                            if !issue.blocking {
                                Button(accepted ? "Reopen" : "Accept") {
                                    if accepted { model.outputChoice.accepted.remove(issue.id) }
                                    else { model.outputChoice.accepted.insert(issue.id) }
                                }
                            }
                            Button("Inspect") {
                                model.outputChoice.returnID = issue.id
                                if let id = issue.clip { model.selection = [id] }
                                model.player.seek(issue.tick)
                                model.guideJump = issue.tool
                                dismiss()
                            }
                        }.id(issue.id)
                    }
                }.onAppear { if let id = choice.returnID { reader.scrollTo(id) } }
                .overlay {
                    if filtered.isEmpty {
                        Text(value.findings.isEmpty ? "No issues found in completed checks." :
                            choice.filter == "Accepted" ? "No findings accepted." : "All findings reviewed.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func stop() {
        guard work != nil else { return }
        request = nil
        work?.cancel()
        work = nil
        message = "Check stopped · no new result"
    }

    private func run() {
        if work != nil { stop(); return }
        guard !model.checkingMedia else { return }
        let current = input, id = UUID(), cache = choice.cache
        request = id
        model.outputChoice.result = nil
        message = nil
        work = Task {
            defer { if request == id { work = nil } }
            do {
                let report = try await StudioCheck.run(current, cache: cache)
                guard !Task.isCancelled, !model.checkingMedia, request == id, input.key == report.key,
                      input.seq == current.seq, input.offline == current.offline else { return }
                if model.outputChoice.acceptedRevision != report.revision + report.key {
                    model.outputChoice.accepted = []
                    model.outputChoice.acceptedRevision = report.revision + report.key
                }
                model.outputChoice.accepted.formIntersection(report.findings.map(\.id))
                if let anchor = model.outputChoice.returnID, !report.findings.contains(where: { $0.id == anchor }) {
                    model.outputChoice.returnID = nil
                    message = "The selected finding is absent from this check. Review the current scope."
                }
                model.outputChoice.result = report
                model.rememberCheck(report)
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}
