// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import VideoToolbox

/// Identify the container when the original cannot play in full.
/// Legacy archives often have misleading extensions. Do not retry by extension.
enum ContainerRoute: String, Sendable {
    case matroska, avi, asf

    var outputExtension: String { self == .matroska ? "mp4" : "mov" }

    @concurrent static func identify(_ url: URL) async throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL, !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw PlaybackError.unsupported }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PlaybackError.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw PlaybackError.unavailable }
        var bytes = Data(count: 16)
        guard bytes.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, $0.count, 0) }) == 16 else {
            throw PlaybackError.unsupported
        }
        if bytes.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) { return .matroska }
        if bytes.starts(with: "RIFF".utf8), bytes[8..<12].elementsEqual("AVI ".utf8) { return .avi }
        if ASFContainer.matches(bytes) { return .asf }
        throw PlaybackError.unsupported
    }

    func prepare(_ source: URL, copy: PlaybackCopy, videoOnly: Bool,
                 onPreview: @escaping @Sendable (PlaybackCoordinator.ItemSource) async -> Void) async throws -> PlaybackCoordinator.ItemSource {
        if videoOnly && self == .avi { throw PlaybackError.unsupported }
        let preview: @Sendable () async -> Void = { await onPreview(.repackaged) }
        switch self {
        case .matroska:
            try await SystemRemux.copy(source, to: copy.url, videoOnly: videoOnly, previewURL: copy.previewURL, onPreview: preview)
        case .avi:
            try await AVIContainer.copy(source, to: copy.url, previewURL: copy.previewURL, onPreview: preview)
        case .asf:
            try await ASFContainer.copy(source, to: copy.url, videoOnly: videoOnly, previewURL: copy.previewURL, onPreview: preview)
        }
        return .repackaged
    }
}

/// One private directory per open. The writer and playback session share its lifetime.
final class PlaybackCopy: Sendable {
    private let directory: URL
    let url: URL
    let previewURL: URL

    init(route: ContainerRoute) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoNest-System-" + UUID().uuidString, isDirectory: true)
        previewURL = directory.appendingPathComponent("Preview." + route.outputExtension)
        url = directory.appendingPathComponent("Playback." + route.outputExtension)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
enum SystemPlaybackEngine {
    // AVFoundation does not automatically request the supplemental VP9 decoder.
    private static let registerVP9: Void = VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)

    static func playableAsset(_ url: URL, audioOnly: Bool) async throws -> AVURLAsset {
        try await prepare(url, audioOnly: audioOnly, recoveryStamp: nil).asset
    }

    /// The sample tables can be readable even when a bad avcC profile makes
    /// AVFoundation reject the track. Try the virtual index before isPlayable.
    /// Callers opening prepared copies or retrying the original never recurse.
    static func prepare(_ url: URL, audioOnly: Bool, recoveryStamp: CacheStamp?) async throws
        -> (asset: AVURLAsset, recovery: LocalMovie?) {
        // Raw DV and MPEG elementary streams can claim readiness without advancing.
        let file = try await SystemInspector.playbackHeader(url)
        try Task.checkCancellation()
        if file.header == .other && ["dv", "m2v"].contains(url.pathExtension.lowercased()) {
            throw PlaybackError.unsupported
        }
        if file.preciseTiming {
            let indexed = SystemInspector.asset(url, header: file.header, precise: true)
            do {
                _ = try await validate(indexed, audioOnly: audioOnly)
                let duration = try await indexed.load(.duration)
                try Task.checkCancellation()
                if duration.isNumeric && duration > .zero { return (indexed, nil) }
            } catch {
                // Incomplete captures may only play with the default index.
                try Task.checkCancellation()
            }
        }
        let asset = SystemInspector.asset(url, header: file.header)
        if !audioOnly, let recoveryStamp,
           let movie = try? await AVCRecovery.open(asset, stamp: recoveryStamp) {
            if let recovered = try? await validate(movie.asset, audioOnly: false) {
                return (recovered, movie)
            }
            movie.close()
        }
        try Task.checkCancellation()
        return (try await validate(asset, audioOnly: audioOnly), nil)
    }

    static func validate(_ asset: AVURLAsset, audioOnly: Bool) async throws -> AVURLAsset {
        _ = registerVP9
        guard try await asset.load(.isPlayable) else { throw PlaybackError.unsupported }
        try Task.checkCancellation()
        let audio = try await asset.loadTracks(withMediaType: .audio)
        if audioOnly && audio.isEmpty { throw PlaybackError.unsupported }
        for track in audio {
            guard try await track.load(.isPlayable) else { throw PlaybackError.unsupported }
        }
        if !audioOnly {
            guard let video = try await asset.loadTracks(withMediaType: .video).first,
                  try await video.load(.isPlayable) else { throw PlaybackError.unsupported }
        }
        try Task.checkCancellation()
        return asset
    }
}

enum SystemStorage {
    static let folder = Bundle.main.bundleIdentifier == "app.humblemeteor.videonest.system"
        ? "VideoNest System 3" : "VideoNest System 3 RC"
}
