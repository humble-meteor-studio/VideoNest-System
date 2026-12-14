// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Darwin
import Foundation

/// Advisory file-cache reads for a large original that AVPlayer plays directly.
/// The hints never change the player's time, tolerances or sample selection.
@MainActor
final class SkipReadAhead {
    private let asset: AVURLAsset
    private let stamp: CacheStamp
    private var prediction: Prediction?
    private var work: Task<Void, Never>?
    private var disabled = false

    init?(asset: AVURLAsset, stamp: CacheStamp) {
        guard asset.url.isFileURL, stamp.size > 64 << 20 else { return nil }
        self.asset = asset
        self.stamp = stamp
    }

    deinit { work?.cancel() }

    func cancel() {
        work?.cancel()
        work = nil
        prediction = nil
    }

    func didSkip(forward: Bool) {
        cancel()
        guard !disabled else { return }
        prediction = Prediction(forward: forward, now: .now)
    }

    // Check this cheap gate before querying the player or preferences on a time tick.
    var isPredicting: Bool {
        guard work == nil, let prediction else { return false }
        let now = ContinuousClock.now
        guard now < prediction.expires else {
            self.prediction = nil
            return false
        }
        return now >= prediction.due
    }

    func warm(at time: Double, duration: Double, interval: Double) {
        guard work == nil, let target = prediction?.next(at: time, duration: duration, interval: interval, now: .now) else { return }
        if let prediction, prediction.due >= prediction.expires { self.prediction = nil }
        work = Task(priority: .utility) { [weak self, asset, stamp] in
            let ok = await Self.advise(asset: asset, stamp: stamp, target: target, duration: duration)
            guard !Task.isCancelled, let self else { return }
            work = nil
            if !ok { disabled = true; prediction = nil }
        }
    }

    /// Wait for a burst to settle. At most three hints per burst, none during ordinary viewing.
    struct Prediction {
        let forward: Bool
        private(set) var due: ContinuousClock.Instant
        let expires: ContinuousClock.Instant

        init(forward: Bool, now: ContinuousClock.Instant) {
            self.forward = forward
            due = now + .milliseconds(150)
            expires = now + .seconds(3)
        }

        mutating func next(at time: Double, duration: Double, interval: Double, now: ContinuousClock.Instant) -> Double? {
            guard now >= due, now < expires else { return nil }
            due = now + .seconds(1)
            let target = time + (forward ? interval : -interval)
            guard time >= 0, time < duration, duration.isFinite, interval > 0,
                  target >= 0, target < duration else { return nil }
            return target
        }
    }

    /// MPEG packets are interleaved. Their sample cursors often report offset -1.
    /// A time estimate is sufficient for a cache hint, never for a seek.
    nonisolated static func window(size: Int64, duration: Double, target: Double, indexed: Int64?) -> Range<Int64>? {
        guard size > 0, duration.isFinite, target >= 0, target < duration else { return nil }
        let bytesPerSecond = Double(size) / duration
        let count = Int64(min(Double(1 << 20), max(Double(128 << 10), bytesPerSecond * 1.5)))
        guard let offset = indexed ?? Int64(exactly: (target * bytesPerSecond).rounded(.down)),
              offset >= 0, offset < size else { return nil }
        let start = max(0, offset - (indexed == nil ? count / 2 : 0))
        return start..<(start + min(count, size - start))
    }

    @concurrent static func advise(asset: AVURLAsset, stamp: CacheStamp, target: Double, duration: Double) async -> Bool {
        let url = asset.url
        guard !Task.isCancelled, url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey]),
              info.volumeIsLocal == true, info.isUbiquitousItem != true else { return false }
        var st = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return fstatat(AT_FDCWD, path, &st, AT_SYMLINK_NOFOLLOW) == 0
        }), st.st_mode & S_IFMT == S_IFREG, st.st_flags & UInt32(SF_DATALESS) == 0,
            CacheStamp(st) == stamp else { return false }

        var indexed: Int64?
        switch url.pathExtension.lowercased() {
        case "ts", "mts", "m2ts", "mpegts", "mpeg", "mpg", "vob":
            break
        default:
            // Only consult the active asset's existing sample table. Bound the
            // walk to the preceding sync sample and never open a referenced URL.
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  (try? await track.load(.canProvideSampleCursors)) == true, !Task.isCancelled,
                  let cursor = track.makeSampleCursor(presentationTimeStamp: CMTime(seconds: target, preferredTimescale: 600)) else { return false }
            for _ in 0..<48 {
                if Task.isCancelled { return false }
                if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue || cursor.stepInDecodeOrder(byCount: -1) != -1 { break }
            }
            if let source = cursor.currentChunkStorageURL, source != url { return false }
            indexed = cursor.currentSampleStorageRange.offset
        }
        guard !Task.isCancelled, let range = window(size: stamp.size, duration: duration, target: target, indexed: indexed) else { return false }
        let fd = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard fstat(fd, &st) == 0, CacheStamp(st) == stamp, !Task.isCancelled else { return false }
        var hint = radvisory(ra_offset: range.lowerBound, ra_count: Int32(range.count))
        return fcntl(fd, F_RDADVISE, &hint) == 0
    }
}
