// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
@testable import PlayerCore

@main @MainActor enum FilmCheck {
    struct Issue: Error { let message: String }
    static let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static let unit = NLETime.scale, step = NLETime.scale / 25
    static func url(_ name: String) -> URL { dir.appendingPathComponent(name) }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Issue(message: why) }
    }
    static func wait(_ reason: String, _ ok: () -> Bool) async throws {
        for _ in 0..<400 {
            if ok() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Issue(message: "Timeout: " + reason)
    }
    static func runJob(_ job: NLEExportJob) async throws {
        try await job.start()
        _ = try await job.wait()
    }
    static func export(_ project: NLEProject, to name: String) async throws {
        let job = try NLEExportJob(project: project, sequenceID: project.sequences[0].id,
                                   to: url(name), options: .init(mode: .mp4))
        try await runJob(job)
    }
    static func run() async throws {
        let store = NLEDocumentStore(directory: url("profile"))
        let a = url("A/Lake.mov"), b = url("B/Lake.mov"), c = url("C/Pier.mov")
        var shelf = SceneCollection()
        try shelf.add(url: a, start: 0, end: 2, name: "A")
        try shelf.add(url: b, start: 1, end: 3, name: "B")
        let cc = try shelf.add(url: c, start: 2, end: 4, name: "C")
        try shelf.move(cc, to: 1)
        try shelf.save(directory: url("profile"))
        shelf = try SceneCollection.load(directory: url("profile"))
        let cuts = try await shelf.makeProject()
        let picture = cuts.sequences[0].tracks[0].clips
        try check(picture.map(\.name) == ["A","C","B"] && picture.map(\.start) == [0,2*unit,4*unit],
                  "A–C–B order and timing")
        try check(cuts.sequences[0].duration == 6*unit, "selection duration")
        try await export(cuts, to: "scenes.mp4")
        let moved = url("C/Disconnected.mov")
        try FileManager.default.moveItem(at: c, to: moved)
        do {
            _ = try await shelf.makeProject()
            throw Issue(message: "Missing scene accepted")
        } catch SceneCollection.Failure.changed { }
        try FileManager.default.moveItem(at: moved, to: c)
        print("PASS scenes, order A–C–B, three folders, saved and reopened, disconnected source blocked")
        let main = try await NLEImport.scan(a)
        let old = try await NLEImport.scan(b)
        let alt = try await NLEImport.scan(c)
        let music = try await NLEImport.scan(url("music.wav"))
        let air = try await NLEImport.scan(url("air.wav"))
        var overlay = NLEClip(sourceID: old.id, start: 8*unit, sourceIn: unit, sourceOut: 5*unit)
        overlay.name = "Lake"
        func full(_ source: NLESource, _ name: String, _ volume: Double = 1) -> NLEClip {
            var clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 30*unit, gain: volume)
            clip.name = name
            return clip
        }
        var song = full(music, "Dusk", 0.6)
        song.audio = NLEAudioSettings(role: .music)
        var voice = full(main, "Interview")
        voice.audio = NLEAudioSettings(role: .voice)
        let seq = NLESequence(name: "Northern Waters", settings: .init(width: 480, height: 270), tracks: [
            .init(name: "Main", kind: .video, clips: [full(main,"Interview")]),
            .init(name: "Cutaways", kind: .video, clips: [overlay]),
            .init(name: "Dialogue", kind: .audio, clips: [voice]),
            .init(name: "Music", kind: .audio, clips: [song], locked: true),
            .init(name: "Ambience", kind: .audio, clips: [full(air,"Waves",0.35)])
        ])
        let project = NLEProject(sources: [main,old,alt,music,air], sequences: [seq],
                                 activeSequenceID: seq.id, playhead: 9*unit)
        let file = try store.save(project, to: url("Start.vnedit"))
        try await export(project, to: "original.mp4")
        print("PASS 30 s 25 fps reference movie, two picture tracks, three audio tracks")
        #if !BASELINE
        let model = try SequenceEditor(project, file: file, store: store)
        model.player.muted = true
        defer { model.shutdown(discard: true) }
        try await wait("initial picture") { model.player.frame != nil }
        model.selection = [overlay.id]
        try check(model.cutIndex.times == [8*unit,12*unit], "wrong cut index")
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: 0, windowNumber: 0, context: nil,
                                               characters: "", charactersIgnoringModifiers: "",
                                               isARepeat: false, keyCode: code), model.handle(event)
            else { throw Issue(message: "unhandled shortcut") }
        }
        try key(124, .option)
        try check(model.player.position == 12*unit, "next cut")
        model.focusCut(incoming: true)
        try check(model.mode == .precision, "trim inside gap")
        model.focusCut(incoming: false)
        try check(model.mode == .trim && model.enterTrimAtEnd && model.selection == [overlay.id], "trim end")
        try key(53)
        model.goToCut(forward: true)
        try check(model.player.position == 12*unit, "unexpected wrap")
        try key(123, .option)
        try check(model.player.position == 8*unit, "previous cut")
        model.focusCut(incoming: true)
        try check(model.mode == .trim && !model.enterTrimAtEnd && model.selection == [overlay.id], "trim start")
        try key(53)
        model.player.seek(9*unit)
        model.matchFrame()
        try await wait("match") { model.viewer.ready || model.viewer.error != nil }
        try check(model.viewer.source?.id == old.id && model.viewer.position == 2*unit &&
                  model.viewer.ready, model.viewer.error ?? "wrong source frame")
        try key(124, .option)
        try check(model.player.position == 12*unit && model.viewer.shot?.playhead == 9*unit, "saved anchor")
        try key(53)
        try check(!model.dual && model.player.position == 9*unit && model.project == project, "return")
        model.matchFrame()
        try key(124, .option)
        model.focusCut(incoming: false)
        try check(model.mode == .trim && model.viewer.shot == nil, "stale match during trim")
        try key(53)
        try check(model.mode == .precision && model.player.position == 12*unit, "Escape did not leave trim")
        model.player.seek(9*unit)
        model.tryAnotherShot()
        model.chooseShot(alt)
        try await wait("alternative") { model.viewer.ready && model.viewer.source?.id == alt.id }
        model.viewer.seek(unit)
        model.viewer.setMark(start: true, step: step)
        model.viewer.seek(unit + 98*step)
        model.viewer.setMark(start: false, step: step)
        try check(!model.canReplacePicture && model.project == project, "99-frame alternative")
        model.returnToSequence()
        try check(model.project == project, "cancel")
        model.tryAnotherShot()
        model.chooseShot(alt)
        try await wait("retry") { model.viewer.ready && model.viewer.source?.id == alt.id }
        model.viewer.seek(unit)
        model.viewer.setMark(start: true, step: step)
        try check(model.canReplacePicture, model.replacementIssue ?? "replace unavailable")
        model.replacePicture()
        try await wait("replace") { model.busy == nil }
        let changed = model.project
        let tracks = changed.sequences[0].tracks
        try check(tracks[0] == seq.tracks[0] && Array(tracks[2...]) == Array(seq.tracks[2...]),
                  "picture or sound changed outside V2")
        let result = tracks[1].clips[0]
        try check(result.sourceID == alt.id && result.id == overlay.id && result.start == 8*unit &&
            result.end == 12*unit && result.sourceIn == unit, model.message ?? "replacement identity/range")
        model.undo(redo: false)
        try check(model.project == project, "one undo")
        model.undo(redo: true)
        try check(model.project == changed && model.cutIndex.times == [8*unit,12*unit], "redo")
        try store.save(changed, to: url("Result.vnedit"))
        let reopened = try store.open(url("Result.vnedit")).project
        try check(reopened == changed, "reopen")
        try await export(reopened, to: "changed.mp4")
        let files = (0..<3).map { i -> (String,Range<Int64>) in
            let start = Int64(i)*10*unit
            return ("Part\(i).mp4",start..<(start+10*unit))
        }
        try await runJob(NLEExportJob(project: reopened, sequenceID: seq.id, to: url("split"),
                                      separate: true, options: .init(mode:.mp4), files: files))
        print("PASS Cut Review, Match Frame and return, 99 rejected, cancel, 100 frames replaced, one undo, redo, reopen, MP4 + 3 files")
        #endif
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }
}
