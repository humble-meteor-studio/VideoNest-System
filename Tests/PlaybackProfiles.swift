// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Optional integration test for local constant-frame-rate clips with audio.
/// No window, no speakers, no network and no extraction of media to disk.
@main @MainActor
enum PlaybackProfiles {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ value: String) { description = value }
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let playback = PlaybackCoordinator()
        playback.player.isMuted = true
        var failed = false
        for path in CommandLine.arguments.dropFirst() {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            defer { playback.close() }
            do {
                try await check(url, playback)
                print("PASS", url.lastPathComponent)
            } catch {
                failed = true
                print("FAIL", url.lastPathComponent, error)
            }
        }
        await playback.shutdown()
        if failed || CommandLine.arguments.count < 2 { exit(1) }
    }

    static func check(_ url: URL, _ playback: PlaybackCoordinator) async throws {
        func wait(_ why: String, _ done: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(8)
            while !done() {
                if case .failed(let reason) = playback.phase { throw Failure(reason) }
                guard ContinuousClock.now < limit else { throw Failure("Timeout waiting for " + why) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        let player = playback.player
        playback.open(url)
        try await wait("playback") {
            playback.phase == .ready && !playback.preparing && player.timeControlStatus == .playing
        }
        guard let item = player.currentItem, let video = try await item.asset.loadTracks(withMediaType: .video).first
        else { throw Failure("Missing video") }
        if let format = try await video.load(.formatDescriptions).first,
           CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC {
            guard let asset = item.asset as? AVURLAsset, asset.url == url else {
                throw Failure("Expected direct HEVC playback from the original file")
            }
        }
        try await wait("audio") { item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio } }
        let fps = try await video.load(.nominalFrameRate)
        guard fps > 0, item.duration.isNumeric, item.duration.seconds > 3 else { throw Failure("Check clip length and frame rate") }
        for fraction in [0.78, 0.12] {
            let target = fraction * item.duration.seconds
            playback.skip(target - item.currentTime().seconds)
            try await wait("seek") {
                abs(target - item.currentTime().seconds) < 0.2 && player.timeControlStatus == .playing
            }
            // Require a freshly decoded picture at each new position.
            let output = FrameExport.output()
            item.add(output)
            defer { item.remove(output) }
            let landed = item.currentTime().seconds
            try await wait("picture after seek") {
                let t = item.currentTime()
                guard t.seconds >= landed + 0.08 && output.hasNewPixelBuffer(forItemTime: t) else { return false }
                let sample = output.pixelBufferAndDisplayTime(forItemTime: t)
                return sample.pixelBuffer != nil && abs(sample.itemTimeForDisplay.seconds - t.seconds) < 0.2
            }
        }
        let output = FrameExport.output()
        item.add(output)
        defer { item.remove(output) }
        player.pause()
        try await wait("pause") { player.timeControlStatus == .paused }
        let anchor = CMTime(seconds: 1, preferredTimescale: 600)
        guard await item.seek(to: anchor, toleranceBefore: .zero, toleranceAfter: .zero) else { throw Failure("Seek failed") }
        let interval = 1 / Double(fps)
        var previous = 0.0
        for direction in [0, 1, -1] {
            if direction != 0 { playback.stepFrame(direction) }
            try await wait("adjacent frame") {
                let t = item.currentTime()
                guard output.hasNewPixelBuffer(forItemTime: t) else { return false }
                let frame = output.pixelBufferAndDisplayTime(forItemTime: t)
                let shown = frame.itemTimeForDisplay.seconds
                guard frame.pixelBuffer != nil, shown.isFinite else { return false }
                let expected = previous + Double(direction) * interval
                guard direction == 0 ? abs(shown - 1) <= interval + 0.003 : abs(shown - expected) < 0.003
                else { return false }
                previous = shown
                return true
            }
        }
    }
}
