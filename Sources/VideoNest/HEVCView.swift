// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation
import MetalKit
import CoreImage

/// AVPlayerView has no item on this path. Keep transport controls on the same
/// visibility schedule as the shared footer and draw only when the picture changes.
struct HEVCView: View {
    @ObservedObject var session: HEVCPlayback
    let playback: Playback
    let controlsVisible: Bool
    @State private var scrub: Double?

    var body: some View {
        HEVCSurface(image: session.image, orientation: session.orientation,
                    zoom: session.zoom, pan: session.pan)
            .allowsHitTesting(false)
            .overlay(alignment: .bottom) {
                if controlsVisible {
                    HStack(spacing: 10) {
                        Button(action: playback.togglePlaying) {
                            Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                                .frame(width: 20)
                        }
                        .accessibilityLabel(session.isPlaying ? "Pause" : "Play")
                        Text(timestamp(scrub ?? session.currentTime))
                        Slider(value: Binding(get: { scrub ?? session.currentTime }, set: { scrub = $0 }),
                               in: 0...session.duration, onEditingChanged: { editing in
                            if !editing, let time = scrub {
                                playback.quickReview.cancel()
                                session.seek(to: time)
                                scrub = nil
                            }
                        }).accessibilityLabel("Playback position")
                        Text(timestamp(session.duration))
                        if session.hasAudio {
                            Button {
                                let mute = !session.muted
                                session.muted = mute
                                playback.player.isMuted = mute
                                playback.quickReview.updateMutePreference(mute)
                            } label: {
                                Image(systemName: session.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .frame(width: 20)
                            }.accessibilityLabel(session.muted ? "Unmute" : "Mute")
                            Slider(value: Binding(get: { session.volume }, set: {
                                session.volume = $0
                                playback.player.volume = $0
                            }), in: 0...1).frame(width: 68).accessibilityLabel("Volume")
                        }
                    }
                    .buttonStyle(.plain).monospacedDigit().font(.callout)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .glassEffect(in: Capsule()).frame(maxWidth: 560)
                    .padding(.horizontal, 12).padding(.bottom, 62)
                }
            }
    }

    private func timestamp(_ seconds: Double) -> String {
        let n = Int(seconds)
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
                         : String(format: "%02d:%02d", n / 60, n % 60)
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
