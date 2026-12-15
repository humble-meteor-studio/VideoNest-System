// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Isolated sample playback and review decisions. Use ReviewSamples.sh.
@main @MainActor
enum ReviewSamples {
    static func wait(_ label: String, _ done: () -> Bool) async throws {
        for _ in 0..<800 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: label, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults.standard
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain([
            PlayerPreferences.startPaused: true, "reviewAdvance": true, "resumeFolder": false,
            "quickCount": 2, "quickSeconds": 1, "quickSound": false, "quickMinimum": 0, "quickAdvance": true
        ], forName: UserDefaults.argumentDomain)
        let playback = Playback()
        let samples = playback.quickReview
        let player = playback.player
        player.isMuted = true
        playback.open([URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)])
        try await wait("open videos") { playback.phase == .ready && playback.visibleVideoCount == 2 }
        let first = playback.visibleFiles[0]
        let second = playback.visibleFiles[1]
        let duration = player.currentItem!.duration.seconds
        precondition((4...12.1).contains(duration), "Use a clip of 4 to 12 seconds.")
        playback.startReview()
        try await wait("start review") { playback.canRate }
        playback.setReviewSamples(true)
        try await wait("samples playing") { samples.isRunning && player.rate > 0 }
        try await wait("decision pending") { !samples.isRunning && player.rate == 0 }
        precondition(playback.activeFile == first && playback.reviewed == 0 && player.isMuted)
        precondition(player.currentTime().seconds > duration / 2 && playback.openError == nil)
        playback.rate(.keep)
        try await wait("next video automatically sampled") {
            playback.activeFile == second && samples.isRunning && player.rate > 0
        }
        precondition(playback.reviewed == 1)
        playback.togglePlaying()
        let paused = player.currentTime().seconds
        try await Task.sleep(for: .milliseconds(250))
        precondition(!samples.isRunning && player.rate == 0 && abs(player.currentTime().seconds - paused) < 0.1)
        print("PASS rating advances once, samples pause for decisions and respect manual override")

        for _ in 0..<10 {
            playback.setReviewSamples(false)
            playback.setReviewSamples(true)
        }
        playback.setReviewSamples(false)
        samples.startSamples(playback, plan: .init(minimum: 30, sound: false, advance: true))
        try await wait("short video starts") { player.rate > 0 }
        precondition(player.currentTime().seconds < 0.5)
        try await wait("short video ends") { !samples.isRunning && player.rate == 0 }
        precondition(player.currentTime().seconds >= duration - 0.15 && playback.activeFile == second)
        precondition(playback.reviewed == 1 && player.isMuted && playback.openError == nil)
        print("PASS rapid cancellations, full short video and unchanged review status")

        playback.endReview()
        playback.select(first)
        try await wait("standalone ready") { playback.phase == .ready && playback.activeFile == first }
        samples.toggle(playback)
        try await wait("standalone advances") { playback.activeFile == second && player.rate > 0 }
        try await wait("standalone finished") { !samples.isRunning && player.rate == 0 }
        precondition(player.isMuted && playback.openError == nil)
        print("PASS standalone Quick Review still honors automatic advance and mute")
        await playback.shutdown()
    }
}
