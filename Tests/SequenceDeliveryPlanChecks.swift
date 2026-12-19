// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Exercise the sheet's plan against real frozen jobs without running the writer.
@main enum SequenceDeliveryPlanChecks {
    struct Failure: Error { let why: String }

    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-delivery.") else { exit(2) }
        let second = NLETime.scale
        func source(_ name: String) throws -> NLESource {
            let url = root.appendingPathComponent(name)
            try Data(name.utf8).write(to: url, options: .withoutOverwriting)
            return NLESource(url: url, duration: 6 * second, fingerprint: try NLEMedia.fingerprint(url))
        }
        let a = try source("lake.mov"), b = try source("boat.mov")
        let first = NLEClip(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: 2 * second)
        var next = NLEClip(sourceID: b.id, start: 2 * second, sourceIn: 0, sourceOut: 4 * second)
        next.transition = NLETransition(kind: .dissolve, duration: second)
        let sound = NLEClip(sourceID: b.id, start: 0, sourceIn: 0, sourceOut: 6 * second)
        let seq = NLESequence(name: "Assembly", tracks: [
            .init(name: "V1", kind: .video, clips: [first, next]),
            .init(name: "A1", kind: .audio, clips: [sound])
        ])
        let project = NLEProject(sources: [a, b], sequences: [seq])
        let spans: [SequenceDeliveryPlan.Interval] = [
            ("Å", 0..<second), ("A\u{30a}", 2 * second..<3 * second), ("Evening", 4 * second..<6 * second)
        ]
        let all: [SequenceDeliveryPlan.Interval] = [(seq.name, 0..<seq.duration)]
        func plan(_ scope: SequenceDeliveryPlan.Scope, _ intervals: [SequenceDeliveryPlan.Interval],
                  _ mode: NLEExportOptions.Mode = .mp4, template: String = "{name}-{n}",
                  missing: Set<UUID> = [], sequence: NLESequence? = nil,
                  sources: [NLESource]? = nil) -> SequenceDeliveryPlan {
            SequenceDeliveryPlan(sequence: sequence ?? seq, sources: sources ?? project.sources,
                                 offline: missing, scope: scope, intervals: intervals, template: template,
                                 settings: seq.settings, mbps: 8, mode: mode, smart: .init())
        }
        let entire = plan(.whole, all)
        let job = try entire.job(project: project, sequenceIndex: 0, to: root.appendingPathComponent("film.mp4"))
        guard entire.fileCount == 1, job.parts.count == 1, job.parts[0].range == all[0].1,
              entire.totalSeconds == 6, entire.audio.contains("AAC"), job.options.mode == .mp4
        else { throw Failure(why: "Whole movie") }

        let split = plan(.split, spans)
        let batch = try split.job(project: project, sequenceIndex: 0, to: root)
        guard split.fileCount == 3, split.totalSeconds == 4, batch.options.ranges.isEmpty,
              batch.parts.map(\.range) == spans.map(\.1),
              batch.destinations.map(\.lastPathComponent) == split.files.map(\.0),
              batch.parts[1].sources.map(\.id) == [a.id, b.id], batch.parts[2].sources.map(\.id) == [b.id]
        else { throw Failure(why: "Separate files, including blend tail") }
        let join = plan(.join, spans, .audio)
        let combined = try join.job(project: project, sequenceIndex: 0, to: root.appendingPathComponent("mix.mov"))
        guard join.fileCount == 1, combined.parts.count == 1, join.totalSeconds == 4, join.audio.contains("PCM"),
              combined.options.ranges == spans.map(\.1), combined.options.mode == .audio
        else { throw Failure(why: "Joined ranges") }
        print("PASS whole MP4, three separate ranges, joined PCM, names and durations match frozen jobs")

        var silent = seq
        silent.tracks.removeLast()
        var unknown = a
        unknown.fingerprint = nil
        let duplicate = plan(.split, spans, template: "{name}")
        do {
            _ = try duplicate.job(project: project, sequenceIndex: 0, to: root)
            throw Failure(why: "Queued conflicting template")
        } catch NLEExportJob.Failure.state {}
        do {
            _ = try NLEExportJob(project: project, sequenceID: seq.id, to: root, separate: true,
                                 options: duplicate.options, files: duplicate.files)
            throw Failure(why: "Frozen job accepted duplicate names")
        } catch NLEExportJob.Failure.destination {}
        guard duplicate.canPreview, duplicate.issue?.contains("Duplicate") == true,
              plan(.split, spans, template: String(repeating: "A", count: 160) + "{n}").issue != nil,
              plan(.whole, all, sequence: silent).audio == "No audio track",
              plan(.whole, all, .audio, sequence: silent).issue != nil,
              plan(.selected, []).issue != nil, plan(.split, []).fileCount == 0,
              plan(.whole, all, .copy).issue != nil, plan(.join, spans, .remix).issue != nil,
              plan(.marked, [spans[1]], missing: [a.id]).issue?.contains("lake.mov") == true,
              plan(.marked, [spans[2]], missing: [a.id]).issue == nil,
              plan(.whole, all, sources: [unknown, b]).issue != nil
        else { throw Failure(why: "Invalid or unknown options") }
        print("PASS canonical and truncated duplicates, missing audio, empty scope, unverified originals and blend edges")

        let conflict = batch.destinations[0]
        try Data("existing".utf8).write(to: conflict, options: .withoutOverwriting)
        do {
            _ = try split.job(project: project, sequenceIndex: 0, to: root)
            throw Failure(why: "Accepted occupied name")
        } catch NLEExportJob.Failure.destination {}
        try Data("changed".utf8).write(to: a.url)
        do {
            try await job.verify(job.parts[0])
            throw Failure(why: "Stale source verification")
        } catch is NLEExportJob.Failure {}
        guard try Data(contentsOf: conflict) == Data("existing".utf8) else { throw Failure(why: "Overwrite") }
        print("PASS destination and late original checks remain authoritative")
    }
}
