// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum SpeedRampChecks {
    static let step = NLETime.scale / 25
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func url(_ file: String) -> URL { root.appendingPathComponent(file) }
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }

    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let source = try await NLEImport.scan(url("clock.mov"))
        let v = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: step * 50, linkID: UUID())
        var a = v
        a.id = UUID()
        let seq = NLESequence(name: "Clock", settings: .init(width: 384, height: 192), tracks: [
            .init(name: "V1", kind: .video, clips: [v]), .init(name: "A1", kind: .audio, clips: [a])
        ])
        let original = NLEProject(sources: [source], sequences: [seq])
        var history = try NLEHistory(project: original)
        let store = NLEDocumentStore(directory: url("profile"))
        let old = try store.save(original, to: url("base.vnedit"))
        let bytes = try Data(contentsOf: old.revision.url)
        try check(bytes.starts(with: Data("VNEDIT 4\n".utf8)), "v4")
        let inspector = SequenceInspectorModel(seq, selection: [v.id], scope: .selected)
        let peak = NLESpeedCurve.bend(.init(first: 0.4, middle: 1.6, last: 0.4, position: 0.37))
        let dip = NLESpeedCurve.bend(.init(first: 1.6, middle: 0.4, last: 1.6, position: 0.63))
        let custom = NLESpeedCurve.bend(.init(first: 0.05, middle: 1.95, last: 0.8, position: 0.29))
        let linear = try JSONDecoder().decode(NLESpeedCurve.self, from: Data("0.5".utf8))
        try check(try JSONDecoder().decode(Double.self, from: JSONEncoder().encode(linear)) == 0.5, "old slope")
        for bad in [NLESpeedCurve.linear(1.0), .bend(.init(first: 0, middle: 1, last: 1, position: 0.2)),
                    .bend(.init(first: 1, middle: 1, last: 1, position: 1))] {
            let raw = try JSONEncoder().encode(bad)
            try check((try? JSONDecoder().decode(NLESpeedCurve.self, from: raw)) == nil, "invalid ramp accepted")
        }

        for (start, end) in [(step, 50 * step), (0, 49 * step)] {
            let split = try history.preview(.splitTrim(v.id, from: start, to: end)).project.sequences[0]
            for scope in SequenceInspectorScope.allCases {
                let edit = SequenceInspectorModel(split, selection: [v.id], scope: scope)
                for attempt in 0...3 {
                    do {
                        switch attempt {
                        case 0: _ = try edit.retimed(.seconds(1))
                        case 1: _ = try edit.retimed(.percent(200))
                        case 2: _ = try edit.timed(curve: peak, reverse: false, pitch: false)
                        default: _ = try edit.timed(curve: nil, reverse: true, pitch: false)
                        }
                        throw Failure(message: "unsafe J/L change")
                    } catch NLESpeedIssue.splitLink {}
                }
            }
            var guarded = original
            guarded.sequences[0] = split
            let name = start == 0 ? "L-cut" : "J-cut"
            try await NLEWriter.write(guarded, sequenceID: seq.id, to: url(name + ".mov"))
        }
        var locked = seq
        locked.tracks[1].locked = true
        do {
            _ = try SequenceInspectorModel(locked, selection: [v.id], scope: .selected)
                .timed(curve: peak, reverse: false, pitch: false)
            throw Failure(message: "locked audio")
        } catch NLEProject.Failure.locked {}
        print("PASS J/L picture and sound timing guards for selection and all, locked link, invalid curves")

        for (name, curve) in [("peak", peak), ("dip", dip), ("custom", custom), ("linear", linear)] {
            var next = original
            next.sequences[0] = try inspector.timed(curve: curve, reverse: false, pitch: true)
            let clips = next.sequences[0].tracks.flatMap(\.clips)
            try check(clips.allSatisfy { $0.ramp == curve && $0.preservePitch != true }, "linked pitch")
            try history.replace(next)
            history.undo()
            try check(history.project == original, "undo")
            history.redo()
            try check(history.project == next, "redo")
            history.undo()

            let multi = name != "linear"
            if multi {
                do {
                    try store.save(next, to: old.revision.url, replacing: old.revision)
                    throw Failure(message: "unexpected v4 overwrite")
                } catch NLEDocument.Failure.version {}
                try check(try Data(contentsOf: old.revision.url) == bytes, "v4 modified")
            }
            let copy = try store.save(next, to: url(name + ".vnedit"))
            let loaded = try store.open(copy.revision.url)
            try check(loaded.project == next && loaded.revision.supportsMultiStageRamp == multi, "reload")
            try check(try Data(contentsOf: copy.revision.url).starts(with: Data((multi ? "VNEDIT 5\n" : "VNEDIT 4\n").utf8)), "header")
            let reset = try SequenceInspectorModel(loaded.project.sequences[0], selection: [a.id], scope: .selected)
                .timed(curve: 0, reverse: false, pitch: false)
            try check(reset == seq, "reset")
            try store.save(original, to: copy.revision.url, replacing: copy.revision)
            try check(try store.open(copy.revision.url).previous == next, "prior curve lost")
            let draft = try store.saveDraft(next)
            try check(try store.open(draft.revision.url).project == next, "draft")
            for backwards in [false, true] {
                var clip = clips[0]
                clip.reverse = backwards
                for (lo, hi) in [(0, 12), (7, 45), (34, 50)] {
                    let part = try clip.speedSlice(Int64(lo) * step, Int64(hi) * step)
                    for index in lo..<hi {
                        let time = Int64(index) * step
                        try check(abs(part.sourceTime(at: time)! - clip.sourceTime(at: time)!) <= 2, "trim drift")
                    }
                }
            }

            let picture = try NLEPicture(loaded.project, sequenceID: seq.id)
            var ids: [String] = []
            for i in 0..<50 {
                let time = Int64(i) * step
                let frame = try await picture.frame(at: time)
                let number = try frameNumber(frame)
                ids.append(String(number))
                try check(clips[0].sourceTime(at: time) == clips[1].sourceTime(at: time), "timeline sync")
            }
            try ids.joined(separator: " ").write(to: url(name + ".preview"), atomically: true, encoding: .utf8)
            try await NLEWriter.write(loaded.project, sequenceID: seq.id, to: url(name + ".mov"))
            if name == "peak" { try await queue(original, next, seq.id) }
            print("PASS", name, "linked ramp, history, save, copy protection, reset, draft, trim, preview, export")
        }
    }

    static func queue(_ original: NLEProject, _ next: NLEProject, _ id: UUID) async throws {
        let directory = url("queue")
        let file = NLEExportQueue.journalURL(directory)
        do {
            let queue = NLEExportQueue(directory: directory)
            try await queue.pause()
            for (name, project) in [("before", original), ("after", next)] {
                let job = try NLEExportJob(project: project, sequenceID: id, to: url(name + ".mov"))
                try await queue.enqueue(job)
            }
        }
        let queue = NLEExportQueue(directory: directory)
        let before = try await queue.snapshot()
        try check(before.paused && before.rows.count == 2, "resume paused queue")
        try check(try NLEExportQueue.protectedSources(file).1 == [url("clock.mov")], "queue references")
        try await queue.resume()
        for _ in 0..<600 {
            let status = try await queue.snapshot()
            if let error = status.error { throw Failure(message: "queue " + error) }
            if status.rows.count == 2 && status.rows.allSatisfy(\.done) {
                let bytes = try Data(contentsOf: file)
                let object = try JSONSerialization.jsonObject(with: bytes.dropLast(32)) as? [String: Any]
                let batches = object?["batches"] as? [[String: Any]]
                try check(batches?.allSatisfy { $0["frozen"] == nil } == true, "finished jobs retain ramps")
                print("PASS mixed queue reload, source protection, resume and release of frozen ramps")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure(message: "export queue timeout")
    }

    static func frameNumber(_ image: CGImage) throws -> Int {
        guard image.width == 384 && image.height == 192,
              let context = CGContext(data: nil, width: 384, height: 192, bitsPerComponent: 8,
                                      bytesPerRow: 384, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let data = context.data?.assumingMemoryBound(to: UInt8.self)
        else { throw Failure(message: "preview size") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 384, height: 192))
        var number = 0
        for bit in 0..<12 where data[96 * 384 + 16 + bit * 32] > 128 { number |= 1 << bit }
        return number
    }
}
