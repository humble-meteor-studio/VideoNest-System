// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CryptoKit

/// Snapshot what the user actually saw. A path is never enough to accept a
/// decision, show a frame or apply a saved time to a newly opened movie.
struct VisualSource: Equatable, Sendable {
    let url: URL
    let identity: String
    let stamp: CacheStamp

    init?(_ url: URL, identity: String) {
        guard let stamp = CacheStamp(url), (try? MediaSelection(url)) != nil else { return nil }
        self.url = url
        self.identity = identity
        self.stamp = stamp
    }

    var current: Bool {
        CacheStamp(url) == stamp && (try? MediaSelection(url)) != nil
    }

    var ordinaryMovie: Bool {
        !MediaQueue.isCamera(url) && !MediaQueue.isAudio(url) && current && ReviewStore.identity(for: url) == identity
    }
}

struct VisualBookmark: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let time: Double
}

/// One small, atomic file per ordinary movie. Keep names and times until the
/// user deletes them. No source path, pictures or 360° views are stored here.
struct VisualBookmarks {
    let source: VisualSource
    let directory: URL

    private struct Record: Codable {
        let stamp: CacheStamp
        let marks: [VisualBookmark]
    }

    private var location: URL {
        let hash = SHA256.hash(data: Data(source.identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "bookmarks-v1/\(hash).json")
    }

    func read() throws -> [VisualBookmark] {
        guard source.ordinaryMovie else { throw MediaMove.MoveError.changed }
        guard FileManager.default.fileExists(atPath: location.path) else { return [] }
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: location))
        return record.stamp == source.stamp && source.ordinaryMovie ? record.marks : []
    }

    func save(_ marks: [VisualBookmark]) throws {
        guard source.ordinaryMovie else { throw MediaMove.MoveError.changed }
        if marks.isEmpty {
            if FileManager.default.fileExists(atPath: location.path) { try FileManager.default.removeItem(at: location) }
            return
        }
        try FileManager.default.createDirectory(at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Record(stamp: source.stamp, marks: marks)).write(to: location, options: .atomic)
    }
}

enum VisualTimeline {
    static func samples(in range: ClosedRange<Double>, count: Int) -> [Double] {
        let length = range.upperBound - range.lowerBound
        guard length > 0, length.isFinite, range.lowerBound >= 0, [12, 24, 48].contains(count) else { return [] }
        let n = Int(min(Double(count), ceil(length * 2)))
        return (0..<n).map { range.lowerBound + Double($0) * (length / Double(n)) }
    }

    static func time(_ seconds: Double, precise: Bool = false) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e10 else { return "–:––" }
        let value = Int(seconds)
        let h = value >= 3600 ? String(format: "%d:", value / 3600) : ""
        let tail = precise ? String(format: ".%03d", Int(seconds * 1000) % 1000) : ""
        return h + String(format: "%02d:%02d", value / 60 % 60, value % 60) + tail
    }
}

/// Each reader is scoped to one file and one visible task. The image
/// generator never connects to a sound device or changes player state.
final class VisualReader: Sendable {
    let source: VisualSource
    let duration: Double
    private let movie: LocalMovie?
    private let asset: AVURLAsset

    private init(source: VisualSource, asset: AVURLAsset, movie: LocalMovie?, duration: Double) {
        self.source = source
        self.asset = asset
        self.movie = movie
        self.duration = duration
    }

    @concurrent static func open(_ source: VisualSource, fallback: Double = 0, compatible: Bool = false) async -> VisualReader? {
        guard source.ordinaryMovie, !Task.isCancelled, let asset = try? SystemInspector.localAsset(source.url) else { return nil }
        var movie: LocalMovie?
        var duration = (try? await asset.load(.duration).seconds) ?? 0
        if compatible, !(duration > 0 && duration.isFinite), PlaybackPolicy().allowRemux,
           !Task.isCancelled, let route = try? await ContainerRoute.identify(source.url) {
            movie = try? await LocalMovie.open(source.url, stamp: source.stamp, route: route, videoOnly: true)
            if let movie { duration = (try? await movie.asset.load(.duration).seconds) ?? 0 }
        }
        if !duration.isFinite || duration <= 0 { duration = fallback }
        guard duration.isFinite, duration > 0, duration < 1e10, source.current, !Task.isCancelled else { return nil }
        return VisualReader(source: source, asset: movie?.asset ?? asset, movie: movie, duration: duration)
    }

    @concurrent func frame(at seconds: Double) async -> CGImage? {
        guard !Task.isCancelled, source.current, seconds >= 0, seconds < duration else { return nil }
        // Each operation owns this generator exclusively. Only the cancellation
        // handler may call cancelAllCGImageGeneration while a request is pending.
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 270)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: seconds, preferredTimescale: 60_000)
        let result = await withTaskCancellationHandler { @Sendable in
            try? await generator.image(at: time)
        } onCancel: { generator.cancelAllCGImageGeneration() }
        guard !Task.isCancelled, source.current else { return nil }
        return result?.image
    }
}
