// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum AudioSelectionChecks {
    struct Failure: Error { let why: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(why: why) }
    }
    static func main() async {
        do { try await run(); print("PASS Swift checks") }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let src = try await NLEImport.scan(base.appendingPathComponent("source.mov"))
        let single = try await NLEImport.scan(base.appendingPathComponent("single.mov"))
        let first = SequenceAudioTracks.Input(url: src.url, fingerprint: src.fingerprint)
        let second = SequenceAudioTracks.Input(url: single.url, fingerprint: single.fingerprint)
        let menu = try await SequenceAudioTracks.common([first])
        let combined = try await SequenceAudioTracks.common([first, second])
        let names = menu.options.map(\.title)
        try check(menu.current && names.count == 2 && names[0].contains("English") && names[1].contains("Spanish") &&
                  combined.options.count == 1 && names.allSatisfy { $0.contains("2 ch") }, "metadata")
        print("PASS", names, "common", combined.options.count)
        let scale = NLETime.scale
        let tick = scale / 25
        let link = UUID()
        let group = UUID()
        let a = NLEClip(sourceID: src.id, start: 0, sourceIn: 0, sourceOut: 10*tick, linkID: link)
        var v = a
        v.id = UUID()
        v.groupID = group
        var b = NLEClip(sourceID: src.id, start: 10*tick, sourceIn: 10*tick, sourceOut: 20*tick, gain: 0.5)
        b.audioIndex = 1
        b.groupID = group
        var c = NLEClip(sourceID: src.id, start: 20*tick, sourceIn: 20*tick, sourceOut: scale)
        c.frozenAt = 19*tick
        c.audioIndex = 1
        let sequence = NLESequence(name: "Audio Inspector", settings: .init(width: 320, height: 180), tracks: [
            .init(name: "Video", kind: .video, clips: [v]),
            .init(name: "Audio", kind: .audio, clips: [a, b, c])
        ])
        let project = NLEProject(sources: [src], sequences: [sequence])
        let encoded = try JSONEncoder().encode(project)
        let restored = try JSONDecoder().decode(NLEProject.self, from: encoded)
        try check(restored == project, "persist selection")
        try restored.validate()
        let inspector = SequenceInspectorModel(sequence, selection: [a.id], scope: .selected)
        let selection = inspector.clips(.audio)
        try check(selection == [a,b] && InspectorValue(selection, read: { $0.audioIndex ?? 0 }) == .mixed &&
                  InspectorValue(selection, read: { $0.gain }) == .mixed, "mixed linked selection")
        var changed = restored
        changed.sequences[0] = try inspector.changing(.audio) { $0.audioIndex = 1 }
        var expected = sequence
        expected.tracks[1].clips[0].audioIndex = 1
        try check(changed.sequences[0] == expected, "only selected track index")
        let all = SequenceInspectorModel(sequence, selection: [], scope: .all)
        let gain = try all.changing(.audio) { $0.gain = 0.25 }
        try check(gain.tracks[0] == sequence.tracks[0] &&
                  gain.tracks[1].clips.allSatisfy { $0.gain == 0.25 } && gain.tracks[1].clips[2].audioIndex == 1, "all gain")
        var history = try NLEHistory(project: restored)
        try history.replace(changed)
        history.undo()
        try check(history.project == restored && !history.canUndo, "one undo")
        var locked = sequence
        locked.tracks[0].locked = true
        do {
            _ = try SequenceInspectorModel(locked, selection: [b.id], scope: .selected)
                .changing(.audio) { $0.audioIndex = 0 }
            throw Failure(why: "locked batch accepted")
        } catch NLEProject.Failure.locked {}
        do {
            try locked.changeTrack(locked.tracks[1].id, .clipLevel(b.id, 0.5))
            throw Failure(why: "locked group accepted")
        } catch NLEProject.Failure.locked {}
        print("PASS linked + grouped selection, mixed, apply selected/all, one undo, two lock routes")
        let cache = NLEWaveformCache()
        func wave(_ clip: NLEClip) async throws -> Float {
            let peaks = try await cache.peaks(for: src, clip: clip, visible: clip.start..<clip.end, columns: 60)
            return peaks.max()!
        }
        let pa = try await wave(a), pb = try await wave(b), pc = try await wave(c)
        let scans = await cache.scans
        try check(pa > 0 && abs(pa/8 - pb) < 0.001 && pc == 0 && scans == 2, "wrong waveform")
        print("PASS selected waveform peaks", pa, pb, pc, "decodes", scans)
        var invalid = a
        invalid.audioIndex = 2
        do {
            _ = try await wave(invalid)
            throw Failure(why: "missing waveform track fallback")
        } catch NLEWaveformCache.Failure.track {}
        var bad = sequence
        bad.tracks[1].clips[0] = invalid
        do {
            _ = try await NLEAudioMixer(project: project, sequence: bad).nextSamples()
            throw Failure(why: "missing mix track fallback")
        } catch NLEAudioMixer.Failure.source {}
        print("PASS unavailable source track refused by waveform and mixer")
        let mixer = try NLEAudioMixer(project: restored, sequence: restored.sequences[0])
        var pcm = Data()
        while let block = try await mixer.nextSamples() {
            block.withUnsafeBytes { pcm.append(contentsOf: $0) }
        }
        try pcm.write(to: base.appendingPathComponent("preview.raw"))
        try await NLEWriter.write(restored, sequenceID: sequence.id, to: base.appendingPathComponent("result.mov"))
    }
}
