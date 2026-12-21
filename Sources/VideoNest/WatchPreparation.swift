// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Darwin
import Foundation

/// One speculative native movie. Never creates a player, starts audio, downloads
/// a cloud placeholder or writes a cache. Foreground loads never wait for it.
struct WatchPreparation: Sendable {
    let stamp: CacheStamp
    let asset: AVURLAsset
    let picture: CGImage?
    let checkedRecovery: Bool

    static var canSpendResources: Bool {
        let process = ProcessInfo.processInfo
        return !process.isLowPowerModeEnabled && process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }

    private static func localStamp(_ file: URL) -> CacheStamp? {
        var st = stat()
        guard file.isFileURL, ["mp4", "m4v", "mov"].contains(file.pathExtension.lowercased()),
              file.withUnsafeFileSystemRepresentation({ path in
                  guard let path else { return false }
                  return fstatat(AT_FDCWD, path, &st, AT_SYMLINK_NOFOLLOW) == 0
              }), st.st_mode & S_IFMT == S_IFREG, st.st_flags & UInt32(SF_DATALESS) == 0,
              st.st_size > 0, st.st_size <= 8_589_934_592,
              let info = try? file.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey,
                  .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey]),
              info.volumeIsLocal == true, info.volumeIsInternal == true else { return nil }
        // Documents may be synced even for a newly created local file. Use
        // physical residency, not folder membership. Reject sparse placeholders
        // and in-progress downloads even if the provider omits its status.
        if info.isUbiquitousItem == true {
            guard info.ubiquitousItemIsDownloading != true,
                  info.ubiquitousItemDownloadingStatus != .notDownloaded,
                  st.st_blocks >= (st.st_size + 511) / 512 else { return nil }
        }
        return CacheStamp(st)
    }

    @concurrent static func prepare(_ file: URL, checkRecovery: Bool) async -> Self? {
        guard !Task.isCancelled, canSpendResources, let stamp = localStamp(file),
              let (asset, recovery) = try? await SystemPlaybackEngine.prepare(
                file, audioOnly: false, recoveryStamp: checkRecovery ? stamp : nil, originalSize: stamp.size
              ) else { return nil }
        if let recovery { recovery.close(); return nil }
        guard !Task.isCancelled, canSpendResources, (try? await asset.load(.hasProtectedContent)) == false,
              let tracks = try? await asset.loadTracks(withMediaType: .video), tracks.count == 1,
              let size = try? await tracks[0].load(.naturalSize),
              size.width > 0, size.height > 0, size.width * size.height <= 4096 * 2160,
              !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let first = try? await generator.image(at: .zero)
        guard !Task.isCancelled, localStamp(file) == stamp else { return nil }
        return Self(stamp: stamp, asset: asset, picture: first?.actualTime == .zero ? first?.image : nil,
                    checkedRecovery: checkRecovery)
    }
}
