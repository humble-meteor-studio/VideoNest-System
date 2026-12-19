// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation
import CryptoKit

@main @MainActor
enum HEVCChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ value: String) { description = value }
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let playback = Playback()
        playback.player.isMuted = true
        do {
            let clips = ["main8", "main10", "silent"].map { folder.appendingPathComponent($0 + ".mkv") }
            let stamps = clips.map { CacheStamp($0) }
            for url in clips {
                try await check(playback, url)
            }
            if ProcessInfo.processInfo.environment["VN_EXTENDED"] == "1" {
                try await checkDelayedAudio(playback, folder.appendingPathComponent("delayed.mkv"))
            }
            // Replace pending seeks and in-flight opens without waiting for them to finish.
            for i in 0..<12 {
                playback.engine.hevc?.seek(to: 9)
                playback.open([clips[i % clips.count]], expandSingle: false)
                try await Task.sleep(for: .milliseconds([0, 5, 25, 100][i % 4]))
            }
            playback.open([clips[1]], expandSingle: false)
            try await wait(playback, "recovery after switches") {
                guard playback.activeFile == clips[1], playback.phase == .ready,
                      let session = playback.engine.hevc, let image = session.image else { return false }
                return session.isPlaying && session.currentTime > 0.4 && session.audioTime != nil &&
                    CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            }
            playback.engine.hevc?.seek(to: 10)
            await playback.shutdown()
            guard playback.phase == .empty, playback.engine.hevc == nil, playback.player.currentItem == nil,
                  clips.map({ CacheStamp($0) }) == stamps else { throw Failure("Cleanup or input preservation") }
            print("PASS rapid file switches, recovery, cancellation and source preservation")
        } catch {
            print("FAIL", playback.activeFile?.lastPathComponent ?? "open", error)
            await playback.shutdown()
            exit(1)
        }
    }

    static func wait(_ playback: Playback, _ reason: String, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done() {
            if case .failed(let reason) = playback.phase { throw Failure(reason) }
            guard ContinuousClock.now < deadline else {
                throw Failure("Timeout waiting for " + reason + ", picture PTS " +
                              String(playback.engine.hevc?.pictureTime ?? -1))
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func check(_ playback: Playback, _ url: URL) async throws {
        let audio = url.lastPathComponent != "silent.mkv"
        let hashes = try String(contentsOf: url.deletingPathExtension().appendingPathExtension("hash"), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }.map { String($0.suffix(64)) }
        let index = try HEVCIndex.read(url, videoOnly: false)
        guard hashes.count == 300, index.video.count == 300, let first = index.video.first,
              index.presentationOrder != Array(index.video.indices), index.audio.isEmpty != audio,
              abs(first.pts - (audio ? 21_333_333 : 0)) <= 1_000_000 else { throw Failure("Fixture timing") }
        let start = Double(first.pts) / 1e9
        playback.open([url], expandSingle: false)
        try await wait(playback, "start") {
            playback.activeFile == url && playback.phase == .ready && playback.engine.hevc?.isPlaying == true &&
                (playback.engine.hevc?.pictureTime ?? -1) > 0.15
        }
        guard let session = playback.engine.hevc, playback.engine.itemSource == .hevc, session.muted,
              playback.player.currentItem == nil, !playback.isPaused,
              abs(session.duration - 12) < 0.06 else { throw Failure("Expected direct MKV playback") }

        // Compare presented timestamps to the audio renderer's timebase, not wall time.
        // Require continuing audio submission as well. This does not measure speaker latency.
        var maxDelta = 0.0
        func sample(_ span: Double) async throws {
            let anchor = session.currentTime
            let deadline = ContinuousClock.now + .seconds(span + 2)
            var seen = Set<Double>()
            while session.currentTime < anchor + span {
                guard ContinuousClock.now < deadline, session.isPlaying, let pts = session.pictureTime,
                      session.image != nil else { throw Failure("Playback stalled") }
                seen.insert(pts)
                if audio {
                    guard let clock = session.audioTime, let submitted = session.audioEnqueuedThrough,
                          submitted >= clock - 0.025, submitted <= session.duration + 0.05 else {
                        throw Failure("AAC clock \(session.audioTime ?? -1), last submitted end \(session.audioEnqueuedThrough ?? -1), picture \(pts)")
                    }
                    maxDelta = max(maxDelta, abs(clock - pts))
                    guard maxDelta < 0.1 else { throw Failure("Audio and picture drifted by \(maxDelta) s") }
                } else if session.audioTime != nil || session.audioEnqueuedThrough != nil {
                    throw Failure("Unexpected audio on a silent clip")
                }
                try await Task.sleep(for: .milliseconds(12))
            }
            guard Double(seen.count) >= 16 * span else { throw Failure("Too few distinct pictures") }
        }
        try await sample(2.0)
        for offset in [5.0, -4.0] {
            let target = session.currentTime + offset
            playback.skip(offset)
            try await wait(playback, "playing skip") {
                session.isPlaying && (!audio || session.audioEnqueuedThrough != nil) &&
                    abs(session.currentTime - target) < 0.2 &&
                    abs((session.pictureTime ?? -1) - target) < 0.2
            }
            if audio {
                guard let first = session.audioEnqueuedFrom, abs(first - target) < 0.025 else {
                    throw Failure("First AAC packet after skip missed the target")
                }
            }
            try await sample(0.65)
        }
        playback.togglePlaying()
        try await wait(playback, "pause") { playback.isPaused && !session.isPlaying }
        func verify(_ number: Int) async throws {
            let pts = start + Double(number) / 25
            try await wait(playback, "paused frame \(number)") { abs((session.pictureTime ?? -1) - pts) < 0.001 }
            guard playback.isPaused, let image = session.image, try digest(image) == hashes[number] else {
                throw Failure("Picture differs from reference frame \(number)")
            }
        }
        // Cross a keyframe boundary and check B-pictures against an independent decode.
        session.seek(to: start + 149.0 / 25)
        try await verify(149)
        var frame = 149
        for direction in [1, 1, 1, -1, -1, -1, -1] {
            guard playback.canStepFrame(direction) else { throw Failure("Cannot step") }
            playback.stepFrame(direction)
            frame += direction
            try await verify(frame)
        }
        for destination in [275, 10, 193, 26] { session.seek(to: start + Double(destination) / 25) }
        try await verify(26)
        playback.togglePlaying()
        try await wait(playback, "resume") { session.isPlaying && session.currentTime > 1.2 }
        try await sample(0.65)
        session.seek(to: session.duration - 0.35)
        try await wait(playback, "end") { playback.isPaused && session.currentTime >= session.duration - 0.05 }
        playback.togglePlaying()
        try await wait(playback, "restart") { session.isPlaying && session.currentTime > 0.15 && session.currentTime < 1 }
        try await sample(0.4)
        print("PASS", url.lastPathComponent, "skips, exact frame steps, rapid seeks, resume and restart",
              audio ? "max A/V clock delta \(Int((maxDelta * 1000).rounded())) ms" : "no audio")
    }

    static func checkDelayedAudio(_ playback: Playback, _ url: URL) async throws {
        playback.open([url], expandSingle: false)
        try await wait(playback, "delayed AAC") {
            playback.activeFile == url && playback.phase == .ready && playback.engine.hevc?.audioEnqueuedFrom != nil
        }
        // The 320 ms offset includes one AAC packet (1024 samples) of encoder priming.
        let expected = 0.32 - 1024.0 / 48_000
        guard let session = playback.engine.hevc, let first = session.audioEnqueuedFrom,
              abs(first - expected) < 0.001 else { throw Failure("Initial AAC offset lost") }
        let deadline = ContinuousClock.now + .seconds(65)
        var maxDelta = 0.0
        while session.currentTime < 60 {
            guard ContinuousClock.now < deadline, session.isPlaying, let pts = session.pictureTime,
                  let clock = session.audioTime, let end = session.audioEnqueuedThrough,
                  end >= clock - 0.025 else { throw Failure("Continuous AAC playback stalled") }
            maxDelta = max(maxDelta, abs(clock - pts))
            guard pts <= clock + 0.005 else {
                throw Failure("Picture ran ahead of the media clock: PTS \(pts), clock \(clock)")
            }
            guard maxDelta < 0.1 else { throw Failure("Delayed AAC drifted by \(maxDelta) s") }
            try await Task.sleep(for: .milliseconds(20))
        }
        session.seek(to: 0.1)
        try await wait(playback, "AAC offset after rewind") {
            guard let from = session.audioEnqueuedFrom else { return false }
            return abs(from - expected) < 0.001 && session.currentTime > 0.5 && session.currentTime < 1
        }
        print("PASS 60 s delayed AAC, first packet \(first) s, max A/V clock delta \(Int((maxDelta * 1000).rounded())) ms")
    }

    // Hash only the active luma samples. P010 stores each 10-bit value in the high bits.
    static func digest(_ image: CVPixelBuffer) throws -> String {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { throw Failure("lock picture") }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { throw Failure("missing luma plane") }
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let width = CVPixelBufferGetWidth(image)
        let tenBit = CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        var hash = SHA256()
        for row in 0..<CVPixelBufferGetHeight(image) {
            let line = base.advanced(by: row * bytes)
            if tenBit {
                let pixels = UnsafeBufferPointer(start: line.assumingMemoryBound(to: UInt16.self), count: width)
                let y = pixels.map { $0 >> 6 }
                y.withUnsafeBytes { hash.update(bufferPointer: $0) }
            } else {
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: line, count: width))
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
