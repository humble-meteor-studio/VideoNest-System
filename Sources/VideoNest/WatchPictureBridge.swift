// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit
import CoreImage
import SwiftUI

/// A still above the native Watch surface, never a player item or a display receipt.
/// Only samples the outgoing item when switching. No timer runs during playback.
@MainActor final class WatchPictureBridge {
    private weak var view: ZoomablePlayerView?
    private weak var playback: Playback?
    private weak var source: AVPlayerItem?
    private var tap: AVPlayerItemVideoOutput?
    private var transform: CGAffineTransform?
    private var orientation: Task<Void, Never>?
    private var pending: CIImage?
    private var expiration: Task<Void, Never>?
    private let cover = CALayer()
    private static let context = CIContext(options: [.cacheIntermediates: false])

    var visible: Bool { cover.superlayer != nil }

    func connect(_ view: ZoomablePlayerView, to playback: Playback) {
        self.view = view
        self.playback = playback
        cover.backgroundColor = NSColor.black.cgColor
        cover.contentsGravity = .resizeAspect
        cover.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        playback.engine.prepareWatchSurface = { [weak self] in self?.prepare($0) }
        playback.willSwitchPicture = { [weak self] in self?.capture(before: $0) }
        playback.didSwitchPicture = { [weak self] in self?.present() }
    }

    private var usable: Bool {
        guard let view, let playback else { return false }
        return playback.ordinaryWatch && !playback.externalReview && !view.pictureInPicture.active &&
            !playback.player.isExternalPlaybackActive && view.magnification == 1 &&
            view.pictureOrientation.isIdentity && view.window != nil
    }

    // Configure the frame output before AVPlayer prepares the item. Adding it
    // to an already playing item can make the decoder reconfigure at startup.
    private func prepare(_ item: AVPlayerItem?) {
        orientation?.cancel()
        orientation = nil
        transform = nil
        source = nil
        tap = nil
        // Each load creates a fresh AVPlayerItem which owns its output. Releasing
        // that item also detaches the tap without reconfiguring the old decoder.
        guard let item, let playback, playback.ordinaryWatch, item.videoComposition == nil else { return }
        let output = FrameExport.output()
        item.add(output)
        source = item
        tap = output
        orientation = Task { [weak self, weak item] in
            guard let item, !Task.isCancelled,
                  let tracks = try? await item.asset.loadTracks(withMediaType: .video), tracks.count == 1,
                  let matrix = try? await tracks[0].load(.preferredTransform),
                  !Task.isCancelled, self?.source === item else { return }
            // Convert top-left movie coordinates to Core Image's bottom-left coordinates.
            self?.transform = CGAffineTransform(a: matrix.a, b: -matrix.b, c: -matrix.c, d: matrix.d, tx: 0, ty: 0)
        }
    }

    private func capture(before next: URL) {
        pending = nil
        guard usable, !MediaQueue.isCamera(next), !MediaQueue.isAudio(next) else { clear(); return }
        guard !visible, let playback, playback.phase == .ready, view?.isReadyForDisplay == true,
              !playback.engine.hasPreparedPicture(for: next),
              let item = source, item === playback.player.currentItem, let transform, let tap else { return }
        // item.currentTime() can wait on Bluetooth I/O. Use the already synchronized
        // display clock and never request an unavailable frame during navigation.
        let time = tap.itemTime(forHostTime: CACurrentMediaTime())
        guard time.isNumeric, tap.hasNewPixelBuffer(forItemTime: time),
              let image = FrameExport.image(from: tap, at: time) else { return }
        pending = image.transformed(by: transform)
    }

    private func still(_ image: CIImage) -> CGImage? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let scale = min(1, 1280 / max(extent.width, extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return Self.context.createCGImage(scaled, from: scaled.extent.integral, format: .BGRA8,
                                          colorSpace: CGColorSpaceCreateDeviceRGB(), deferred: true)
    }

    private func present() {
        defer { pending = nil }
        guard usable, let playback, let file = playback.activeFile, !MediaQueue.isAudio(file),
              let parent = view?.layer else { clear(); return }
        // Validate the target via the engine's exact load. Only convert the outgoing
        // buffer if the new clip has no verified first picture already available.
        let image = playback.engine.openingPicture ?? pending.flatMap(still)
        guard image != nil || visible else { return }
        expiration?.cancel()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.frame = parent.bounds
        if let image { cover.contents = image }
        if !visible { parent.addSublayer(cover) }
        CATransaction.commit()
        playback.showingPreviousPicture = true
        let generation = playback.reviewGeneration
        expiration = Task { [weak self, weak playback] in
            let deadline = ContinuousClock.now + .milliseconds(500)
            while !Task.isCancelled, ContinuousClock.now < deadline, let self, self.usable,
                  let playback, playback.reviewGeneration == generation, playback.activeFile == file {
                if playback.phase == .ready {
                    guard playback.engine.hevc == nil, let item = playback.player.currentItem else { break }
                    if item.status == .readyToPlay, self.view?.isReadyForDisplay == true,
                       self.view?.currentVideoLayer?.isReadyForDisplay == true { break }
                } else if playback.phase != .loading { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
            if !Task.isCancelled { self?.clear() }
        }
    }

    func clear() {
        expiration?.cancel()
        expiration = nil
        cover.removeFromSuperlayer()
        cover.contents = nil
        if playback?.showingPreviousPicture == true { playback?.showingPreviousPicture = false }
    }
}

struct WatchOpeningIndicator: View {
    @State private var visible = false

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .overlay {
                if visible { ProgressView("Opening file…").fixedSize().padding(20).glassEffect() }
            }
            .allowsHitTesting(false)
            .task {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                if !Task.isCancelled { visible = true }
            }
    }
}
