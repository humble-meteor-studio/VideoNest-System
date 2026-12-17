// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation
import MetalKit
import CoreImage

struct HEVCView: View {
    @ObservedObject var session: HEVCPlayback

    var body: some View {
        HEVCSurface(image: session.image, orientation: session.orientation,
                    zoom: session.zoom, pan: session.pan)
            .allowsHitTesting(false)
    }
}

private struct HEVCSurface: NSViewRepresentable {
    let image: CVPixelBuffer?
    let orientation: CGAffineTransform
    let zoom: CGFloat
    let pan: CGPoint

    func makeNSView(context: Context) -> Canvas {
        let canvas = Canvas(frame: .zero, device: MTLCreateSystemDefaultDevice())
        canvas.framebufferOnly = false
        canvas.isPaused = true
        canvas.enableSetNeedsDisplay = true
        return canvas
    }

    func updateNSView(_ canvas: Canvas, context: Context) {
        canvas.picture = image.map { CIImage(cvPixelBuffer: $0).transformed(by: orientation) }
        canvas.zoom = zoom
        canvas.pan = pan
        canvas.needsDisplay = true
    }

    final class Canvas: MTKView {
        var picture: CIImage?
        var zoom: CGFloat = 1
        var pan: CGPoint = .zero
        private lazy var queue = device?.makeCommandQueue()
        private lazy var context = queue.map { CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false]) }
        private let space = CGColorSpace(name: CGColorSpace.sRGB)

        override func draw(_ dirtyRect: NSRect) {
            guard let picture, let context, let space, let buffer = queue?.makeCommandBuffer(),
                  let drawable = currentDrawable, bounds.width > 0 else { return }
            let size = drawableSize
            let scale = min(size.width / picture.extent.width, size.height / picture.extent.height) * zoom
            let scaled = picture.transformed(by: .init(scaleX: scale, y: scale))
            let ratio = size.width / bounds.width
            let dx = max(0, (scaled.extent.width - size.width) / 2)
            let dy = max(0, (scaled.extent.height - size.height) / 2)
            let centered = scaled.transformed(by: .init(
                translationX: size.width / 2 - scaled.extent.midX + min(dx, max(-dx, pan.x * ratio)),
                y: size.height / 2 - scaled.extent.midY + min(dy, max(-dy, pan.y * ratio))))
            context.render(centered.composited(over: CIImage(color: .black)), to: drawable.texture,
                           commandBuffer: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: space)
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
