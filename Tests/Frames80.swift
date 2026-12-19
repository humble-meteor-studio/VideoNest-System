// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine
@testable import PlayerCore

/// Count decoded, identifiable frames published to the UI. No display link,
/// app window, microphone or speaker. This cannot measure actual scan-out.
@main @MainActor enum Frames80 {
    struct Issue: Error { let message: String }
    static let interval = 5..<55
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static var label: String { CommandLine.arguments[1] }

    static func main() async {
        do {
            try await studio()
            try await watch()
        } catch { print("FAIL", label, error); exit(1) }
    }

    static func report(_ format: String, _ ids: [Int], _ timestamps: [Double], open: Double?) throws {
        let expected = Array(interval)
        let received = ids.filter { interval.contains($0) }
        let missing = expected.filter { !received.contains($0) }
        let duplicates = received.count - Set(received).count
        let reversed = zip(received, received.dropFirst()).filter { $0 > $1 }.count
        print("IDS", label, format, ids)
        print("ELAPSED_MS", label, format, timestamps.map { String(format: "%.2f", $0) }.joined(separator: ","))
        print("MISSING", label, format, missing)
        print("RESULT", label, format, expected.count, Set(received).count, missing.count, duplicates, reversed,
              open.map { String(format: "%.3f", $0) } ?? "-")
        try check(!received.isEmpty && duplicates == 0 && reversed == 0, "Invalid frame order or empty sample")
    }
    static func check(_ condition: Bool, _ why: String) throws {
        guard condition else { throw Issue(message: why) }
    }
    static func ms(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    static func readID(_ sample: (Int) -> UInt8) -> Int {
        var value = 0
        for bit in 0..<7 where sample(128 * bit + 64) > 128 { value |= 1 << bit }
        return value
    }
    static func studio() async throws {
        let source = try await NLEImport.scan(root.appendingPathComponent("h264.mov"))
        let tick = NLETime.scale / 25
        let seq = NLESequence(name: "Frames", settings: .init(width: 896, height: 504), tracks: [
            .init(name: "V", kind: .video, clips: [.init(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 60*tick)]),
            .init(name: "A", kind: .audio, clips: [.init(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 60*tick)])
        ])
        let project = NLEProject(sources: [source], sequences: [seq])
        let preview = NLEPlayback()
        preview.muted = true
        defer { preview.shutdown() }
        preview.load(project, sequenceID: seq.id, at: 0)
        let deadline = ContinuousClock.now + .seconds(8)
        while preview.frame == nil {
            try check(preview.error == nil && .now < deadline, "Studio load timeout")
            try await Task.sleep(for: .milliseconds(2))
        }
        var frames = [Int](), times = [Double](), invalid = false
        let start = DispatchTime.now().uptimeNanoseconds
        let token = preview.$position.dropFirst().sink { point in
            guard let frame = preview.frame, let data = frame.dataProvider?.data,
                  let bytes = CFDataGetBytePtr(data), frame.bitsPerPixel == 32, frame.width == 896 else {
                invalid = true; return
            }
            defer { withExtendedLifetime(data) {} }
            let id = readID { bytes[$0 * 4 + 1] }
            if id != Int(point / tick) { invalid = true }
            frames.append(id)
            times.append(ms(start))
        }
        defer { token.cancel() }
        preview.play(rate: 1)
        while preview.playing {
            try check(.now < deadline, "Studio playback timeout")
            try await Task.sleep(for: .milliseconds(5))
        }
        try check(!invalid && preview.error == nil && preview.audioThrough == 60*tick,
                  preview.error ?? "Studio pixel ID or audio check")
        try report("Studio-H264", frames, times, open: nil)
    }

    static func watch() async throws {
        PlayerPreferences.registerDefaults()
        let engine = PlaybackCoordinator()
        engine.player.isMuted = true
        var token: AnyCancellable?
        var frames = [Int](), times = [Double](), first: Double?, invalid = false
        let url = root.appendingPathComponent("hevc.mkv")
        var start = DispatchTime.now().uptimeNanoseconds
        let session = engine.$hevc.sink { player in
            guard let player else { return }
            token = player.$image.sink { image in
                guard let image else { return }
                let elapsed = ms(start)
                if first == nil { first = elapsed }
                guard CVPixelBufferGetWidth(image) == 896, CVPixelBufferGetPlaneCount(image) == 2,
                      CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                      CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else {
                    invalid = true; return
                }
                defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
                guard let bytes = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt8.self)
                else { invalid = true; return }
                frames.append(readID { bytes[$0] })
                times.append(elapsed)
            }
        }
        defer { session.cancel(); token?.cancel(); engine.close() }
        start = DispatchTime.now().uptimeNanoseconds
        engine.open(url)
        let deadline = ContinuousClock.now + .seconds(8)
        while !invalid && (engine.hevc?.currentTime ?? 0) < 2.30 {
            if case let .failed(reason) = engine.phase { throw Issue(message: reason) }
            try check(.now < deadline, "MKV startup or playback timeout")
            try await Task.sleep(for: .milliseconds(4))
        }
        try check(!invalid && engine.hevc?.muted == true && first != nil, "MKV format or first frame unavailable")
        try report("Watch-HEVC-MKV", frames, times, open: first)
        await engine.shutdown()
    }
}
