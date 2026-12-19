// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import AppKit

@main @MainActor enum ProjectIsolation {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func wait(_ why: String, _ ok: () -> Bool) async throws {
        for _ in 0..<500 {
            if ok() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message: why)
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else { exit(2) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let video = folder.appendingPathComponent("media/interrupted.mp4")
        let repaired = folder.appendingPathComponent("checked.mp4")
        let report = try await RepairExport.analyze(video)
        try check(!report.videoGaps.isEmpty && !report.audioGaps.isEmpty, "missing gaps")
        let copy = try await report.recover(to: repaired)
        let original = try NLEMedia.fingerprint(video)
        try check(copy.recoveredFrom == original, "source link")
        let parts = report.recoveredRanges
        try check(parts.count >= 2 && parts.allSatisfy { span in !report.damage.contains {
            $0.lowerBound < span.upperBound && $0.upperBound > span.lowerBound
        } }, "unsafe recovery interval")
        print("PASS verified picture and audio recovery", parts)
        let editor = ClipEditor()
        let store = editor.sequenceStore
        let seq = NLESequence(name: "Scene", settings: NLESettings(width: 320, height: 180), tracks: [
            NLETrack(name: "V1", kind: .video), NLETrack(name: "A1", kind: .audio)])
        let project = NLEProject(sources: [], sequences: [seq], activeSequenceID: seq.id)
        let a = try SequenceEditor(project, store: store)
        editor.activateProject(a)
        try a.appendRecovered(copy, range: parts.last, audio: report.hasAudio)
        try await wait("recovered frame") { a.player.frame != nil }
        a.player.seek(NLETime.scale / 2)
        let first = a.project, at = a.player.position
        try check(first.sequences[0].tracks.allSatisfy { $0.clips.count == 1 }, "linked recovery")
        let layout = first.blankLayout()
        try check(layout.id != first.id && layout.sources.isEmpty && layout.sequences[0].duration == 0 &&
                  layout.sequences[0].settings == seq.settings && layout.sequences[0].tracks.map(\.kind) == seq.tracks.map(\.kind), "template")
        let file = folder.appendingPathComponent("layout.vnedit")
        _ = try store.save(layout, to: file)
        try check(try store.open(file).project == layout, "template roundtrip")
        let b = try SequenceEditor(layout, store: store)
        editor.activateProject(b)
        let job = try NLEExportJob(project: a.project, sequenceID: a.sequence.id, to: folder.appendingPathComponent("snapshot.mov"))
        try await job.start()
        b.update { p, index in
            var extra = NLESequence(name: "Alternate", tracks: p.sequences[index].tracks.map { NLETrack(name: $0.name, kind: $0.kind) })
            extra.settings = p.sequences[index].settings
            p.sequences.append(extra)
            p.activeSequenceID = extra.id
        }
        try check(b.sequence.name == "Alternate" && a.project == first, "tab change")
        b.undo(redo: false)
        try check(b.project == layout && a.project == first, "cross-project undo")
        b.undo(redo: true)
        try check(b.sequence.name == "Alternate", "redo")
        editor.activateProject(a)
        try check(a.player.position == at && editor.otherProjects.first === b && editor.projects.count == 2, "tab position")
        _ = try await job.wait()
        try await Task.sleep(for: .milliseconds(500))
        let drafts = try store.drafts().map { try store.open($0).project }
        try check(drafts.contains { $0.id == a.project.id && $0.sources.first?.recoveredFrom == original } &&
            drafts.contains { $0.id == b.project.id && $0.activeSequenceID == b.project.activeSequenceID }, "draft separation")
        print("PASS template, independent history, active sequence, position, drafts, repair fingerprint and export")
        editor.shutdown()
        if CommandLine.arguments.count > 1 {
            let other = ClipEditor()
            other.loadProject(URL(fileURLWithPath: CommandLine.arguments[1]))
            try await wait("open portable") { other.busy == nil }
            guard let restored = other.sequenceEditor else { throw Failure(message: other.error ?? "no portable editor") }
            try await wait("portable frame") { restored.player.frame != nil }
            try check(restored.document == nil && restored.dirty && restored.project.sources.first?.recoveredFrom != nil, "portable origin")
            print("PASS open portable project in editor and decode the picture without the original")
            other.shutdown()
        }
    }
}
