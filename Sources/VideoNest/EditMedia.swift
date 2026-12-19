// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Scoped to one editor. Timelines, project files and export checks keep the
/// original URL. Only the local AVFoundation inputs use these private copies.
@MainActor final class EditMedia {
    nonisolated static let nativeExtensions: Set<String> = ["mov", "mp4", "m4v"]
    nonisolated static let compatibilityExtensions: Set<String> = ["mkv", "webm", "avi", "asf", "wmv"]

    private struct Input {
        let identity: MediaIdentity
        let staging: MovieDestination?
        let preparedIdentity: MediaIdentity?

        func verify(_ url: URL) throws {
            guard (try? MediaIdentity(url)) == identity else { throw ClipExport.Failure.changed }
            if let staging {
                guard let preparedIdentity, (try? MediaIdentity(staging.temporary)) == preparedIdentity else {
                    throw ClipExport.Failure.changed
                }
            }
        }
    }

    private var inputs: [URL: Input] = [:]
    var preparedURLs: [URL: URL] { inputs.compactMapValues { $0.staging?.temporary } }

    func original(for prepared: URL) -> URL {
        inputs.first { $0.value.staging?.temporary == prepared }?.key ?? prepared
    }

    func checkSources(_ active: Set<URL>? = nil) throws {
        for (url, input) in inputs where active?.contains(url) != false { try input.verify(url) }
    }

    nonisolated private static func local(_ file: URL) -> Bool {
        file.isFileURL && !file.hasDirectoryPath && !file.path.utf8.contains(0) &&
            (file.host().map { $0.isEmpty || $0 == "localhost" } ?? true)
    }

    nonisolated static func supportsReference(_ file: URL) -> Bool {
        guard local(file) else { return false }
        let ext = file.pathExtension.lowercased()
        return nativeExtensions.contains(ext) || compatibilityExtensions.contains(ext)
    }

    nonisolated static func accepts(_ file: URL) -> Bool {
        guard local(file) else { return false }
        let ext = file.pathExtension.lowercased()
        return nativeExtensions.contains(ext) || (compatibilityExtensions.contains(ext) && PlaybackPolicy().allowRemux)
    }

    func prepare(_ url: URL) async throws -> URL {
        try Task.checkCancellation()
        guard Self.local(url) else { throw ClipExport.Failure.unsupported }
        let ext = url.pathExtension.lowercased()
        let native = Self.nativeExtensions.contains(ext)
        guard native || Self.compatibilityExtensions.contains(ext) else { throw ClipExport.Failure.unsupported }
        guard native || PlaybackPolicy().allowRemux else { throw PlaybackError.compatibilityDisabled }
        if let prior = inputs[url] {
            try prior.verify(url)
            return prior.staging?.temporary ?? url
        }
        let source = try MediaIdentity(url)
        if native {
            inputs[url] = Input(identity: source, staging: nil, preparedIdentity: nil)
            return url
        }

        let route = try await ContainerRoute.identify(url)
        guard (route == .matroska && ["mkv", "webm"].contains(ext)) ||
              (route == .avi && ext == "avi") ||
              (route == .asf && ["asf", "wmv"].contains(ext)) else {
            throw ClipExport.Failure("The file extension does not match the video container.")
        }
        // MovieDestination uses an exclusive 0700 directory and unlinks only
        // its own staging leaf on release. No name is ever published here.
        let name = UUID().uuidString + "." + route.outputExtension
        let staging = try MovieDestination(FileManager.default.temporaryDirectory.appendingPathComponent(name),
                                           extension: route.outputExtension)
        let file = staging.temporary
        do {
            switch route {
            case .matroska:
                try await SystemRemux.copy(url, to: file, requireAllTracks: true)
            case .avi:
                try await AVIContainer.copy(url, to: file)
            case .asf:
                try await ASFContainer.copy(url, to: file, videoOnly: false)
            }
        } catch {
            try Task.checkCancellation()
            guard (try? MediaIdentity(url)) == source else { throw ClipExport.Failure.changed }
            switch error {
            case SystemRemux.UnsupportedTrack.hevc:
                throw ClipExport.Failure("HEVC in MKV is playback only. Use a compatible MP4 or MOV for editing.")
            case SystemRemux.UnsupportedTrack.vp8:
                throw ClipExport.Failure("The editor cannot prepare VP8 video. Use a compatible MP4 or MOV copy.")
            case SystemRemux.UnsupportedTrack.audio(let codec):
                throw ClipExport.Failure("Editing would omit a \(codec) audio track. Use a copy with compatible audio.")
            case ASFContainer.Failure.unsupportedAudio:
                throw ClipExport.Failure("Editing would omit a Windows Media audio track. Use a copy with compatible audio.")
            case is SystemRemux.TrackLoss:
                throw error
            default:
                throw ClipExport.Failure("VideoNest cannot prepare every track for editing. " + error.localizedDescription)
            }
        }
        try staging.seal()
        let input = Input(identity: source, staging: staging, preparedIdentity: try MediaIdentity(file))
        try input.verify(url)
        try await Self.validate(file)
        try Task.checkCancellation()
        try input.verify(url)
        // Another prepare call may have completed while validating. Never
        // release a copy already handed to a player or an export plan.
        if let prior = inputs[url] {
            try prior.verify(url)
            return prior.staging?.temporary ?? url
        }
        inputs[url] = input
        return file
    }

    private static func validate(_ url: URL) async throws {
        let asset = ClipExport.localAsset(url)
        // Also registers the supplemental system VP9 decoder. Unlike ordinary
        // playback we cannot ignore unsupported alternate audio or text.
        _ = try await SystemPlaybackEngine.validate(asset, audioOnly: false)
        let (tracks, duration, composable, protected) = try await asset.load(.tracks, .duration, .isComposable,
                                                                             .hasProtectedContent)
        guard composable, !protected, duration.isNumeric, duration > .zero,
              tracks.count(where: { $0.mediaType == .video }) == 1 else {
            throw ClipExport.Failure("macOS cannot edit this video without losing a track.")
        }
        for track in tracks {
            try Task.checkCancellation()
            guard track.mediaType == .audio || track.mediaType == .video else {
                throw ClipExport.Failure("Editing this file would omit embedded subtitles or another track.")
            }
            let (decodable, playable, range) = try await track.load(.isDecodable, .isPlayable, .timeRange)
            guard decodable, playable, range.duration.isNumeric, range.duration > .zero else {
                throw ClipExport.Failure("A video or audio track is not usable in the editor.")
            }
        }
    }
}
