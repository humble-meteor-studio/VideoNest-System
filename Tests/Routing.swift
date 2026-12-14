// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Local integration checks. Arguments are a directly playable MJPEG/PCM
/// AVI and an AVI file that requires the built-in decoder.
@main @MainActor
enum PlaybackRoutingTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ value: String) { description = value }
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let playback = PlaybackCoordinator()
        playback.player.isMuted = true
        do {
            try await check(playback)
            await playback.shutdown()
        } catch {
            print("FAIL", error)
            await playback.shutdown()
            exit(1)
        }
    }

    static func check(_ playback: PlaybackCoordinator) async throws {
        guard CommandLine.arguments.count == 3 else { throw Failure("Expected MJPEG/PCM AVI and Xvid AVI") }
        let direct = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let fallback = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let player = playback.player
        func wait(_ why: String, _ done: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(8)
            while !done() {
                if case .failed(let reason) = playback.phase { throw Failure(reason) }
                guard ContinuousClock.now < limit else { throw Failure("Timeout waiting for " + why) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func fail(_ item: AVPlayerItem, _ error: Error) {
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification,
                object: item, userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
        }
        let decode = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decodeFailed.rawValue)
        let access = CocoaError(.fileReadNoPermission)
        guard PlaybackCoordinator.compatibilityFailure(decode),
              !PlaybackCoordinator.compatibilityFailure(access),
              !PlaybackCoordinator.compatibilityFailure(CancellationError()),
              !ContainerRoute.matroska.permitsDecoder(after: SystemRemux.UnsupportedTrack.hevc),
              !ContainerRoute.matroska.permitsDecoder(after: SystemRemux.UnsupportedTrack.audio("DTS")),
              !ContainerRoute.asf.permitsDecoder(after: ASFContainer.Failure.unsupportedVideo("WMV3")) else {
            throw Failure("Routing policy")
        }
        print("PASS typed errors and allowed routes")
        for paused in [true, false] {
            playback.open(direct)
            try await wait("direct playback") { playback.phase == .ready && player.timeControlStatus == .playing }
            guard playback.itemSource == .original, let original = player.currentItem else {
                throw Failure("Expected native playback for the MJPEG fixture")
            }
            playback.audioTracks.select(0)
            playback.subtitles.select(.off)
            if paused { player.pause() }
            else { player.rate = 1.25 }
            let anchor = CMTime(seconds: 2, preferredTimescale: 600)
            guard await original.seek(to: anchor, toleranceBefore: .zero, toleranceAfter: .zero) else {
                throw Failure("Initial seek")
            }
            try await Task.sleep(for: .milliseconds(100))
            let before = original.currentTime().seconds
            fail(original, decode)
            fail(original, decode)
            try await wait("single retry") {
                playback.phase == .ready && player.currentItem !== original
            }
            guard let replacement = player.currentItem, playback.itemSource == .repackaged,
                  abs(replacement.currentTime().seconds - before) < 0.20,
                  player.rate == (paused ? 0 : 1.25), playback.audioTracks.selection == 0,
                  playback.subtitles.selection == .off else { throw Failure("Handoff state") }
            fail(replacement, decode)
            try await wait("terminal failure") {
                if case .failed = playback.phase { return true }
                return false
            }
            guard player.currentItem == nil && !playback.preparing else { throw Failure("Unexpected retry") }
            print("PASS handoff and bounded retry", paused ? "paused" : "playing")
        }
        playback.open(direct)
        try await wait("fresh playback") { playback.phase == .ready }
        guard let item = player.currentItem else { throw Failure("Missing direct item") }
        fail(item, access)
        try await wait("no access retry") {
            if case .failed = playback.phase { return true }
            return false
        }
        print("PASS access error stopped playback")
        playback.open(fallback)
        try await wait("decoder") { playback.phase == .ready && playback.localMovie?.decoderRoute == .avi }
        guard let decoderItem = player.currentItem else { throw Failure("Missing decoded item") }
        fail(decoderItem, decode)
        try await wait("terminal decoder failure") {
            if case .failed = playback.phase { return true }
            return false
        }
        playback.open(direct)
        try await wait("fresh playback") { playback.phase == .ready }
        fail(decoderItem, decode)
        try await Task.sleep(for: .milliseconds(200))
        guard playback.phase == .ready, playback.itemSource == .original else {
            throw Failure("Late failure affected another file")
        }
        print("PASS no decoder retry and no stale failures")
    }
}
