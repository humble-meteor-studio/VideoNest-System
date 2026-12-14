// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension VirtualRemux: MovieBytes {}
extension ASFContainer.Indexed: MovieBytes {}

extension ContainerRoute {
    var decoderName: String {
        switch self {
        case .avi: "AVI"
        case .asf: "WMV/ASF"
        case .matroska: "WebM/MKV"
        }
    }

    /// The container reader must identify a supported reason to decode. A
    /// malformed header, inaccessible input, HEVC or other unsupported codec
    /// must never select the helper merely because the file has this suffix.
    func permitsDecoder(after error: Error) -> Bool {
        switch (self, error) {
        case (.avi, AVIContainer.Failure.packedOrReordered),
             (.avi, AVIContainer.Failure.decoderRequired),
             (.asf, ASFContainer.Failure.unsupportedVideo("WMV1")),
             (.asf, ASFContainer.Failure.unsupportedVideo("WMV2")),
             (.asf, ASFContainer.Failure.unsupportedAudio),
             (.matroska, SystemRemux.UnsupportedTrack.vp8),
             (.matroska, SystemRemux.UnsupportedTrack.audio("Vorbis")):
            true
        default:
            false
        }
    }
}

extension LocalMovie {
    @concurrent static func open(_ source: URL, stamp: CacheStamp, route: ContainerRoute,
                                 videoOnly: Bool) async throws -> LocalMovie {
        do {
            if route == .asf {
                let input = try await ASFContainer.index(source, videoOnly: videoOnly)
                return try LocalMovie(input: input, source: source, stamp: stamp)
            }
            let input = try await VirtualRemux.open(source, route: route, videoOnly: videoOnly)
            return try LocalMovie(input: input, source: source, stamp: stamp, mp4: route == .matroska)
        } catch let reason where !videoOnly && route.permitsDecoder(after: reason) {
            try Task.checkCancellation()
            do {
                let input = try await DecoderPlayback.open(source, stamp: stamp, route: route)
                return try LocalMovie(input: input, source: source, stamp: stamp)
            } catch DecoderPlayback.Failure.unsupported {
                // Preserve codec-specific guidance and explicit silent review
                // for tracks the system rejected solely because of the audio.
                throw reason
            }
        }
    }
}
