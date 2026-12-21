// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine

@main @MainActor enum NLEPlaybackChecks {
    struct Failure: Error { let why: String }

    static func main() async throws {
        let media = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("source.mov")
        let source = try await NLEImport.scan(media)
        let d = NLETime.scale / 25
        let sequence = NLESequence(name:"Edit", settings:.init(width:384, height:192), tracks:[
            .init(name:"V1", kind:.video, clips:[.init(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 25*d)]),
            .init(name:"A1", kind:.audio, clips:[.init(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 25*d)])
        ])
        let project = NLEProject(sources:[source], sequences:[sequence])
        let preview = NLEPlayback()
        preview.muted = true
        defer { preview.shutdown() }
        func wait(_ key: String, _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() {
                if let error = preview.error { throw Failure(why: key + " " + error) }
                if ContinuousClock.now > deadline { throw Failure(why: key + " timeout") }
                try await Task.sleep(for: .milliseconds(2))
            }
            if let error = preview.error { throw Failure(why: key + " " + error) }
        }
        // Storyboard loads a sequence and switches to Edit in the same turn.
        preview.load(project, sequenceID: sequence.id, at: 0)
        preview.pause()
        preview.pause()
        try await wait("paused first frame") { preview.frameTick == 0 && preview.frame != nil }
        preview.seek(15*d)
        preview.seek(d)
        preview.pause()
        try await wait("latest seek") { preview.frameTick == d && preview.position == d }
        preview.seek(9*d)
        preview.unload(at: 0)
        try await Task.sleep(for: .milliseconds(50))
        guard preview.frame == nil && preview.frameTick == nil else { throw Failure(why: "stale frame after unload") }
        print("PASS first frame through two pauses, latest seek wins, unload discards pending frame")
        preview.load(project, sequenceID: sequence.id, at: d)
        try await wait("load") { preview.frame != nil }
        var frames: [Int] = []
        var ids: [Int] = []
        let token = preview.$position.dropFirst().sink { tick in
            guard let frame = preview.frame, let data = frame.dataProvider?.data,
                  let bytes = CFDataGetBytePtr(data), frame.bitsPerPixel == 32 else { return }
            var value = 0
            for bit in 0..<6 where bytes[(bit * 64 + 32) * 4 + 1] > 128 { value |= 1 << bit }
            frames.append(Int(tick / d))
            ids.append(value - 1)
        }
        defer { token.cancel() }
        let ranges = [2*d..<8*d, 15*d..<20*d]
        let wanted = Array(2..<8) + Array(15..<20)
        preview.play(ranges: ranges)
        try await wait("play") { !preview.playing }
        print("FORWARD", frames, ids, preview.audioThrough ?? -1)
        guard frames == wanted, frames == ids, preview.audioThrough == 20*d else {
            throw Failure(why: "Forward ordering, IDs or audio")
        }
        frames = []
        ids = []
        preview.play(rate: -1, ranges: ranges)
        try await wait("reverse") { !preview.playing }
        print("REVERSE", frames, ids)
        guard frames == Array(wanted.reversed()), frames == ids, preview.audioThrough == nil else {
            throw Failure(why: "Reverse ordering, IDs or mute")
        }
        frames = []
        ids = []
        preview.play(rate: 2, ranges: [4*d..<8*d], loop: true)
        try await wait("loop") { frames.count >= 9 }
        preview.pause()
        let paused = preview.position
        try await Task.sleep(for: .milliseconds(80))
        print("LOOP", frames, ids)
        guard !preview.playing, preview.position == paused, frames.prefix(9) == [4,5,6,7,4,5,6,7,4],
              frames == ids else { throw Failure(why: "Repeated range or pause") }

        preview.seek(5*d)
        preview.seek(22*d)
        preview.play()
        try await wait("resume") { !preview.playing }
        guard preview.position == 24*d, ids.suffix(3) == [22,23,24] else { throw Failure(why: "Seek and resume") }
        preview.play(ranges:[0..<26*d])
        guard !preview.playing, preview.error != nil else { throw Failure(why: "Bad range") }
        preview.play(loop:true)
        try await wait("restart") { preview.position < 4*d }
        preview.shutdown()
        try await Task.sleep(for: .milliseconds(80))
        guard preview.frame == nil, !preview.playing, preview.error == nil,
              preview.audioThrough == nil, preview.position == 0 else { throw Failure(why: "Shutdown") }
        print("PASS exact IDs, audio queue, ordered ranges, silent reverse, 2x loop, pause, seek, restart, shutdown")
    }
}
