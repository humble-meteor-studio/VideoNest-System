// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum TrackChecks {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run(); print("PASS all") }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let a = try await NLEImport.scan(URL(fileURLWithPath: "440.wav").absoluteURL)
        let b = try await NLEImport.scan(URL(fileURLWithPath: "660.wav").absoluteURL)
        try check(a.audioOnly == true && b.audioOnly == true && a.presentationTimes.isEmpty, "audio-only import")
        let step = NLETime.scale / 48_000
        let image = NLESource(url: URL(fileURLWithPath: "unused.png").absoluteURL, duration: 24_000*step,
                              presentationTimes: [0], isStill: true)
        let group = UUID()
        let picture = NLEClip(sourceID: image.id, start: 0, sourceIn: 0, sourceOut: 14_000*step, linkID: group)
        let voice = NLEClip(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: 14_000*step, linkID: group)
        let music = NLEClip(sourceID: b.id, start: 5000*step, sourceIn: 111*step, sourceOut: 9111*step)
        let end = NLEClip(sourceID: b.id, start: 20_000*step, sourceIn: 0, sourceOut: 4000*step)
        let v = NLETrack(name: "V1", kind: .video, clips: [picture])
        let first = NLETrack(name: "A1", kind: .audio, clips: [voice])
        let second = NLETrack(name: "A2", kind: .audio, clips: [music, end])
        let local = NLEMark(anchor: .clip(voice.id), start: 0, end: 100*step, text: "Lose on removal")
        let fixed = NLEMark(anchor: .sequence, start: 0, end: 100*step, text: "Keep on removal")
        var seq = NLESequence(name: "Mix", tracks: [v, first, second], marks: [local, fixed])
        func project(_ value: NLESequence) -> NLEProject {
            NLEProject(sources: [a, b, image], sequences: [value])
        }
        func tone(_ frequency: Int, _ frame: Int, _ ch: Int) -> Float {
            let square: Float = (frame * frequency * 2 / 48_000).isMultiple(of: 2) ? 0.25 : -0.25
            return ch == 0 ? square : -square / 2
        }
        func verify(_ value: NLESequence, _ label: String, _ ga: Float, _ gb: Float, _ gc: Float) async throws {
            let p = project(value)
            try p.validate()
            let preview = try NLEAudioMixer(project: p, sequence: value)
            let export = try NLEAudioMixer(project: p, sequence: value)
            var cursor = 0
            while let samples = try await preview.nextSamples() {
                guard let block = try await export.nextBuffer() else { throw Failure(message: "writer ended early") }
                var pcm = [Float](repeating: 0, count: samples.count)
                let valid = block.withUnsafeSampleBuffer { buffer in
                    guard let data = buffer.dataBuffer, data.dataLength == samples.count * 4 else { return false }
                    return pcm.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) == noErr
                    }
                }
                try check(valid && pcm == samples, "preview/export mismatch")
                try check(block.presentationTimeStamp == CMTime(value: Int64(cursor), timescale: 48_000), "PTS")
                for i in samples.indices {
                    let frame = cursor + i/2
                    var expected: Float = 0
                    if frame < 14_000 { expected += tone(440, frame, i%2) * ga }
                    if (5000..<14_000).contains(frame) { expected += tone(660, frame - 5000 + 111, i%2) * gb }
                    if frame >= 20_000 { expected += tone(660, frame - 20_000, i%2) * gc }
                    try check(samples[i] == expected, "\(label) at \(frame)")
                }
                cursor += samples.count/2
            }
            let tail = try await export.nextBuffer()
            try check(cursor == 24_000 && tail == nil, "length")
            print("PASS", label, "48000 PCM values, contiguous PTS, preview = writer")
        }
        try await verify(seq, "unity, two signals, gap", 1, 1, 1)
        try seq.changeTrack(first.id, .level(0.5))
        try seq.changeTrack(first.id, .clipLevel(voice.id, 0.25))
        try seq.changeTrack(second.id, .clipLevel(music.id, 2))
        try seq.changeTrack(v.id, .hide(true))
        try seq.changeTrack(v.id, .lock(true))
        try await verify(seq, "clip × track, hidden linked picture, locked audio group", 0.125, 2, 1)
        let original = project(seq)
        let saved = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(NLEProject.self, from: saved)
        try check(restored == original, "track settings round trip")
        try seq.changeTrack(second.id, .solo(true))
        try await verify(seq, "one solo", 0, 2, 1)
        try seq.changeTrack(second.id, .mute(true))
        try await verify(seq, "mute overrides solo", 0, 0, 0)
        let locked = seq
        for action in [NLETrackChange.remove, .move(1), .level(0), .mute(true), .clipLevel(voice.id, 0)] {
            do {
                try seq.changeTrack(first.id, action)
                throw Failure(message: "edited locked group")
            } catch NLEProject.Failure.locked(let id) { try check(id == v.id && seq == locked, "partial lock") }
        }
        var history = try NLEHistory(project: project(seq))
        do {
            try history.apply(.remove(voice.id))
            throw Failure(message: "linked removal accepted")
        } catch NLEProject.Failure.locked(let id) { try check(id == v.id && !history.canUndo, "linked history") }
        print("PASS locked group refused level, move, remove, mute, clip edit atomically")
        try seq.changeTrack(v.id, .lock(false))
        try seq.changeTrack(first.id, .solo(true))
        try await verify(seq, "two solos, one muted", 0.125, 0, 0)
        try seq.changeTrack(second.id, .mute(false))
        try await verify(seq, "multiple solo", 0.125, 2, 1)
        try seq.changeTrack(first.id, .rename("Voice"))
        try seq.changeTrack(second.id, .move(-1))
        try check(seq.trackIndex(kind: .audio, layer: 2) == 2 && seq.tracks[2].name == "Voice", "ordered layer")
        let extra = seq.addTrack(.audio)
        try seq.changeTrack(extra, .lock(true))
        try check(seq.trackIndex(kind: .audio, layer: 3) == nil, "locked target")
        try seq.changeTrack(extra, .lock(false))
        try seq.changeTrack(extra, .remove)
        try history.replace(project(seq))
        try seq.changeTrack(first.id, .remove)
        try check(seq.marks == [fixed] && seq.tracks[0].clips.first?.linkID == nil, "link and marks")
        try history.replace(project(seq))
        history.undo()
        try check(history.project.sequences[0].marks.count == 2 && history.project.sequences[0].tracks.count == 3,
                  "undo track removal")
        print("PASS add, rename, order, lock, mark scope, retain opposite clip, undo, Codable")
    }
}
