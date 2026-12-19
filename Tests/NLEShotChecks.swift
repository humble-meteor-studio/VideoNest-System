// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit

@main enum NLEShotChecks {
    static func rejects<T>(_ action: () throws -> T) throws {
        do {
            _ = try action()
            preconditionFailure("Accepted an unsafe edit")
        } catch is NLEShot.Issue {}
    }

    @MainActor static func main() async throws {
        let f = NLETime.scale / 25
        let a = NLESource(url: URL(fileURLWithPath: "/A/take.mov"), duration: 750*f,
                          presentationTimes: (0..<750).map { Int64($0)*f }, fingerprint: String(repeating: "a", count: 64))
        var b = a
        b.id = UUID()
        b.url = URL(fileURLWithPath: "/B/take.mov")
        b.fingerprint = String(repeating: "b", count: 64)
        func bed() -> NLEClip { .init(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: 750*f) }
        var part = NLEClip(sourceID: b.id, start: 200*f, sourceIn: 40*f, sourceOut: 140*f)
        part.name = "Cutaway"
        let second = NLEClip(sourceID: b.id, start: 300*f, sourceIn: 500*f, sourceOut: 600*f)
        let sequence = NLESequence(name: "Assembly", tracks: [
            .init(name: "V1", kind: .video, clips: [bed()]),
            .init(name: "V2", kind: .video, clips: [second, part]),
            .init(name: "A1", kind: .audio, clips: [bed()]),
            .init(name: "A2", kind: .audio, clips: [bed()], locked: true),
            .init(name: "A3", kind: .audio, clips: [bed()])
        ], marks: [.init(anchor: .clip(part.id), start: f, end: 3*f, text: "Keep")])
        let project = NLEProject(sources: [a,b], sequences: [sequence])
        let selection: Set = [part.id]
        var history = try NLEHistory(project: project)
        func target(_ project: NLEProject, _ selection: Set<UUID>, at time: Int64, replacing: Bool = false) throws -> NLEShot {
            try NLEShot(project: project, selection: selection, at: time, generation: 1, replacing: replacing)
        }
        let first = try target(project, selection, at: 300*f-1)
        let other = try target(project, [second.id], at: 300*f)
        let firstTime = try first.matchedTime(), otherTime = try other.matchedTime()
        precondition(first.original.id == b.id && firstTime == 139*f && otherTime == 500*f)
        try rejects { try target(project, selection, at: 300*f).matchedTime() }
        try rejects { try target(project, selection, at: 200*f-1).matchedTime() }
        try rejects { try target(project, [part.id,second.id], at: 210*f) }
        try rejects { try target(project, [sequence.tracks[2].clips[0].id], at: 210*f) }
        var held = project
        held.sequences[0].tracks[1].clips[1].frozenAt = 70*f-1
        let frozenTime = try target(held, selection, at: 250*f).matchedTime()
        precondition(frozenTime == 69*f)
        print("PASS same basename and repeated uses, half-open Out, held picture, wrong selection")

        let shot = try target(project, selection, at: 250*f, replacing: true)
        let span = try shot.proposedRange(source: a, input: 5*f, output: 250*f)
        precondition(span == 5*f..<105*f)
        try rejects { try shot.proposedRange(source: a, input: 5*f, output: 104*f) }
        try rejects { try shot.proposedRange(source: a, input: 5*f+1, output: 106*f) }
        try rejects { try shot.proposedRange(source: b, input: 40*f, output: 140*f) }
        var irregular = a
        irregular.presentationTimes[45] += 1
        try rejects { try shot.proposedRange(source: irregular, input: 0, output: 100*f) }
        var foreign = a
        foreign.id = UUID()
        try rejects { try shot.replacing(in: project, selection: selection, generation: 1, source: foreign, input: 0, output: 100*f) }
        try rejects { try shot.replacing(in: project, selection: selection, generation: 2, source: a, input: 0, output: 100*f) }
        try rejects { try shot.replacing(in: project, selection: [second.id], generation: 1, source: a, input: 0, output: 100*f) }
        func blocked(_ change: (inout NLETrack) -> Void) throws {
            var copy = project
            change(&copy.sequences[0].tracks[1])
            try rejects { try target(copy, selection, at: 250*f, replacing: true) }
        }
        try blocked { $0.locked = true }
        try blocked { $0.syncLocked = true }
        try blocked { $0.clips[1].linkID = UUID() }
        try blocked { $0.clips[1].groupID = UUID() }
        try blocked { $0.clips[1].syncID = UUID() }
        try blocked { $0.clips[1].x = 0.1 }
        try blocked { $0.clips[1].duration -= f }
        try blocked { $0.clips[1].frozenAt = f }
        try blocked { $0.clips[1].reverse = true }
        try blocked { $0.clips[1].transition = .init(kind: .dissolve, duration: f) }
        try blocked { $0.clips[0].transition = .init(kind: .dissolve, duration: f) }
        precondition(history.project == project && !history.canUndo)
        print("PASS 99 frames, off-grid, VFR, unregistered, stale, locked, linked, grouped, synced, effects and transitions blocked")
        let replaced = try shot.replacing(in: project, selection: selection, generation: 1, source: a, input: 5*f, output: 105*f)
        try history.replace(replaced)
        var expected = project
        part.sourceID = a.id
        part.sourceIn = 5*f
        part.sourceOut = 105*f
        expected.sequences[0].tracks[1].clips[1] = part
        precondition(history.project == expected && history.project.sequences[0].duration == 750*f)
        history.undo()
        precondition(!history.canUndo && history.project == project)
        history.redo()
        precondition(history.project == expected && !history.canRedo)
        print("PASS V2 100 frames, stable ID, next cut, V1 and A1–A3 unchanged, one undo and redo")
        if CommandLine.arguments.count == 3 { try await media() }
    }

    @MainActor static func media() async throws {
        let a = try await NLEImport.scan(URL(fileURLWithPath: CommandLine.arguments[1]))
        let b = try await NLEImport.scan(URL(fileURLWithPath: CommandLine.arguments[2]))
        let f = NLETime.scale / 25
        let p = NLEClip(sourceID: a.id, start: 0, sourceIn: 4*f, sourceOut: 20*f)
        let q = NLEClip(sourceID: a.id, start: 16*f, sourceIn: 24*f, sourceOut: 40*f)
        let r = NLEClip(sourceID: b.id, start: 32*f, sourceIn: 4*f, sourceOut: 20*f)
        let sequence = NLESequence(name: "Test", tracks: [.init(name: "V1", kind: .video, clips: [p,q,r])])
        let project = NLEProject(sources: [a,b], sequences: [sequence])
        let monitor = SourceMonitor()
        defer { monitor.close() }

        func load(_ clip: NLEClip, valid: Bool = true) throws {
            let shot = try NLEShot(project: project, selection: [clip.id], at: clip.start + 9*f - 1, generation: 1, replacing: false)
            monitor.open(shot.original, target: shot, match: try shot.matchedTime(), marks: clip.sourceIn..<clip.sourceOut) { valid }
        }
        func waitForResult() async throws {
            for _ in 0..<500 {
                if monitor.error != nil || monitor.ready { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NLEShot.Issue("Timed out waiting for Source")
        }
        func check(_ clip: NLEClip, number: Int) async throws {
            try await waitForResult()
            guard let image = monitor.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw NLEShot.Issue(monitor.error ?? "No decoded image")
            }
            precondition(monitor.input == clip.sourceIn && monitor.output == clip.sourceOut)
            precondition(monitor.position == clip.sourceIn + 8*f && monitor.source?.id == clip.sourceID)
            // Independently read the eight bars encoding the burn-in number.
            var pixels = [UInt8](repeating: 0, count: 160*90)
            pixels.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: 160, height: 90, bitsPerComponent: 8,
                                        bytesPerRow: 160, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: 160, height: 90))
            }
            var value = 0
            for i in 0..<8 where pixels[160*6 + i*20+10] > 128 { value |= 1 << i }
            precondition(value == number, "Expected frame \(number), got \(value)")
        }
        monitor.open(a)
        try await waitForResult()
        precondition(monitor.ready && monitor.image != nil && !monitor.matched, monitor.error ?? "No poster from decoder")
        let compare = try NLEShot(project: project, selection: [p.id], at: 4*f, generation: 1, replacing: true)
        monitor.open(b, target: compare)
        try await waitForResult()
        precondition(monitor.ready && monitor.image != nil && !monitor.matched && monitor.comparing)
        monitor.seek(4*f)
        for _ in 0..<100 where monitor.image == nil { try await Task.sleep(for: .milliseconds(20)) }
        precondition(monitor.image != nil && monitor.position == 4*f && !monitor.matched)
        print("PASS paused preview in Dual Viewer, comparison and after scrubbing")
        try load(p)
        try await check(p, number: 12)
        precondition(monitor.matched)
        monitor.moveByPicture(forward: true)
        precondition(monitor.position == 13*f && monitor.image == nil)
        monitor.moveByPicture(forward: false)
        monitor.setMark(start: true, step: f)
        monitor.setMark(start: false, step: f)
        precondition(monitor.input == 12*f && monitor.output == 13*f)
        try load(q)
        try await check(q, number: 32)
        try load(p)
        await Task.yield()
        try load(r)
        try await check(r, number: 112)
        try load(q, valid: false)
        try await waitForResult()
        precondition(!monitor.ready && monitor.error != nil && monitor.image == nil)
        try load(r)
        monitor.selectionChanged()
        try await Task.sleep(for: .milliseconds(150))
        precondition(monitor.source == nil && monitor.image == nil && !monitor.ready)
        print("PASS decoded Source frames A12, A32, B12, frame step, In/Out, late source switch, invalidated revision and cancellation")
        var wrong = b
        wrong.fingerprint = a.fingerprint
        monitor.open(wrong)
        try await waitForResult()
        precondition(monitor.error != nil && !monitor.ready && monitor.image == nil)
        print("PASS mismatched original rejected before any picture was shown")
    }
}
