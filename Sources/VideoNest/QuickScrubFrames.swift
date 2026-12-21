// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreImage
import QuartzCore

/// Temporary pictures for reversing a drag across a long GOP. The player
/// keeps seeking independently and owns the final, sample-accurate picture.
@MainActor final class QuickScrubFrames {
    private struct Frame {
        let time: Double
        let image: CGImage
        var bytes: Int { image.bytesPerRow * image.height }
    }

    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var frames = [Frame]()
    private var bytes = 0
    private var previous: Double?
    private var rendering: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    weak var overlay: CALayer?
    private(set) var displayedTime: Double?

    func update(_ player: AVPlayer, timeline: EditTimeline, target: Double, transform: CGAffineTransform) {
        guard overlay != nil, let active = player.currentItem, active.status == .readyToPlay else { return }
        if item !== active { clear(); item = active }
        if output == nil {
            expiry?.cancel()
            let tap = FrameExport.output()
            active.add(tap)
            output = tap
        }
        let backwards = target < (previous ?? player.currentTime().seconds)
        previous = target
        if backwards, let nearest = frames.min(by: { abs($0.time-target) < abs($1.time-target) }),
           abs(nearest.time-target) <= 0.045,
           sameClip(timeline, nearest.time, target) {
            display(nearest)
        } else {
            display(nil)
        }
        // Never queue a backlog of 4K buffers. Keep at most one conversion in flight.
        guard !backwards, rendering == nil, let output else { return }
        let now = player.currentTime()
        guard now.isNumeric, output.hasNewPixelBuffer(forItemTime: now) else { return }
        let sample = output.pixelBufferAndDisplayTime(forItemTime: now)
        let time = sample.itemTimeForDisplay.seconds
        guard time.isFinite, abs(time - now.seconds) < 0.1, frames.last?.time != time,
              let source = sample.pixelBuffer?.withUnsafeBuffer({ CIImage(cvPixelBuffer: $0) }) else { return }
        rendering = Task { [weak self] in
            let image = await Self.thumbnail(source, transform)
            guard !Task.isCancelled, let self else { return }
            self.rendering = nil
            guard let image, self.item === active else { return }
            let frame = Frame(time: time, image: image)
            self.frames.append(frame)
            self.bytes += frame.bytes
            while self.bytes > 32 * 1024 * 1024 || self.frames.count > 96 {
                self.bytes -= self.frames.removeFirst().bytes
            }
        }
    }

    private func sameClip(_ timeline: EditTimeline, _ a: Double, _ b: Double) -> Bool {
        var offset = 0.0
        for clip in timeline.clips {
            offset += clip.endSeconds - clip.startSeconds
            if min(a,b) < offset { return max(a,b) < offset }
        }
        return false
    }

    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])
    @concurrent private static func thumbnail(_ source: CIImage, _ transform: CGAffineTransform) async -> CGImage? {
        let oriented = source.transformed(by: transform)
        let scale = min(1, 512 / max(oriented.extent.width, oriented.extent.height))
        let image = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(image, from: image.extent.integral, format: .BGRA8,
                                     colorSpace: CGColorSpaceCreateDeviceRGB(), deferred: false)
    }

    private func display(_ frame: Frame?) {
        guard frame?.time != displayedTime else { return }
        displayedTime = frame?.time
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay?.contents = frame?.image
        CATransaction.commit()
    }

    func finish() {
        display(nil)
        previous = nil
        guard let output else { return }
        item?.remove(output)
        self.output = nil
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.clear()
        }
    }

    func clear() {
        finish()
        expiry?.cancel()
        rendering?.cancel()
        rendering = nil
        item = nil
        frames.removeAll()
        bytes = 0
    }
}
