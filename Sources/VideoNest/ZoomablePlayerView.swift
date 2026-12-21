// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit

final class ZoomablePlayerView: AVPlayerView {
    // The PiP session belongs to the player, even while the transport panel is hidden.
    let watchBridge = WatchPictureBridge()
    let pictureInPicture = PlayerPictureInPicture()
    var currentVideoLayer: AVPlayerLayer? { videoLayer(in: self) }

    private var quarterTurns = 0
    private(set) var isMirrored = false
    private weak var transformedLayer: AVPlayerLayer?

    var pictureOrientation: CGAffineTransform {
        let rotations = [
            CGAffineTransform.identity,
            CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0),
            CGAffineTransform(scaleX: -1, y: -1),
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        ]
        return rotations[quarterTurns].concatenating(.init(scaleX: isMirrored ? -1 : 1, y: 1))
    }

    override func layout() {
        super.layout()
        updateVideoOrientation()
    }

    func rotate(by quarterTurn: Int) {
        let turn = isMirrored ? -quarterTurn : quarterTurn
        quarterTurns = (quarterTurns + turn + 4) % 4
        updateVideoOrientation()
    }

    func toggleMirror() {
        isMirrored.toggle()
        updateVideoOrientation()
    }

    func resetOrientation() {
        quarterTurns = 0
        isMirrored = false
        updateVideoOrientation()
    }

    func updateVideoOrientation() {
        guard quarterTurns != 0 || isMirrored else {
            transformedLayer?.setAffineTransform(.identity)
            transformedLayer = nil
            return
        }
        // AVKit owns the player layer. Transform the picture without moving the playback controls.
        guard let layer = currentVideoLayer, !layer.videoRect.isEmpty, !layer.bounds.isEmpty else { return }
        if transformedLayer !== layer {
            transformedLayer?.setAffineTransform(.identity)
            transformedLayer = layer
        }
        let scale = rotationFit(for: layer.videoRect.size, in: layer.bounds.size)
        let transform = pictureOrientation.concatenating(.init(scaleX: scale, y: scale))
        if layer.affineTransform() != transform {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.setAffineTransform(transform)
            CATransaction.commit()
        }
    }

    private func videoLayer(in view: NSView) -> AVPlayerLayer? {
        if let layer = videoLayer(in: view.layer) { return layer }
        return view.subviews.lazy.compactMap { self.videoLayer(in: $0) }.first
    }

    private func videoLayer(in layer: CALayer?) -> AVPlayerLayer? {
        guard let layer else { return nil }
        if let video = layer as? AVPlayerLayer, video.player === player { return video }
        return layer.sublayers?.lazy.compactMap { self.videoLayer(in: $0) }.first
    }

    private func rotationFit(for size: CGSize, in viewport: CGSize) -> CGFloat {
        guard quarterTurns % 2 != 0 else { return 1 }
        return min(viewport.width / size.height, viewport.height / size.width)
    }

    func isVideoClick(at location: NSPoint) -> Bool {
        guard bounds.contains(convert(location, from: nil)), let superview else { return false }
        var target = hitTest(superview.convert(location, from: nil))
        while let view = target {
            if view is NSControl { return false }
            if view === self { break }
            target = view.superview
        }
        return true
    }

    func pan(with event: NSEvent) -> Bool {
        guard magnification > 1, isReadyForDisplay, event.hasPreciseScrollingDeltas,
              bounds.contains(convert(event.locationInWindow, from: nil)), !videoBounds.isEmpty,
              let scroller = magnifiedScroller(in: self), let document = scroller.documentView else { return false }

        let viewport = scroller.contentView
        let image = viewport.convert(videoBoundsInDocument(document), from: document)
        var visible = viewport.bounds
        visible.origin.x -= event.scrollingDeltaX / magnification
        visible.origin.y += (viewport.isFlipped ? -1 : 1) * event.scrollingDeltaY / magnification
        visible.origin.x = constrainedOrigin(visible.minX, extent: visible.width, min: image.minX, max: image.maxX)
        visible.origin.y = constrainedOrigin(visible.minY, extent: visible.height, min: image.minY, max: image.maxY)
        viewport.scroll(to: viewport.constrainBoundsRect(visible).origin)
        scroller.reflectScrolledClipView(viewport)
        return true
    }

    // AVKit lays out the unzoomed video in its document view. Map the public
    // video bounds there so the scroll range excludes the letterbox margins.
    private func videoBoundsInDocument(_ document: NSView) -> CGRect {
        var video = videoBounds
        if quarterTurns % 2 != 0 {
            let scale = rotationFit(for: video.size, in: bounds.size)
            let size = CGSize(width: video.height * scale, height: video.width * scale)
            video = CGRect(x: video.midX - size.width / 2, y: video.midY - size.height / 2,
                           width: size.width, height: size.height)
        }
        let area = document.bounds
        let scaleX = area.width / bounds.width
        let scaleY = area.height / bounds.height
        let top = document.isFlipped == isFlipped ? video.minY - bounds.minY : bounds.maxY - video.maxY
        return CGRect(x: area.minX + (video.minX - bounds.minX) * scaleX,
                      y: area.minY + top * scaleY, width: video.width * scaleX, height: video.height * scaleY)
    }

    private func constrainedOrigin(_ origin: CGFloat, extent: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        guard upper - lower > extent else { return (lower + upper - extent) / 2 }
        return min(max(origin, lower), upper - extent)
    }

    private func magnifiedScroller(in view: NSView) -> NSScrollView? {
        // Use the active scroll view by type and magnification so the playback
        // controls stay fixed. AVKit supplies its own scrolling and zoom surface.
        if let scroll = view as? NSScrollView, scroll.magnification == magnification {
            return scroll
        }
        return view.subviews.lazy.compactMap { self.magnifiedScroller(in: $0) }.first
    }
}
