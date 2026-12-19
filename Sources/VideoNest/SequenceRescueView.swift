// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension RepairSummary {
    var recoveredRanges: [Range<Double>] {
        var result = [Range<Double>]()
        var t = 0.0
        for gap in damage.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let end = min(duration, gap.lowerBound)
            if t < end { result.append(t..<end) }
            t = max(t, gap.upperBound)
        }
        if t < duration { result.append(t..<duration) }
        return result
    }

    @concurrent func recover(to output: URL) async throws -> NLESource {
        guard CacheStamp(source) == stamp else { throw RepairExport.Failure.changed }
        let fingerprint = try NLEMedia.fingerprint(source)
        try await RepairExport.save(self, to: output)
        let verified = try NLEMedia.fingerprint(output)
        var media = try await NLEImport.scan(output)
        guard CacheStamp(source) == stamp, media.fingerprint == verified,
              try NLEMedia.fingerprint(source) == fingerprint else { throw RepairExport.Failure.changed }
        media.recoveredFrom = fingerprint
        return media
    }
}

struct SequenceRescueView: View {
    let url: URL
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var summary: RepairSummary?
    @State private var issue: String?
    @State private var task: Task<Void, Never>?
    @State private var interval: Range<Double>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recover Video").font(.title2.bold())
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            if let summary {
                Text("\(summary.recoveredFrames) of \(summary.originalFrames) frames recoverable")
                Text(summary.description)
                List {
                    Section("Choose what to add") {
                        Button { interval = nil } label: {
                            Label("Entire repaired copy", systemImage: interval == nil ? "checkmark.circle.fill" : "circle")
                        }
                        ForEach(summary.recoveredRanges, id: \.self) { span in
                            Button { interval = span } label: {
                                Label(String(format: "Recovered   %.3f – %.3f s", span.lowerBound, span.upperBound),
                                      systemImage: span == interval ? "checkmark.circle.fill" : "circle")
                            }
                        }
                    }
                    Section("Gaps in the original") {
                        ForEach(summary.videoGaps.indices, id: \.self) { i in
                            let gap = summary.videoGaps[i]
                            Text(String(format: "Picture   %.3f – %.3f s", gap.lowerBound, gap.upperBound))
                        }
                        ForEach(summary.audioGaps.indices, id: \.self) { i in
                            let gap = summary.audioGaps[i]
                            Text(String(format: "Audio   %.3f – %.3f s", gap.lowerBound, gap.upperBound))
                        }
                    }
                }.disabled(task != nil)
                Text("Save a verified copy, then add the chosen range to the timeline. The original stays in place.").font(.caption)
                if task == nil {
                    Button("Save Copy and Add to Edit…") { save(summary) }.disabled(model.busy != nil)
                } else { ProgressView("Repairing and verifying…") }
            } else if issue == nil { ProgressView("Checking the original…") }
            if let issue { Text(issue).foregroundStyle(.orange) }
            Spacer()
            Button(task == nil ? "Close" : "Cancel") { task?.cancel(); dismiss() }
        }
        .padding(20).frame(width: 540, height: 500)
        .task {
            do { summary = try await RepairExport.analyze(url) }
            catch { issue = error.localizedDescription }
        }.onDisappear { task?.cancel() }
    }

    private func save(_ summary: RepairSummary) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = summary.suggestedFilename
        guard panel.runModal() == .OK, let url = panel.url else { return }
        issue = nil
        task = Task {
            defer { task = nil }
            do {
                let source = try await summary.recover(to: url)
                try Task.checkCancellation()
                try model.appendRecovered(source, range: interval, audio: summary.hasAudio)
                dismiss()
            } catch is CancellationError {} catch {
                issue = error.localizedDescription
            }
        }
    }
}

extension SequenceEditor {
    func appendRecovered(_ source: NLESource, range: Range<Double>?, audio: Bool) throws {
        var doc = project
        var seq = sequence
        let start = range.map { SequenceImport.ticks($0.lowerBound) } ?? 0
        let end = min(source.duration, range.map { SequenceImport.ticks($0.upperBound) } ?? source.duration)
        guard source.recoveredFrom != nil, start < end else { throw NLEProject.Failure.invalidEdit }
        let (v,a) = try routing.resolve(in: seq, video: true, audio: audio)
        let t = [v,a].compactMap { $0 }.flatMap { seq.tracks[$0].clips }.map(\.end).max() ?? 0
        var clip = NLEClip(sourceID: source.id, start: t, sourceIn: start, sourceOut: end,
                           linkID: v != nil && a != nil ? UUID() : nil)
        clip.name = "Recovered"
        if let v { seq.tracks[v].clips.append(clip) }
        if let a { clip.id = UUID(); seq.tracks[a].clips.append(clip) }
        doc.sources.append(source)
        doc.sequences[sequenceIndex] = seq
        try commit(doc)
    }
}
