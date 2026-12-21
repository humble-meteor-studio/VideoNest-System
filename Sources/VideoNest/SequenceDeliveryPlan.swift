// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A snapshot of the sheet's choices. Preview, summary and enqueue use the
/// same intervals, output names and audio mode. No file IO happens here.
struct SequenceDeliveryPlan {
    enum Scope: String, CaseIterable {
        case whole = "Entire Sequence", marked = "In to Out", join = "Join Marked Ranges"
        case split = "Separate Marked Ranges", clips = "Separate V1 Clips", selected = "Selected Clip Interval"
        var separate: Bool { self == .split || self == .clips }
    }

    typealias Interval = (String, Range<Int64>)
    let scope: Scope
    let intervals: [Interval]
    let files: [Interval]
    let settings: NLESettings
    let options: NLEExportOptions
    let totalSeconds: Double
    let audio: String
    let estimatedMB: Double
    private let previewIssue: String?
    private(set) var blockedSource: NLESource?
    private let duplicate: String?
    var specification: String {
        let mode = options.mode
        guard mode != .audio else { return "\(mode.title) · 32-bit float" }
        let rate = settings.frameRateLabel
        let geometry = "\(settings.width) × \(settings.height)"
        let quality: String
        if mode.professional { quality = "4:2:2 VBR" }
        else if !mode.rendered { quality = "Source packets" }
        else { quality = String(format: "%.3g Mbps", Double(options.bitrate) / 1e6) }
        let color = mode.rendered ? (settings.isHLG ? "Rec.2100 HLG" : "Rec.709 SDR") : "Source tags"
        return "\(mode.title) · \(geometry) · \(rate) · \(color) · \(mode.outputDepth(settings))-bit · \(quality)"
    }

    var canPreview: Bool { previewIssue == nil }
    var issue: String? {
        previewIssue ?? duplicate.map { "Duplicate “\($0)”. Start the template with {n}." }
    }
    var fileCount: Int { scope.separate ? files.count : (totalSeconds > 0 ? 1 : 0) }

    init(sequence: NLESequence, sources: [NLESource], offline: Set<UUID>, scope: Scope, intervals: [Interval],
         template: String, settings: NLESettings, mbps: Double, mode: NLEExportOptions.Mode,
         smart: NLESmartRender.Options) {
        self.scope = scope
        self.intervals = intervals
        self.settings = settings
        // ProRes, passthrough and PCM have no editable bitrate. Do not copy a
        // stale H.264 value into the preview or frozen job for those outputs.
        let rate = mode.rendered && !mode.professional ? mbps : 8.0
        let validRate = (0.1...200).contains(rate)
        let spans = intervals.map(\.1)
        options = NLEExportOptions(mode: mode, bitrate: validRate ? Int(rate * 1_000_000) : 0,
                                   ranges: scope == .join ? spans : [])
        files = scope.separate ? intervals.enumerated().map { index, item in
            let stem = template.replacingOccurrences(of: "{n}", with: String(format: "%03d", index+1))
                .replacingOccurrences(of: "{name}", with: item.0.isEmpty ? sequence.name : item.0)
                .components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: "-")
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
            var result = String(stem.prefix(160))
            while result.utf8.count > 240 { result.removeLast() }
            if result.isEmpty { result = "Export-\(index+1)" }
            return (result + "." + mode.fileExtension, item.1)
        } : []
        let ticks = spans.reduce(Int128(0)) { $0 + Int128($1.count) }
        totalSeconds = Double(ticks) / Double(NLETime.scale)
        let hasAudio = sequence.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
        estimatedMB = Double(options.estimatedBytes(seconds: totalSeconds, format: settings, hasAudio: hasAudio)) / 1e6
        if !hasAudio {
            audio = "No audio track"
        } else {
            let sound = switch mode {
            case .copy: "Original PCM"
            case .mp4: "AAC mix"
            case .audio: "Audio only · PCM mix"
            case .render, .remix, .hevc, .proRes, .proResHQ: "PCM mix"
            }
            audio = "\(sound) · \(settings.channels) ch"
        }

        duplicate = NLEExportJob.duplicateName(in: files)
        let duration = sequence.duration
        if spans.isEmpty || spans.contains(where: { $0.isEmpty || $0.lowerBound < 0 || $0.upperBound > duration }) {
            previewIssue = switch scope {
            case .selected: "Select a clip in Edit first."
            case .clips: "Add at least one clip to V1."
            case .marked: "Set Out after In within the sequence."
            case .join, .split: "Add non-empty timeline ranges in Edit first."
            case .whole: "Add a clip to the sequence first."
            }
        } else if scope == .join && ticks >= Int128(Int64.max) {
            previewIssue = "Shorten the joined ranges."
        } else if !(16...8192).contains(settings.width) || !(16...8192).contains(settings.height)
                    || settings.width % 2 != 0 || settings.height % 2 != 0 {
            previewIssue = "Use even dimensions between 16 and 8192 pixels."
        } else if settings.frameDuration == nil {
            previewIssue = "Choose a supported frame rate."
        } else if !validRate {
            previewIssue = "Enter a video bit rate between 0.1 and 200 Mbps."
        } else if settings.isHLG && mode != .audio && mode != .hevc {
            previewIssue = "Choose HEVC Main 10 to deliver HLG."
        } else if mode == .mp4 && (settings.channels > 2 || settings.sampleRate > 48_000) {
            previewIssue = "Choose MOV with PCM for surround or 96 kHz audio."
        } else if mode == .audio && !hasAudio {
            previewIssue = "Add an audio clip or choose video output."
        } else if (mode == .copy || mode == .remix) &&
                    (scope == .join || spans.count != 1 || settings != sequence.settings ||
                     !(mode == .copy ? smart.passthrough : smart.copyVideo)) {
            previewIssue = "Stream copy requires a single verified interval. Choose full rendering."
        } else if !offline.isEmpty || sources.contains(where: { $0.fingerprint?.isEmpty != false }) {
            let inputs = NLEExportJob.SourceMap(sequence, sources: sources, audioOnly: mode == .audio).sources(in: spans)
            if let source = inputs.first(where: { offline.contains($0.id) || $0.fingerprint?.isEmpty != false }) {
                blockedSource = source
                previewIssue = "Unverified original “\(source.url.lastPathComponent)”. Wait for verification or relink in Media."
            } else { previewIssue = nil }
        } else { previewIssue = nil }
    }

    func job(project: NLEProject, sequenceIndex: Int, to destination: URL) throws -> NLEExportJob {
        guard issue == nil else { throw NLEExportJob.Failure.state }
        var revision = project
        revision.sequences[sequenceIndex].settings = settings
        var frozenOptions = options
        frozenOptions.editRevision = try NLEExportQueue.editID(project, project.sequences[sequenceIndex])
        return try NLEExportJob(project: revision, sequenceID: revision.sequences[sequenceIndex].id,
                                to: destination, range: scope == .join || scope.separate ? nil : intervals.first?.1,
                                separate: scope.separate, options: frozenOptions, files: files)
    }
}
