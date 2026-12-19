// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main enum Timeline70 {
    static func reject(_ action: () throws -> Void) {
        do { try action(); preconditionFailure("An unsafe change was accepted") }
        catch {}
    }

    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL
        let a = try await NLEImport.scan(cwd.appending(path: "A.mov"))
        let b = try await NLEImport.scan(cwd.appending(path: "B.mov"))
        let second = NLETime.scale
        let video = NLEClip(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: a.duration, linkID: UUID())
        var audio = video
        audio.id = UUID()
        let settings = NLESettings(width: 320, height: 180, channels: 1)
        let seq = NLESequence(name: "Pictures", settings: settings, tracks: [
            .init(name: "V1", kind: .video, clips: [video]), .init(name: "A1", kind: .audio, clips: [audio])
        ])
        var p = NLEProject(sources: [a, b], sequences: [seq], activeSequenceID: seq.id)
        var routes = seq
        let v2 = routes.addTrack(.video), a2 = routes.addTrack(.audio)
        var routing = NLETrackRouting()
        routing.video = .track(v2)
        var routed = p
        routed.sequences[0] = routes
        for overwrite in [false, true] {
            for (picture, sound, enabled, expected) in [(true,false,true,"V2 · No source audio"), (true,true,false,"V2 · Audio Off"), (true,true,true,"V2 + A2"), (false,true,true,"A2")] {
                routing.audio = enabled ? .track(a2) : .off
                let target = try routing.placement(in: routes, video: picture, audio: sound)
                precondition(target.label == expected)
                let input = !picture ? try await NLEImport.scan(cwd.appending(path: "tone.wav")) : (sound ? a : b)
                precondition((input.audioOnly == true) == !picture)
                let plan = try NLEHistory(project: routed).previewPlacement(sequence: seq.id, source: input, sourceIn: 0,
                    sourceOut: second, at: 0, videoTrack: target.video, audioTrack: target.audio, hasAudio: sound, overwrite: overwrite)
                let result = plan.project.sequences[0].tracks
                precondition(result[0] == seq.tracks[0] && result[1] == seq.tracks[1])
                precondition(result[2].id == v2 && result[2].clips.count == (picture ? 1 : 0))
                precondition(result[3].id == a2 && result[3].clips.count == (sound && enabled ? 1 : 0))
                print("PASS", overwrite ? "Overwrite" : "Insert", expected, "A1 unchanged")
            }
            var locked = routed
            locked.sequences[0].tracks[3].locked = true
            let transaction = try NLEHistory(project: locked)
            do {
                _ = try routing.placement(in: locked.sequences[0], video: true, audio: true)
                preconditionFailure("redirected locked A2")
            } catch { precondition(error.localizedDescription.contains("A2")) }
            reject { _ = try transaction.previewPlacement(sequence: seq.id, source: a, sourceIn: 0, sourceOut: second, at: 0,
                        videoTrack: v2, audioTrack: a2, hasAudio: true, overwrite: overwrite) }
            precondition(transaction.project == locked && !transaction.canUndo)
        }
        print("PASS locked A2 rejects stale previews without partial placement")
        let original = p
        var history = try NLEHistory(project: p)
        let child = try SequenceAssembly.compound(&p, index: 0, selection: [video.id], name: "Interview")
        let instance = p.sequences[0].tracks[0].clips[0].groupID!
        precondition(p.sequences.count == 2 && p.sequences[0].tracks[1].clips[0].groupID == instance)
        precondition(p.sequences[1].tracks[0].clips[0].sourceID == a.id)
        try history.replace(p)
        history.undo()
        precondition(history.project == original)
        history.redo()
        precondition(history.project == p)
        let stable = p
        reject { _ = try SequenceAssembly.nest(&p, index: 1, source: seq.id, at: 0) }
        precondition(p == stable)
        p.sequences[1].tracks[0].clips[0].opacity = 0.75
        p.sequences[0].tracks[0].locked = true
        reject { try SequenceAssembly.change(&p, index: 0, group: instance, detach: false) }
        p.sequences[0].tracks[0].locked = false
        try SequenceAssembly.change(&p, index: 0, group: instance, detach: false)
        precondition(p.sequences[0].tracks[0].clips[0].opacity == 0.75)
        try SequenceAssembly.change(&p, index: 0, group: instance, detach: true)
        precondition(p.sequences[0].tracks[0].clips[0].nestedSequence == nil)
        let group = try SequenceAssembly.nest(&p, index: 0, source: child, at: seq.duration)
        precondition(p.sequences[0].duration == a.duration * 2 && p.sequences[0].tracks.last?.clips.first?.groupID == group)
        print("PASS linked compound, undo, redo, cycle and lock rejection, refresh, detach and append")
        let cameras = [NLECameraAngle(id: a.id, offset: 0), NLECameraAngle(id: b.id, offset: second / 5)]
        try SequenceAssembly.multicam(&p, index: 0, angles: cameras, audio: true, name: "Two cameras")
        let master = p.sequences[2]
        let store = NLEDocumentStore(directory: cwd.appending(path: "state"))
        reject { try SequenceAssembly.cut(&p, index: 2, angle: b.id, at: 0) }
        try SequenceAssembly.cut(&p, index: 2, angle: b.id, at: 3 * second / 5)
        let cuts = p.sequences[2].tracks[0].clips
        precondition(cuts.map(\.sourceID) == [a.id, b.id, a.id])
        precondition(cuts[1].sourceIn == 2 * second / 5 && cuts[2].start == 6 * second / 5)
        precondition(p.sequences[2].tracks[1] == master.tracks[1])
        let doc = try store.save(p, to: cwd.appending(path: "Demo.vnedit"))
        let read = try store.open(doc.revision.url).project
        precondition(read == p)
        try await NLEWriter.write(read, sequenceID: master.id, to: cwd.appending(path: "Program.mov"))
        print("PASS camera sync offset, early return, unbroken sound track, save, reopen and render")
    }
}
