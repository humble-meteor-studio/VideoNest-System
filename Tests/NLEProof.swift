// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum NLEProof {
    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let tick = NLETime.scale / 25
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let a = try await NLEImport.scan(dir.appendingPathComponent("variable.mov"))
        let b = try await NLEImport.scan(dir.appendingPathComponent("fixed25.mov"))
        let c = try await NLEImport.scan(dir.appendingPathComponent("fixed60.mov"))
        precondition(a.presentationTimes.count == 120 && b.presentationTimes.count == 100 && c.presentationTimes.count == 240)
        precondition(a.presentationTimes[2] == NLETime.scale / 15)
        func clip(_ source: NLESource, _ position: Int64, _ offset: Int64, small: Bool = false) -> NLEClip {
            NLEClip(sourceID: source.id, start: position*tick, sourceIn: offset*tick,
                    sourceOut: (offset+25)*tick, linkID: UUID(), scale: small ? 0.5 : 1)
        }
        func audio(_ clips: [NLEClip]) -> [NLEClip] {
            clips.map { var copy = $0; copy.id = UUID(); copy.scale = 1; return copy }
        }
        let main = [clip(a, 0, 0), clip(a, 25, 25), clip(a, 50, 50)]
        let small = [clip(b, 10, 25, small: true), clip(c, 65, 50, small: true)]
        let sequence = NLESequence(name: "Assembly", settings: .init(width: 384, height: 192), tracks: [
            .init(name: "V1", kind: .video, clips: main),
            .init(name: "V2", kind: .video, clips: small),
            .init(name: "A1", kind: .audio, clips: audio(main)),
            .init(name: "A2", kind: .audio, clips: audio(small))
        ], marks: [.init(anchor: .sequence, start: 50*tick, end: 60*tick, text: "GAP", isTitle: true),
                   .init(anchor: .sequence, start: 45*tick, end: 65*tick, text: "Private review note")])
        let initial = NLEProject(sources: [a,b,c], sequences: [sequence])
        var edit = try NLEHistory(project: initial)
        try edit.apply(.move(main[2].id, to: 75*tick))
        try edit.apply(.split(main[1].id, at: 35*tick))
        let split = edit.project
        let right = split.sequences[0].tracks[0].clips.first { $0.start == 35*tick }!
        try edit.apply(.retime(right.id, duration: 10*tick))
        let final = edit.project
        edit.undo()
        precondition(edit.project == split)
        edit.redo()
        precondition(edit.project == final)
        let snapshot = dir.appendingPathComponent("model.json")
        try JSONEncoder().encode(final).write(to: snapshot, options: .withoutOverwriting)
        let reopened = try JSONDecoder().decode(NLEProject.self, from: Data(contentsOf: snapshot))
        try reopened.validate()
        precondition(reopened == final && reopened.sequences[0].duration == 100*tick)
        print("PASS linked move, split, speed, undo, redo, snapshot and reopen")
        let picture = try NLEPicture(reopened, sequenceID: sequence.id)
        for i in 0..<100 {
            let t = Int64(i)*tick
            let image = try await picture.frame(at: t)
            precondition(image.width == 384 && image.height == 192)
            try await picture.still(at: t, to: dir.appendingPathComponent(String(format: "image-%03d.png", i)))
        }
        let target = dir.appendingPathComponent("final.mov")
        try await NLEWriter.write(reopened, sequenceID: sequence.id, to: target)
        let bytes = try Data(contentsOf: target)
        do {
            try await NLEWriter.write(reopened, sequenceID: sequence.id, to: target)
            fatalError("Overwrote destination")
        } catch { print("PASS refused occupied destination") }
        let check = try Data(contentsOf: target)
        precondition(check == bytes)
    }
}
