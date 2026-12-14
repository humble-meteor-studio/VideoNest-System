// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// MPEG-1/2 can advance the clock without delivering pictures on a backward
/// seek. Use one output per item, with no polling during ordinary playback.
@MainActor
final class MPEGSkip {
    private let output: AVPlayerItemVideoOutput
    private var needsPreroll = false

    init(item: AVPlayerItem) {
        let video = FrameExport.output()
        video.suppressesPlayerRendering = false
        item.add(video)
        output = video
    }

    private func prerollTime(before target: CMTime, lower: Double, track: AVAssetTrack) -> CMTime? {
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: target) else { return nil }
        // Some program streams mark no sync samples. Bound the lookback.
        for _ in 0..<48 {
            if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue ||
                cursor.stepInPresentationOrder(byCount: -1) != -1 { break }
        }
        let start = cursor.presentationTimeStamp
        return start.isNumeric && start.seconds >= lower && start < target ? start : nil
    }

    func seek(to target: CMTime, lower: Double, in item: AVPlayerItem, track: AVAssetTrack,
              player: AVPlayer, setPendingTarget: (CMTime?) -> Void) async {
        // Keep the proven two-stage path near the stream start and for
        // an item that has already stalled. All other jumps try once.
        if needsPreroll || target.seconds - lower < 2,
           let start = prerollTime(before: target, lower: lower, track: track) {
            let ready = await item.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, player.currentItem === item else { return }
            guard ready else { return }
        }
        let finished = await item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        guard !Task.isCancelled, player.currentItem === item else { return }
        guard finished else { return }
        setPendingTarget(nil)

        // Give the video pipeline time to present. Ignore cancelled jumps,
        // pauses and scrubbing elsewhere. Never perform a second retry.
        for _ in 0..<2 {
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
            guard !Task.isCancelled, player.currentItem === item, player.timeControlStatus != .paused else { return }
            let now = item.currentTime()
            guard (-0.08...0.8).contains((now - target).seconds) else { return }
            let frame = output.pixelBufferAndDisplayTime(forItemTime: now)
            if frame.pixelBuffer != nil && abs((frame.itemTimeForDisplay - now).seconds) < 0.1 { return }
        }
        guard let start = prerollTime(before: target, lower: lower, track: track) else { return }
        // A new key during recovery must use the requested time, never
        // the transient earlier position used to rebuild decoder state.
        needsPreroll = true
        setPendingTarget(target)
        guard await item.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero),
              !Task.isCancelled, player.currentItem === item else { return }
        _ = await item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
