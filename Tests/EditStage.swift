// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

@main @MainActor enum EditStage {
    struct Failure: Error { let message: String }
    static func require(_ value: Bool, _ why: String) throws {
        if !value { throw Failure(message: why) }
    }
    static func wait(_ why: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<600 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(message: why)
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let url = dir.appendingPathComponent("source.mp4")
        let editor = ClipEditor()
        editor.player.isMuted = true
        editor.load(url, at: 1)
        try await wait("load") { editor.busy == nil }
        try require(editor.timeline != nil, editor.error ?? "no clip")
        let store = editor.sequenceStore
        editor.multitrack()
        try await wait("multitrack") { editor.busy == nil }
        guard let session = editor.sequenceEditor else { throw Failure(message: editor.error ?? "not loaded") }
        session.player.muted = true
        try await wait("first multitrack picture") { session.player.frame != nil }
        let host = NSHostingView(rootView: ClipEditorView(editor: editor, close: { _ in }))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 720)
        host.layoutSubtreeIfNeeded()
        let original = session.project
        let first = session.sequence.tracks[0].clips[0]
        session.selection = [first.id]
        session.mode = .quick
        session.player.seek(NLETime.scale)
        session.mode = .trim
        session.mode = .precision
        session.apply(.split(first.id, at: NLETime.scale))
        try require(session.sequence.tracks[0].clips.count == 2, "split")
        session.undo(redo: false)
        try require(session.project == original, "undo failed")
        session.undo(redo: true)
        try require(session.sequence.tracks[2].clips.count == 2, "linked audio")
        session.selection = Set(session.sequence.tracks[0].clips.map(\.id))
        session.command("duplicate")
        try require(session.sequence.tracks[0].clips.count == 4 && session.sequence.tracks[2].clips.count == 4, "duplicate")
        session.undo(redo: false)
        try await Task.sleep(for: .milliseconds(550))
        let drafts = try store.drafts()
        try require(!drafts.isEmpty, "no recovery file")
        let recovered = try store.open(drafts[0])
        try require(recovered.project.sequences == session.project.sequences, "draft mismatch")
        let path = dir.appendingPathComponent("sample.vnedit")
        let saved = try store.save(session.project, to: path)
        editor.shutdown()
        let second = ClipEditor()
        second.loadProject(path)
        try await wait("open project") { second.busy == nil }
        guard let restored = second.sequenceEditor else { throw Failure(message: second.error ?? "no project") }
        try await wait("reopened image") { restored.player.frame != nil }
        try require(restored.project == saved.project, "reopen mismatch")
        let moved = dir.appendingPathComponent("moved.mp4")
        let source = restored.project.sources[0]
        try FileManager.default.copyItem(at: url, to: moved)
        let correct = try await NLEMedia.relink(source, to: moved)
        try require(correct.id == source.id && correct.url == moved, "relink")
        var data = try Data(contentsOf: moved)
        data[data.count/2] ^= 1
        try data.write(to: moved)
        do {
            _ = try await NLEMedia.relink(source, to: moved)
            throw Failure(message: "accepted altered same-size replacement")
        } catch NLEImport.Failure.changed {}
        try await checkAssembly(restored, folder: dir, store: store)
        second.shutdown()
        print("PASS multitrack workspace, linked edits and history, draft, reopen and safe relink")
    }

    static func checkAssembly(_ model: SequenceEditor, folder: URL, store: NLEDocumentStore) async throws {
        let unit = NLETime.scale
        let clip = model.sequence.tracks[0].clips[0]
        guard let source = model.project.sources.first(where: { $0.id == clip.sourceID }) else {
            throw Failure(message: "missing source")
        }
        model.player.seek(unit)
        let position = model.player.position
        model.loadViewer(source.url)
        try await wait("Source viewer") { model.viewer.ready }
        model.viewer.seek(unit)
        model.viewer.setMark(start: true, step: model.tick)
        model.viewer.seek(2 * unit - model.tick)
        model.viewer.setMark(start: false, step: model.tick)
        try require(model.player.position == position, "source moved program monitor")
        let old = model.project
        model.copySequence()
        try require(model.project.sequences.count == 2 && model.sequence.id != old.sequences[0].id &&
                    model.sequence.tracks.first?.clips.first?.id != clip.id, "copy identities")
        model.undo(redo: false)
        try require(model.project == old, "undo duplicate")
        model.undo(redo: true)
        let active = model.sequence.id
        model.update { doc, i in
            doc.sequences[i].name = "Layered"
            doc.sequences[i].addTrack(.video)
            doc.sequences[i].tracks[1].name = "Inset"
        }
        // An audio-only import defaults to A1 even when V2 is the picture target.
        // Explicitly route this fixture's independent music to A2.
        guard let musicTarget = model.sequence.trackIndex(kind: .audio, layer: 2) else {
            throw Failure(message: "missing A2")
        }
        model.targetLayer = 2
        model.routing.audio = .track(model.sequence.tracks[musicTarget].id)
        model.append([folder.appendingPathComponent("overlay.png"), folder.appendingPathComponent("music.wav")])
        try await wait("still and audio") { model.busy == nil }
        guard let v2 = model.sequence.trackIndex(kind: .video, layer: 2),
              let a2 = model.sequence.trackIndex(kind: .audio, layer: 2),
              let v3 = model.sequence.trackIndex(kind: .video, layer: 3),
              let image = model.sequence.tracks[v2].clips.first,
              model.sequence.tracks[a2].clips.first?.start == 0 else {
            throw Failure(message: model.message ?? "missing independent media")
        }
        model.update { doc, i in
            doc.sequences[i].tracks[v2].clips[0].scale = 0.5
            var layer = image
            layer.id = UUID()
            layer.opacity = 0.5
            doc.sequences[i].tracks[v3].clips = [layer]
        }
        model.player.seek(0)
        model.selection = [model.sequence.tracks[0].clips[0].id]
        let beforeFreeze = model.project
        try model.freezeFrame(seconds: 1.5)
        try require(model.sequence.tracks.last?.clips.first?.frozenAt != nil, "missing freeze")
        model.undo(redo: false)
        try require(model.project == beforeFreeze, "freeze changed existing tracks")
        model.selection = [image.id]
        model.arrange(panel: nil, inset: true)
        model.update { doc, i in
            doc.sequences[i].settings.background = NLEBackground(red: 0.15, green: 0.35, blue: 0.45)
            doc.sequences[i].tracks[v2].clips[0].transform?.rotation = 27.125
            doc.sequences[i].tracks[a2].clips[0].audio = NLEAudioSettings(role: .music, fadeIn: unit / 4, lowDB: 3)
            try doc.sequences[i].changeTrack(doc.sequences[i].tracks[a2].id, .pan(-0.2))
        }
        try require(model.sequence.tracks[v2].clips[0].transform?.rotation == 27.125, "missing transform")
        let saved = try store.save(model.project, to: folder.appendingPathComponent("layers.vnedit"))
        let result = try store.open(saved.revision.url).project
        try require(result == model.project && result.activeSequenceID == active, "layered save")
        try require(model.sequence.tracks[a2].pan == -0.2, "stereo balance lost")
        model.player.muted = true
        model.player.seek(0)
        model.player.play()
        try await wait("stereo meters") { (model.player.channelPeaks.max() ?? 0) > 0.001 }
        model.player.pause()
        print("PASS processed audio meters during muted preview")
        try await NLEWriter.write(result, sequenceID: active, to: folder.appendingPathComponent("layers.mov"))
        print("PASS dual viewer, source boundaries, duplicate sequence undo/redo, 3 video and 2 audio tracks after reload")
        let cut = NLEClip(sourceID: source.id, start: 0, sourceIn: unit, sourceOut: 2 * unit)
        let next = NLEClip(sourceID: source.id, start: unit, sourceIn: 2 * unit, sourceOut: 3 * unit)
        var animated = cut
        animated.keyframes = [NLEKeyframe(property: .x, source: unit, value: 0, smooth: true),
                              NLEKeyframe(property: .x, source: 2 * unit, value: 128),
                              NLEKeyframe(property: .opacity, source: unit, value: 0),
                              NLEKeyframe(property: .opacity, source: 2 * unit, value: 1)]
        let quarter = animated.animated(at: unit / 4)
        try require(quarter.x == 20 && quarter.opacity == 0.25, "ease or linear")
        let animatedTrack = NLETrack(name: "Movement", kind: .video, clips: [animated])
        let testSeq = NLESequence(name: "Keys", tracks: [animatedTrack])
        var history = try NLEHistory(project: NLEProject(sources: [source], sequences: [testSeq]))
        try history.apply(.split(animated.id, at: unit / 2))
        let right = history.project.sequences[0].tracks[0].clips[1]
        try require(right.animated(at: unit / 2).x == 64, "curve discontinuity")
        try history.apply(.move(right.id, to: unit * 2))
        try history.apply(.retime(right.id, duration: unit))
        try history.apply(.trim(right.id, from: unit * 2 + unit / 2, to: unit * 3))
        let trimmed = history.project.sequences[0].tracks[0].clips[1]
        try require(trimmed.animated(at: trimmed.start).x == 108, "retime/trim changed curve")
        print("PASS motion curves, split, move, retime and trim")
        for backwards in [true, false] {
            var variant = animated
            variant.reverse = backwards
            variant.ramp = 0.75
            let a = try variant.speedSlice(0, unit/2)
            let b = try variant.speedSlice(unit/2, unit)
            for frame in 0..<25 {
                let t = Int64(frame) * unit / 25
                let originalTick = variant.sourceTime(at: t)!
                let sliceTick = (t < unit/2 ? a : b).sourceTime(at: t)!
                try require(abs(originalTick - sliceTick) <= 1, "speed slice drift")
                let k = NLEKeyframe(property: .x, source: originalTick, value: 0)
                try require(abs((variant.sequenceTime(for: k) ?? -100) - t) <= 4, "inverse ramp")
            }
        }
        print("PASS forward and reversed speed curve slices, keyframe positions")
        let seq = NLESequence(name: "Cuts", tracks: [NLETrack(name: "V", kind: .video, clips: [cut, next])])
        let edl = try SequenceEDL.render(model.project, sequence: seq)
        try Data(edl.utf8).write(to: folder.appendingPathComponent("cuts.edl"), options: .withoutOverwriting)
        do {
            _ = try SequenceEDL.render(model.project, sequence: model.sequence)
            throw Failure(message: "multi-layer EDL accepted")
        } catch is SequenceImport.Issue {}
    }
}
