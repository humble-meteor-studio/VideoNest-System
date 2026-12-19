// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main @MainActor enum WaveformChecks {
    struct Failure: Error { let message: String }

    static func main() async {
        do { try await run(); print("PASS") }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let scale = NLETime.scale
        let file = URL(fileURLWithPath: "hour.mov")
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let seconds = try await asset.load(.duration).seconds
        guard seconds == 3600, try await asset.loadTracks(withMediaType: .audio).count == 2,
              try await asset.loadTracks(withMediaType: .video).count == 1 else { throw Failure(message: "fixture") }
        let source = NLESource(url: file, duration: scale * 3600)
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let cache = NLEWaveformCache(byteLimit: 16 << 20)
        let visible = Int64(0)..<source.duration
        var updates: [NLEWaveformCache.Progress] = []
        let start = ProcessInfo.processInfo.systemUptime
        async let concurrent = cache.peaks(for: source, clip: clip, visible: visible, columns: 3600)
        let all = try await cache.peaks(for: source, clip: clip, visible: visible, columns: 3600) { updates.append($0) }
        let second = try await concurrent
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let bytes = await cache.cachedBytes
        guard all == second, all.count == 3600, all.allSatisfy({ (0.49...0.51).contains($0) }),
              await cache.scans == 1, bytes == 14_400_000, updates.last?.fraction == 1,
              updates.last?.estimatedBytes == bytes else { throw Failure(message: "coalescing or peak") }
        print("PASS source_sec", seconds, "first_sec", elapsed, "bytes", bytes, "progress_events", updates.count)
        let began = ProcessInfo.processInfo.systemUptime
        for i in 0..<20 {
            let from = Int64(127 * i) * scale
            let offset = Int64(i) * scale
            let duration = Int64(i.isMultiple(of: 2) ? 1 : 2) * scale
            let edit = NLEClip(sourceID: source.id, start: offset, sourceIn: from,
                               sourceOut: from + scale, duration: duration, gain: 0.5)
            let peaks = try await cache.peaks(for: source, clip: edit,
                                               visible: offset..<(offset + 2 * duration), columns: 1600)
            guard peaks[100] > 0.24, peaks[100] <= 0.26,
                  peaks[600...].allSatisfy({ $0 == 0 }) else { throw Failure(message: "zoom, gain or gap") }
        }
        let scans = await cache.scans
        guard scans == 1 else { throw Failure(message: "redecoded after edit") }
        print("PASS edits 20 columns 1600 sec", ProcessInfo.processInfo.systemUptime - began, "total_scans", scans)
        var interrupted: Task<[Float], Error>?
        interrupted = Task {
            try await cache.peaks(for: source, clip: clip, visible: visible, columns: 90, trackIndex: 1) { p in
                if p.fraction > 0 { interrupted?.cancel() }
            }
        }
        do {
            _ = try await interrupted!.value
            throw Failure(message: "cancellation ignored")
        } catch is CancellationError { print("PASS cancelled during scan") }
        let silent = try await cache.peaks(for: source, clip: clip, visible: visible, columns: 90, trackIndex: 1)
        guard silent.allSatisfy({ $0 == 0 }), await cache.scans == 3, await cache.cachedBytes == bytes
        else { throw Failure(message: "track isolation or eviction") }
        await cache.retain(sources: [])
        guard await cache.cachedBytes == 0 else { throw Failure(message: "retained data") }
        print("PASS independent track, retry, bounded eviction and release")
    }
}
