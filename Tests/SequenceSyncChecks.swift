// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SequenceSyncChecks {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-sync.") else { exit(2) }
        let camera = try await NLEImport.scan(root.appendingPathComponent("camera.wav"))
        let tick = NLETime.scale / 48_000
        let photo = NLESource(url: root.appendingPathComponent("offline.mov"), duration: camera.duration)
        let link = UUID()
        let picture = NLEClip(sourceID: photo.id, start: 0, sourceIn: 0, sourceOut: camera.duration, linkID: link)
        let sound = NLEClip(sourceID: camera.id, start: 0, sourceIn: 0, sourceOut: camera.duration, linkID: link)
        let sequence = NLESequence(name: "Assembly", settings: .init(channels: 1), tracks: [
            .init(name: "V1", kind: .video, clips: [picture]),
            .init(name: "A1", kind: .audio, clips: [sound])
        ], marks: [.init(anchor: .clip(sound.id), start: 0, end: 100*tick, text: "Early")])
        let base = NLEProject(sources: [photo,camera], sequences: [sequence])
        func load(_ file: String) async throws -> SequenceSync.Input {
            try await .open(root.appendingPathComponent(file + ".wav"), project: base)
        }
        let padded = try await load("padded")
        let short = try await load("short")
        let quiet = try await load("quiet")
        func estimate(_ input: SequenceSync.Input) async throws -> Int64? {
            try await SequenceSyncSignal.estimate(reference: sound, original: camera,
                                                   external: input.clip, recording: input.source)?.offset
        }
        try check(try await estimate(padded) == -10591*tick, "earlier sync")
        try check(try await estimate(short) == 14583*tick, "later sync")
        try check(try await estimate(quiet) == nil, "silent material")
        let beat = (0..<96_000).map { Float(($0 % 12_000) < 70 ? 1 : 0) }
        try check(try SequenceSyncSignal.align(beat, beat) == nil, "ambiguous beat")
        print("PASS signed alignment at +14583 / -10591 samples, silence and ambiguity")
        let external = try SequenceSync.plan(base, sequenceID: sequence.id, input: padded, mode: .external,
                                             reference: picture.id, offset: -10591*tick, gain: 0.5)
        try check(external.headTrim == 10591*tick && external.clip.linkID == link &&
                  external.project.sequences[0].tracks.count == 3, "new linked track")
        let replacement = try SequenceSync.plan(base, sequenceID: sequence.id, input: padded, mode: .replace,
                                                reference: picture.id, offset: -10591*tick, gain: 1)
        func render(_ p: NLEProject, _ excerpt: Range<Int64>? = nil) async throws -> [Float] {
            let mixer = try NLEAudioMixer(project: p, sequence: p.sequences[0], range: excerpt)
            var pcm = [Float]()
            while let block = try await mixer.nextSamples() { pcm += block }
            return pcm
        }
        let original = try await render(base)
        let bytes = try JSONEncoder().encode(replacement.project)
        let reopened = try JSONDecoder().decode(NLEProject.self, from: bytes)
        try check(try await render(reopened) == original, "replacement drift")
        let range = 90017*tick..<108022*tick
        try check(try await render(reopened, range) == Array(original[90017..<108022]), "seek drift")
        var history = try NLEHistory(project: base)
        try history.replace(reopened)
        history.undo()
        try check(history.project == base, "undo")
        history.redo()
        try history.apply(.split(picture.id, at: 57005*tick))
        try check(try await render(history.project) == original, "split drift")
        let partial = try SequenceSync.plan(base, sequenceID: sequence.id, input: short, mode: .replace,
                                           reference: picture.id, offset: 14583*tick, gain: 1)
        try check(partial.leadingGap == 14583*tick && partial.trailingGap == 13000*tick &&
                  partial.changedMarks == 1 && partial.unlinked, "gap reporting")
        let partialPCM = try await render(partial.project)
        try check(partialPCM.prefix(14583).allSatisfy { $0 == 0 } && partialPCM.suffix(13000).allSatisfy { $0 == 0 } &&
                  partialPCM[14583..<(original.count-13000)] == original[14583..<(original.count-13000)], "partial replacement")
        print("PASS independent plan, undo/redo, linked replacement, reopen, seek, split, clipped marks and audible gaps")
        let music = try SequenceSync.plan(base, sequenceID: sequence.id, input: padded, mode: .music,
                                        reference: nil, offset: 4800*tick, gain: 0.125)
        try check(music.clip.audio?.role == .music && music.tailTrim == 15391*tick && music.clip.gain == 0.125, "music")
        var locked = base
        locked.sequences[0].tracks[1].locked = true
        do {
            _ = try SequenceSync.plan(locked, sequenceID: sequence.id, input: padded, mode: .replace,
                                      reference: picture.id, offset: 0, gain: 1)
            throw Failure(message: "locked audio")
        } catch is SequenceSync.Failure {}
        print("PASS music level, placement, trim and locked linked track")
    }
}
