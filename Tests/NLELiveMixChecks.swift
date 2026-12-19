// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine

@main @MainActor enum LiveMixChecks {
    struct Failure: Error { let why: String }
    static func main() async throws {
        let media = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("source.mov")
        let source = try await NLEImport.scan(media)
        let d = NLETime.scale / 25
        func clip() -> NLEClip { .init(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 125 * d) }
        let sequence = NLESequence(name:"Edit", settings:.init(width:320, height:180), tracks:[
            .init(name:"V1", kind:.video, clips:[clip()]),
            .init(name:"A1", kind:.audio, clips:[clip()]),
            .init(name:"A2", kind:.audio, clips:[clip()], muted: true)
        ])
        let project = NLEProject(sources:[source], sequences:[sequence])
        let a = sequence.tracks[1].id
        let b = sequence.tracks[2].id
        var history = try NLEHistory(project: project)
        var liveSequence = sequence
        let live = try NLEAudioMixer(project: project, sequence: sequence, live: true)
        let frozen = try NLEAudioMixer(project: project, sequence: sequence)

        // Compare stabilized live PCM against the offline writer's own PCM
        // stream. Only the first 128 samples after an adjustment are ramped.
        let changes: [(UUID, NLETrackChange)] = [(b, .mute(false)), (a, .level(0.5)), (b, .pan(-1)),
                                                  (b, .solo(true)), (b, .mute(true)), (b, .solo(false)),
                                                  (a, .level(0)), (a, .level(1)), (a, .pan(1))]
        for (index, change) in changes.enumerated() {
            try liveSequence.changeTrack(change.0, change.1)
            let snapshot = NLEAudioMixer.Faders(liveSequence)
            let offline = try NLEAudioMixer(project: project, sequence: liveSequence)
            guard let block = try await live.nextSamples(liveMix: snapshot),
                  let reference = try await offline.nextSamples(),
                  block.count == 1024, block.dropFirst(256).elementsEqual(reference[256..<1024])
            else { throw Failure(why: "Offline mismatch at change " + String(index)) }
        }
        let frozenBlock = try await frozen.nextSamples(liveMix: .init(liveSequence))
        guard frozenBlock?.prefix(2).elementsEqual([0.25, -0.125]) == true else {
            throw Failure(why: "Live edit leaked into frozen writer")
        }
        print("PASS 9 PCM comparisons, mute before solo, raised zero fader, frozen export isolation")

        let player = NLEPlayback()
        player.muted = true
        defer { player.shutdown() }
        var frames = [Int64]()
        var stopped = 0
        let frameToken = player.$position.sink { frames.append($0) }
        let stateToken = player.$playing.removeDuplicates().sink { if !$0 && !frames.isEmpty { stopped += 1 } }
        defer { frameToken.cancel(); stateToken.cancel() }
        player.load(project, sequenceID: sequence.id, at: 0)
        player.play()
        frames = []
        stopped = 0
        func wait(_ condition: () -> Bool) async throws {
            let start = player.position
            let deadline = ContinuousClock.now + .seconds(2)
            while !condition() {
                guard player.playing, player.error == nil, player.position - start < 8 * d,
                      ContinuousClock.now < deadline else {
                    throw Failure(why: player.error ?? "Mix update delayed or transport stopped")
                }
                try await Task.sleep(for:.milliseconds(3))
            }
        }
        try await wait { player.trackChannelPeaks[a] == [0.25, 0.125] && player.trackPeaks[b] == nil }
        for step in 1...80 {
            player.audition(a, level: 1 - Double(step) / 160, pan: 0)
        }
        try await wait { player.trackPeaks[a] == 0.125 }
        guard !history.canUndo else { throw Failure(why: "Audition polluted history") }
        func commit(_ id: UUID, _ action: NLETrackChange) throws {
            var next = history.project
            try next.sequences[0].changeTrack(id, action)
            try history.replace(next)
            guard player.updateMixOnly(next, sequenceID: sequence.id, proxies: [:]) else {
                throw Failure(why: "Mixer change rejected")
            }
        }
        try commit(a, .level(0.5))
        history.undo()
        guard history.project == project, !history.canUndo,
              player.updateMixOnly(history.project, sequenceID: sequence.id, proxies: [:]) else {
            throw Failure(why: "Wrong gesture undo count")
        }
        try await wait { player.trackPeaks[a] == 0.25 }
        history.redo()
        guard player.updateMixOnly(history.project, sequenceID: sequence.id, proxies: [:]) else {
            throw Failure(why: "Redo refused")
        }
        try await wait { player.trackPeaks[a] == 0.125 }
        try commit(b, .mute(false))
        try await wait { player.trackChannelPeaks[a] == [0.125, 0.0625] && player.trackChannelPeaks[b] == [0.25, 0.125] && player.channelPeaks == [0.375, 0.1875] }
        try commit(b, .solo(true))
        try await wait { player.trackPeaks[a] == nil && player.trackPeaks[b] == 0.25 }
        try commit(b, .pan(1))
        try await wait { player.trackChannelPeaks[b] == [0, 0.125] && player.channelPeaks == [0, 0.125] }
        try commit(b, .mute(true))
        try await wait { player.trackChannelPeaks.isEmpty && player.channelPeaks == [0, 0] }
        var structural = history.project
        structural.sequences[0].tracks[0].clips[0].opacity = 0.5
        guard !player.updateMixOnly(structural, sequenceID: sequence.id, proxies: [:]),
              stopped == 0, player.playing, player.position > 0,
              zip(frames, frames.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw Failure(why: "Restart, pause or unsafe reuse")
        }
        print("PASS uninterrupted muted transport, per-track peaks, undo/redo, rejected structural edit", frames.count)
        player.pause()
        for index in [4, 33, 75, 22, 38, 48, 29] {
            player.seek(Int64(index) * d)
            guard player.frameTick == nil else { throw Failure(why: "Stale image available to scopes") }
        }
        let seekLimit = ContinuousClock.now + .seconds(2)
        while player.frameTick != 29 * d && ContinuousClock.now < seekLimit {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard player.frameTick == player.position, player.position == 29 * d else { throw Failure(why: "Wrong image tick") }
        print("PASS seven quick seeks, final scope sample", player.position / d)
    }
}
