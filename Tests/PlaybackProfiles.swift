// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Optional integration test for local constant-frame-rate clips.
/// Never logs source paths or writes source media. Runs without a window or speakers.
@main @MainActor
enum PlaybackProfiles {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ value: String) { description = value }
    }

    enum Expect: String {
        case any, original, recovered, interrupted, system, decoder, silent, reject, disabled, review, alternates
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let playback = PlaybackCoordinator()
        playback.player.isMuted = true
        var clips: [(URL, Expect)] = []
        var failed = false
        var expect = Expect.any
        var index = 0
        for path in CommandLine.arguments.dropFirst() {
            if path.hasPrefix("--") {
                guard let mode = Expect(rawValue: String(path.dropFirst(2))) else { exit(2) }
                expect = mode
                continue
            }
            index += 1
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let original = CacheStamp(url)
            defer { playback.close() }
            do {
                guard original != nil else { throw Failure("Missing input") }
                try await check(url, playback, expect)
                guard CacheStamp(url) == original else { throw Failure("Source changed") }
                if expect == .reject || expect == .disabled {
                    print("PASS", index, "rejected", expect.rawValue)
                } else {
                    if expect != .review { clips.append((url, expect)) }
                    print("PASS", index, playback.itemSource?.label ?? "unknown")
                }
            } catch {
                failed = true
                print("FAIL", index, error)
            }
        }
        let count = Int(ProcessInfo.processInfo.environment["VN_SWITCHES"] ?? "") ?? 0
        if count > 0 {
            do {
                guard clips.count >= 2 else { throw Failure("Need two playable samples") }
                for n in 0..<count {
                    playback.open(clips[n % clips.count].0)
                    try await Task.sleep(for: .milliseconds([0, 5, 25, 100, 150][n % 5]))
                }
                try await check(clips[0].0, playback, clips[0].1)
                print("PASS", count, "rapid switches and recovery")
            } catch {
                failed = true
                print("FAIL rapid switches", error)
            }
        }
        await playback.shutdown()
        guard playback.phase == .empty, playback.localMovie == nil, playback.player.currentItem == nil else {
            print("FAIL incomplete shutdown")
            exit(1)
        }
        if failed || index == 0 { exit(1) }
    }

    static func check(_ url: URL, _ playback: PlaybackCoordinator, _ expect: Expect) async throws {
        func wait(_ why: String, _ done: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(8)
            while !done() {
                if case .failed(let reason) = playback.phase { throw Failure(reason) }
                guard ContinuousClock.now < limit else { throw Failure("Timeout waiting for " + why) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        let player = playback.player
        let env = ProcessInfo.processInfo.environment
        let stress = env["VN_EXTENDED"] == "1"
        let defaults = UserDefaults.standard
        let key = "allowLosslessRemux"
        let prior = defaults.object(forKey: key)
        if expect == .disabled { defaults.set(false, forKey: key) }
        defer {
            if expect == .disabled { defaults.set(prior, forKey: key) }
        }
        let start = ProcessInfo.processInfo.systemUptime
        playback.open(url)
        if expect == .reject || expect == .disabled || expect == .review {
            try await wait("controlled refusal") {
                if case .failed = playback.phase { return true }
                return playback.phase == .ready
            }
            guard case .failed(let message) = playback.phase, !message.isEmpty, playback.localMovie == nil,
                  player.currentItem == nil, !playback.preparing else { throw Failure("Expected a clean refusal") }
            if expect == .disabled && message != PlaybackError.compatibilityDisabled.localizedDescription {
                throw Failure("Expected compatibility setting guidance")
            }
            if expect != .review { return }
            guard playback.canReviewWithoutAudio else { throw Failure("Missing silent review action") }
            playback.reviewWithoutAudio()
        }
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
        if expect == .silent || expect == .review {
            guard try await item.asset.loadTracks(withMediaType: .audio).isEmpty,
                  playback.reviewingWithoutAudio == (expect == .review) else { throw Failure("Expected no audio") }
        } else {
            try await wait("audio") { item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio } }
        }
        let fps = try await video.load(.nominalFrameRate)
        guard fps > 0, item.duration.isNumeric, item.duration.seconds >= 3 else { throw Failure("Check clip length and frame rate") }
        let layer = AVPlayerLayer(player: player)
        let output = FrameExport.output()
        item.add(output)
        defer { item.remove(output); layer.player = nil }
        try await wait("initial picture") {
            layer.isReadyForDisplay && output.hasNewPixelBuffer(forItemTime: item.currentTime())
        }
        let first = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        if expect == .original, playback.itemSource != .original || playback.localMovie != nil {
            throw Failure("A fixed-size movie left the original playback route")
        }
        if expect == .recovered {
            guard playback.itemSource == .recovered, playback.localMovie != nil,
                  try await video.load(.formatDescriptions).count == 2 else {
                throw Failure("Expected two H.264 configurations")
            }
            // Seeking past a transition is not sufficient. Decode through
            // both size changes and require a fresh picture on either side.
            for change in [3.0, 6.0] {
                playback.seek(to: change - 0.6)
                var before = false
                try await wait("picture across resolution change") {
                    let time = item.currentTime()
                    guard output.hasNewPixelBuffer(forItemTime: time) else { return false }
                    let sample = output.pixelBufferAndDisplayTime(forItemTime: time)
                    let pts = sample.itemTimeForDisplay.seconds
                    guard sample.pixelBuffer != nil, abs(pts - time.seconds) < 0.1 else { return false }
                    if (change - 0.65..<change).contains(pts) { before = true }
                    return before && (change + 0.1...change + 0.8).contains(pts)
                }
            }
        }
        if expect == .interrupted {
            guard playback.itemSource == .recovered, let audio = try await item.asset.loadTracks(withMediaType: .audio).first,
                  try await audio.load(.segments).contains(where: {
                      $0.isEmpty && (0.95...1.05).contains($0.timeMapping.target.duration.seconds)
                  }) else { throw Failure("Expected an AAC gap on the recovered timeline") }
            // The bad IDR and its dependent frames must be absent, with the
            // next IDR still at its original time, not one second earlier.
            let reader = try AVAssetReader(asset: item.asset)
            let provider = reader.outputProvider(for: AVAssetReaderTrackOutput(track: video, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]))
            try reader.start()
            var stamps: [Double] = []
            while let sample = try await provider.next() {
                guard sample.withUnsafeSampleBuffer({ $0.imageBuffer != nil }) else { throw Failure("No decoded picture") }
                stamps.append(sample.presentationTimeStamp.seconds)
            }
            guard reader.status == .completed, stamps.count == 200,
                  (3.94...4.01).contains(stamps[99]), (5.0...5.05).contains(stamps[100]),
                  (8.95...9.01).contains(stamps[199]) else { throw Failure("Expected 200 decoded pictures with a gap at 4 s, got \(stamps.count)") }
            playback.seek(to: 3.6)
            var seenBefore = false
            try await wait("picture after missing keyframe") {
                let t = item.currentTime()
                guard output.hasNewPixelBuffer(forItemTime: t) else { return false }
                let sample = output.pixelBufferAndDisplayTime(forItemTime: t)
                guard sample.pixelBuffer != nil else { return false }
                let time = sample.itemTimeForDisplay.seconds
                if (3.6..<4.0).contains(time) { seenBefore = true }
                return seenBefore && (5.05...5.6).contains(time) && abs(time - t.seconds) < 0.1
            }
        }
        if expect == .alternates {
            guard playback.audioTracks.options.count == 2,
                  playback.subtitles.options.contains(where: { $0.id == .native(0) }) else {
                throw Failure("Expected two playable tracks and one embedded subtitle")
            }
            playback.subtitles.select(.native(0))
            playback.audioTracks.select(1)
        }
        let decoded = playback.localMovie?.decoderRoute
        if let decoded {
            guard playback.routeReason?.contains(decoded.decoderName) == true,
                  playback.itemSource == .decoded(decoded), expect != .system else { throw Failure("Incorrect decoder route") }
        } else if expect == .decoder {
            throw Failure("Expected built-in decoder")
        }
        if let seconds = Int(env["VN_SOAK_SECONDS"] ?? env["VN_AVI_SECONDS"] ?? ""),
           seconds > 0, decoded != nil || env["VN_SOAK_SECONDS"] != nil {
            let anchor = item.currentTime().seconds
            guard anchor + Double(seconds) < item.duration.seconds else { throw Failure("Clip too short for soak") }
            for second in 1...seconds {
                try await wait("continuous playback") {
                    let t = item.currentTime()
                    guard t.seconds >= anchor + Double(second),
                          output.hasNewPixelBuffer(forItemTime: t) else { return false }
                    let frame = output.pixelBufferAndDisplayTime(forItemTime: t)
                    return frame.pixelBuffer != nil && abs(frame.itemTimeForDisplay.seconds - t.seconds) < 0.2
                }
            }
        }

        var seekTimes: [Int] = []
        var targets = [0.78, 0.12].map { $0 * item.duration.seconds }
        if stress { targets.append(item.duration.seconds - 0.7) }
        for target in targets {
            let began = ProcessInfo.processInfo.systemUptime
            playback.skip(target - item.currentTime().seconds)
            try await wait("seek") {
                abs(target - item.currentTime().seconds) < 0.2 && player.timeControlStatus == .playing
            }
            let landed = item.currentTime().seconds
            try await wait("picture after seek") {
                let t = item.currentTime()
                guard t.seconds >= landed + 0.08 && output.hasNewPixelBuffer(forItemTime: t) else { return false }
                let sample = output.pixelBufferAndDisplayTime(forItemTime: t)
                return sample.pixelBuffer != nil && abs(sample.itemTimeForDisplay.seconds - t.seconds) < 0.2
            }
            seekTimes.append(Int((ProcessInfo.processInfo.systemUptime - began) * 1000))
            if expect == .alternates {
                guard playback.audioTracks.selection == 1, playback.subtitles.selection == .native(0) else {
                    throw Failure("Track choice lost on seek")
                }
                for id in [0, 1] {
                    playback.audioTracks.select(id)
                    try await wait("track switch") {
                        playback.audioTracks.selection == id &&
                            item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
                    }
                }
            }
        }
        if stress {
            try await wait("end of playback") { player.timeControlStatus == .paused }
            playback.togglePlaying()
            try await wait("restart at beginning") {
                let t = item.currentTime()
                return t.seconds > 0 && t.seconds < 1 && player.timeControlStatus == .playing &&
                    output.hasNewPixelBuffer(forItemTime: t)
            }
        }
        player.pause()
        try await wait("pause") { player.timeControlStatus == .paused }
        let anchor = CMTime(seconds: 1, preferredTimescale: 600)
        // AVFoundation can display the requested frame without delivering
        // a seek callback after restart. Bound the wait by observed output.
        item.seek(to: anchor, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        try await wait("step anchor") {
            let time = item.currentTime()
            return abs(time.seconds - anchor.seconds) < 0.002 && output.hasNewPixelBuffer(forItemTime: time)
        }
        if decoded != nil {
            guard await playback.captureFrame() != nil else { throw Failure("Frame export") }
        }
        // The interrupted fixture still has a 25 fps cadence near the
        // anchor. Its whole-track average includes one second without video.
        let interval = expect == .interrupted ? 1.0 / 25 : 1 / Double(fps)
        var previous = 0.0
        for direction in (stress ? [0, 1, 1, 1, -1, -1, -1] : [0, 1, -1]) {
            if direction != 0 { playback.stepFrame(direction, whileHeld: { true }) }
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
        if stress {
            // Check decoded pictures while dragging in both directions. The
            // player clock alone can advance even when video output stalls.
            for fraction in [0.72, 0.18] {
                let target = fraction * item.duration.seconds
                playback.previewSeek(to: target)
                try await wait("picture during scrub at \(fraction)") {
                    let time = item.currentTime()
                    guard abs(time.seconds - target) < 0.1, output.hasNewPixelBuffer(forItemTime: time) else { return false }
                    let frame = output.pixelBufferAndDisplayTime(forItemTime: time)
                    return frame.pixelBuffer != nil && abs(frame.itemTimeForDisplay.seconds - target) < interval + 0.08
                }
            }
            playback.seek(to: 1.5)
            try await wait("paused scrub release") {
                abs(item.currentTime().seconds - 1.5) < 0.01 && player.timeControlStatus == .paused
            }
        }
        if env["VN_TIMINGS"] == "1" { print("TIMING ms first", first, "seeks", seekTimes) }
    }
}
