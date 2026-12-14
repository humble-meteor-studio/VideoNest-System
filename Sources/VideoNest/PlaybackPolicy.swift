// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Snapshot user intent once per open. A settings change cannot restart an in-flight load.
struct PlaybackPolicy {
    let allowRemux: Bool
    let delayMS: Int

    init(defaults: UserDefaults = .standard) {
        allowRemux = defaults.object(forKey: "allowLosslessRemux") as? Bool ?? true
        delayMS = min(2000, max(-2000, defaults.integer(forKey: "audioDelayMS")))
    }
}

/// Shift one local soundtrack on the presentation timeline without changing the source.
/// Keep the original item for alternate audio, captions and live streams.
@MainActor
enum AudioOffset {
    static func composition(_ asset: AVURLAsset, milliseconds: Int) async throws -> AVMutableComposition? {
        guard milliseconds != 0, asset.url.isFileURL else { return nil }
        let tracks = try await asset.load(.tracks)
        guard tracks.count == 2, let video = tracks.first(where: { $0.mediaType == .video }),
              let audio = tracks.first(where: { $0.mediaType == .audio }) else { return nil }
        let picture = try await video.load(.timeRange)
        let sound = try await audio.load(.timeRange)
        let shift = CMTime(value: Int64(milliseconds), timescale: 1000)
        let start = CMTimeMaximum(sound.start, .zero - shift)
        let end = CMTimeMinimum(sound.end, picture.end - shift)
        guard picture.start >= .zero, end > start else { return nil }
        let composition = AVMutableComposition()
        guard let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try v.insertTimeRange(picture, of: video, at: picture.start)
        v.preferredTransform = try await video.load(.preferredTransform)
        try a.insertTimeRange(CMTimeRange(start: start, end: end), of: audio, at: start + shift)
        return composition
    }
}
