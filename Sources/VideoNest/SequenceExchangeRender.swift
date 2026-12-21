// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension SequenceExchange {
    /// Each replacement is a single lane and a single clip. Do not mix in other
    /// tracks, titles, bus processing or transitions shared with a neighbour.
    struct Segment: Sendable {
        let clip: NLEClip
        let kind: NLETrack.Kind
        let source: NLESource
        let name: String
        let settings: NLESettings

        var options: NLEExportOptions {
            .init(mode: kind == .audio ? .audio : settings.isHLG ? .hevc : .proRes)
        }

        func write(in folder: URL) async throws {
            var isolated = clip
            isolated.start = 0
            isolated.transition = nil
            isolated.audioCrossfade = nil
            isolated.linkID = nil
            isolated.splitLink = nil
            isolated.groupID = nil
            isolated.syncID = nil
            isolated.syncOffset = nil
            isolated.nestedSequence = nil
            isolated.nestedTrack = nil
            isolated.angleCut = nil
            let row = NLETrack(name: "Segment", kind: kind, clips: [isolated])
            let seq = NLESequence(name: "Transfer", settings: settings, tracks: [row])
            let snapshot = NLEProject(sources: [source], sequences: [seq])
            let url = folder.appendingPathComponent(name)
            let job = try NLEExportJob(project: snapshot, sequenceID: seq.id, to: url, options: options)
            try Task.checkCancellation()
            try await job.start()
            try await withTaskCancellationHandler {
                _ = try await job.wait()
            } onCancel: { Task { await job.cancel() } }
            // The writer verified the decoded samples. Also require this file to
            // pass our own relink checks before committing the transfer folder.
            let shell = NLESource(url: url, duration: clip.duration)
            _ = try await SequenceExchange.resolve(shell, at: url,
                tracks: [.init(name: "Segment", kind: kind, clips: [
                    NLEClip(sourceID: shell.id, start: 0, sourceIn: 0, sourceOut: clip.duration)])])
        }
    }

    /// Non-drop timecode at the sequence rate. Do not silently round a
    /// sample-accurate edge to the preceding video frame.
    static func interval(_ start: Int64, _ end: Int64, _ settings: NLESettings) -> String {
        guard let frame = settings.frameDuration else { return "Invalid rate" }
        let rate = Int64((Double(settings.fpsNumerator) / Double(settings.fpsDenominator)).rounded())
        guard rate > 0 else { return "Invalid rate" }
        func label(_ ticks: Int64) -> String {
            let count = ticks / frame, s = count / rate, remainder = ticks % frame
            let tc = String(format: "%02lld:%02lld:%02lld:%02lld", s/3600, s/60%60, s%60, count%rate)
            return remainder == 0 ? tc : tc + " +\(remainder)t"
        }
        return label(start) + " – " + label(end)
    }

    static func reasons(_ clip: NLEClip) -> [String] {
        var result = [String]()
        if clip.sourceOut - clip.sourceIn != clip.duration { result.append("retime / drift") }
        if clip.reverse == true { result.append("reverse") }
        if clip.frozenAt != nil { result.append("freeze") }
        if (clip.ramp ?? 0) != 0 { result.append("speed ramp") }
        if (clip.audioIndex ?? 0) != 0 { result.append("alternate audio") }
        if (clip.audio?.offset ?? 0) != 0 { result.append("audio offset") }
        return result
    }

    /// Only the final location appears in the cut list. All MOVs and the
    /// manifest remain private until the exclusive directory rename succeeds.
    @concurrent func exportRendered(_ project: NLEProject, sequenceID: UUID, to destination: URL,
                                    movie: Bool) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let folder = destination.standardizedFileURL
        let parent = folder.deletingLastPathComponent()
        guard folder.isFileURL, !fm.fileExists(atPath: folder.path),
              try parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true
        else { throw Issue("Choose a new transfer folder on a local disk.") }
        let output = try prepare(project, sequenceID: sequenceID, renderFolder: folder)
        guard !output.segments.isEmpty, let seq = project.sequences.first(where: { $0.id == sequenceID })
        else { throw Issue("No segments need rendering.") }
        let ids = Set(seq.tracks.flatMap(\.clips).map(\.sourceID))
        let inputs = project.sources.filter { ids.contains($0.id) }
        let reservation = UUID()
        NLEExportJob.reserve(inputs, owner: reservation)
        defer { NLEExportJob.reserve([], owner: reservation) }
        for source in inputs { try await NLEMedia.verify(source) }
        let staging = parent.appendingPathComponent(".\(UUID().uuidString).staging", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var committed = false
        defer { if !committed { try? fm.removeItem(at: staging) } }
        for segment in output.segments {
            try Task.checkCancellation()
            do { try await segment.write(in: staging) }
            catch is CancellationError { throw CancellationError() }
            catch { throw Issue("Could not render \(segment.name) · \(segment.source.url.lastPathComponent). \(error.localizedDescription)") }
        }
        if movie { try await NLEWriter.write(project, sequenceID: sequenceID, to: staging.appendingPathComponent("Reference.mov")) }
        let timeline = staging.appendingPathComponent("Timeline." + rawValue)
        try output.data.write(to: timeline, options: .withoutOverwriting)
        try Data(output.report.utf8).write(to: staging.appendingPathComponent("Transfer.txt"), options: .withoutOverwriting)
        let check = try await Self.load(timeline)
        guard check.count == seq.tracks.reduce(0, { $0 + $1.clips.count }), check.sequence.duration == seq.duration
        else { throw Issue("The exported timeline does not match the planned edits.") }
        for source in inputs { try await NLEMedia.verify(source) }
        try Task.checkCancellation()
        guard renamex_np(staging.path, folder.path, UInt32(RENAME_EXCL)) == 0 else {
            throw Issue("Could not save the transfer folder. Check the destination and choose an unused name.")
        }
        committed = true
    }
}
