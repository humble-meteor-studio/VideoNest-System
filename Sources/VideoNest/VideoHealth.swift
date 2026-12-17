// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Darwin

enum VideoHealthStatus: String, Sendable, CaseIterable {
    case healthy = "Healthy"
    case recoverable = "Recoverable"
    case partiallyRecoverable = "Partially recoverable"
    case damaged = "Damaged"
    case unsupported = "Unsupported"
    case unchecked = "Unchecked"
}

extension RepairSummary {
    var recoveryStatus: VideoHealthStatus {
        skippedFrames > 0 || audioTimingRepaired ? .partiallyRecoverable : .recoverable
    }
    var recoveryTitle: String {
        recoveryStatus == .partiallyRecoverable ? "Partial recovery" : "Video recovered"
    }
}

struct VideoHealthResult: Sendable {
    let status: VideoHealthStatus
    let detail: String
    let damage: [ClosedRange<Double>]
    let repair: RepairSummary?

    fileprivate static func report(_ status: VideoHealthStatus, _ detail: String,
                                   repair: RepairSummary? = nil) -> Self {
        Self(status: status, detail: detail, damage: repair?.damage ?? [], repair: repair)
    }
}

/// A manual, read-only scan. Unknown formats and unavailable decoders are
/// inconclusive. Only evidence from the media itself should flag damage.
enum VideoHealth {
    @concurrent static func check(_ url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in })
        async throws -> VideoHealthResult {
        try Task.checkCancellation()
        progress(0)
        try Task.checkCancellation()
        let result: VideoHealthResult
        do {
            var info = stat()
            guard url.isFileURL, !url.path.utf8.contains(0),
                  url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
                  lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
            let stamp = CacheStamp(info)
            let file = try SystemInspector.Header.probeFile(url)
            let scan = try await inspect(url, file: file, stamp: stamp, progress: progress)
            result = CacheStamp(url) == stamp ? scan : .report(.unchecked, "The file changed during the check. Try again.")
        } catch {
            result = .report(.unchecked, "Could not read the file. Check its location and permissions.")
        }
        try Task.checkCancellation()
        progress(1)
        return result
    }

    private static let unsupported = VideoHealthResult.report(.unsupported,
        "This check cannot decode all the required tracks. Playback may still work.")

    private static func inspect(_ url: URL, file: SystemInspector.FileProbe, stamp: CacheStamp,
                                progress: @escaping @Sendable (Double) -> Void) async throws -> VideoHealthResult {
        guard file.size > 0 else { return .report(.damaged, "The file is empty. There is no video to recover.") }
        guard url.pathExtension.lowercased() != "insv" else { return unsupported }
        if file.header == .mp4 || file.header == .quickTime, try truncated(url, size: file.size) {
            return .report(.damaged, "The file ends before its declared data does. Try obtaining a complete copy.")
        }
        let asset = SystemInspector.asset(url, header: file.header, precise: file.preciseTiming)
        if let movie = try? await AVCRecovery.open(asset, stamp: stamp), let summary = movie.repairSummary {
            defer { movie.close() }
            do {
                try await RepairVerification.decode(movie.asset, summary: summary, progress: progress)
                return .report(summary.recoveryStatus,
                               "Verified the proposed repair. " + summary.description, repair: summary)
            } catch {
                try Task.checkCancellation()
                return .report(.unchecked, "A possible repair was found, but the corrected tracks could not be verified.")
            }
        }
        try Task.checkCancellation()
        do {
            if (try? await SystemPlaybackEngine.validate(asset, audioOnly: false)) == nil,
               let route = try? await ContainerRoute.identify(url) {
                guard PlaybackPolicy().allowRemux,
                      let movie = try? await LocalMovie.open(url, stamp: stamp, route: route, videoOnly: false)
                else { return unsupported }
                defer { movie.close() }
                try await RepairVerification.decode(movie.asset, progress: progress)
                return .report(.healthy, "No decoding errors found in the compatibility playback tracks.")
            }
            try await RepairVerification.decode(asset, progress: progress)
            return .report(.healthy, "The video and all available audio tracks decoded without reported errors.")
        } catch RepairVerification.Failure.interrupted {
            return .report(.damaged, "Decoding stopped partway through a track. No verified repair is available.")
        } catch let error as AVError where error.code == .decodeFailed {
            // A missing decoder or hardware service can fail on the very
            // first sample even for known-good files.
            return .report(.unchecked, "The decoder could not start. Try closing other players and check again.")
        } catch is CocoaError {
            throw CocoaError(.fileReadUnknown)
        } catch {
            try Task.checkCancellation()
            return unsupported
        }
    }

    /// Check box lengths only in a recognized MP4 or QuickTime file. A file
    /// cut short inside mdat can otherwise appear to decode to completion.
    private static func truncated(_ url: URL, size: Int64) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset: Int64 = 0
        for _ in 0..<128 {
            if size - offset < 8 { break }
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(offset))
            let count = Int(min(16, size - offset))
            guard let box = try handle.read(upToCount: count), box.count == count else { throw CocoaError(.fileReadUnknown) }
            var length = box.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            if length == 0 { break }
            if length == 1 {
                guard count == 16 else { return true }
                length = box.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                if length < 16 { break }
            }
            if length < 8 { break }
            if length > UInt64(size - offset) { return true }
            offset += Int64(length)
        }
        return false
    }
}
