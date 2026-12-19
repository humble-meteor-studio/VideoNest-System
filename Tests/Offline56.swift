// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
@testable import PlayerCore

@main @MainActor enum Offline56 {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func wait(_ why: String, until test: () -> Bool) async throws {
        for _ in 0..<500 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message: why)
    }
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try await run(); print("Offline56 PASS") }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-off56."),
              ReviewStore.storageDirectory.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
            print("Isolated profile required", root.path, ReviewStore.storageDirectory.path)
            exit(2)
        }
        let first = try await NLEImport.scan(root.appending(path: "clip25.mov"))
        let original = try await NLEImport.scan(root.appending(path: "clip30.mov"))
        var absent = original
        absent.url = root.appending(path: "missing.mov")
        let s = NLETime.scale
        func pair() -> [NLEClip] {
            [NLEClip(sourceID: first.id, start: 0, sourceIn: 0, sourceOut: s),
             NLEClip(sourceID: absent.id, start: s, sourceIn: 0, sourceOut: s)]
        }
        let seq = NLESequence(name: "Assembly", settings: .init(width: 384, height: 192), tracks: [
            .init(name: "V1", kind: .video, clips: pair()), .init(name: "A1", kind: .audio, clips: pair())])
        var project = NLEProject(sources: [first, absent], sequences: [seq], activeSequenceID: seq.id)
        project.playhead = s / 2
        let store = NLEDocumentStore(directory: root)
        let model = try SequenceEditor(project, store: store, pristine: true)
        defer { model.shutdown(discard: true) }
        try check(model.player.position == s / 2 && !model.canReviewExport, "verification lost playhead")
        try await wait("initial check") { !model.checkingMedia && model.player.frameTick == s / 2 }
        try check(!model.ready && model.canReviewExport && model.canPreview, "wrong permissions")
        try check(model.offline == [absent.id] && model.missingSource(at: s - 1) == nil, "offline set")
        try check(model.missingSource(at: s) == absent && model.player.frame != nil, "bad placeholder boundary")
        try check(model.displayRange(seq.tracks[0].clips[1], compact: true).contains("#2"), "compact clip number")
        model.player.muted = true
        model.player.play(ranges: [(3 * s / 4)..<(5 * s / 4)])
        try await wait("play through offline boundary") { !model.player.playing }
        try check(model.player.position >= s && model.player.error == nil, "preview stopped on missing source")
        model.player.seek(s)
        try await wait("offline frame") { model.player.frameTick == s }
        try check(model.player.error == nil, "offline frame threw")
        let audio = try NLEAudioMixer(project: project, sequence: seq, range: s..<(2 * s), live: true, previewOffline: [absent.id])
        try check(try await audio.nextBuffer() != nil, "missing preview silence")
        try check((try? NLEAudioMixer(project: project, sequence: seq, previewOffline: [absent.id])) == nil, "offline audio allowed for render")
        model.reviewExport()
        try check(model.exportOptions, "cannot review valid range")
        model.exportOptions = false
        print("PASS offline preview, audio silence, cursor and review access")
        func plan(_ mode: NLEExportOptions.Mode, _ rate: Double, _ end: Int64) -> SequenceDeliveryPlan {
            .init(sequence: seq, sources: project.sources, offline: model.offline, scope: end == 2 * s ? .whole : .marked,
                  intervals: [("Part", 0..<end)], template: "{name}", settings: seq.settings,
                  mbps: rate, mode: mode, smart: .init())
        }
        for mode: NLEExportOptions.Mode in [.mp4, .render, .hevc] {
            try check(plan(mode, 0, s).issue != nil && plan(mode, 8, s).issue == nil, "visible bitrate validation")
        }
        for mode: NLEExportOptions.Mode in [.audio, .proRes, .proResHQ] {
            try check(plan(mode, 0, s).issue == nil && plan(mode, .nan, s).options.bitrate == 8_000_000, "hidden bitrate")
        }
        for mode: NLEExportOptions.Mode in [.copy, .remix] {
            let copy = SequenceDeliveryPlan(sequence: seq, sources: project.sources, offline: [absent.id],
                                            scope: .marked, intervals: [("Copy", 0..<s)], template: "{name}",
                                            settings: seq.settings, mbps: 0, mode: mode,
                                            smart: .init(copyVideo: true, passthrough: true))
            try check(copy.issue == nil && copy.options.bitrate == 8_000_000, "hidden stream-copy bitrate")
        }
        try check(plan(.render, 8, 2 * s).issue != nil && plan(.render, 8, s + 1).issue != nil, "offline overlap")
        try check(plan(.render, 8, 2 * s).blockedSource?.id == absent.id, "wrong relink target")
        for index in seq.tracks.indices {
            var blended = seq
            if index == 0 {
                blended.tracks[index].clips[1].transition = NLETransition(kind: .dissolve, duration: s / 4)
            } else {
                blended.tracks[index].clips[1].audioCrossfade = s / 4
            }
            func tail(at start: Int64) -> SequenceDeliveryPlan {
                .init(sequence: blended, sources: project.sources, offline: [first.id], scope: .marked,
                      intervals: [("Tail", start..<(2 * s))], template: "{name}", settings: seq.settings,
                      mbps: 8, mode: .render, smart: .init())
            }
            try check(tail(at: s).blockedSource?.id == first.id && tail(at: s + s / 4).issue == nil,
                      "transition or audio tail dependency")
        }
        let url = root.appending(path: "range.mov")
        let job = try plan(.render, 8, s).job(project: project, sequenceIndex: 0, to: url)
        try await job.start()
        _ = try await job.wait()
        let rendered = try await NLEImport.scan(url)
        try check(abs(rendered.duration - s) < s / 20, "bad range duration")
        print("PASS hidden bitrate, offline boundary, real export")
        var pending = NLEAudioSettings()
        pending.pan = 0.25
        model.audioDrafts.set(pending, for: seq.tracks[1].clips[0], in: seq.id)
        try check(model.audioSaveNote != nil && !model.dirty, "unapplied changes hidden or committed")
        try check(model.applyAudio(model.audioDrafts.targets) && model.audioSaveNote == nil && model.dirty, "applying audio")
        model.append([original.url], replacing: absent)
        try await wait("relink") { model.busy == nil && !model.checkingMedia && model.player.frameTick == s }
        try check(model.ready && model.missingSource(at: s) == nil && model.player.position == s, "relink lost position")
        try check(plan(.render, 8, 2 * s).issue == nil, "full export not restored")
        try await wait("relink draft") { !model.draftPending && model.draftRevision != nil }
        guard let revision = model.draftRevision else { throw Failure(message: "missing draft") }
        let restored = try store.inspect(revision.url).project
        try check(restored.playhead == s && restored.sources[1].url == original.url, "incorrect draft after relink")
        try check(restored.sequences[0].tracks[1].clips[0].audio == pending, "applied audio lost in draft")
        print("PASS pending audio, apply, verified relink, recovered cursor and audio")
    }
}
