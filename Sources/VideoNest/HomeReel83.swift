// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The timeline, scrubbing and replay use the same frame clock. No live project/media input.
struct StudioReel83: View {
    let frame: Int
    let shots: [String]
    let effects: Bool

    static let cues: [(name: String, icon: String, tint: Color)] = [
        ("Title", "textformat", Color(red: 0.32, green: 0.25, blue: 0.53)),
        ("Color", "circle.lefthalf.filled", Color(red: 0.50, green: 0.29, blue: 0.18)),
        ("Dissolve", "square.on.square", Color(red: 0.21, green: 0.33, blue: 0.53)),
        ("Aurora", "sparkles", Color(red: 0.15, green: 0.35, blue: 0.37))
    ]

    private func ease(_ start: Int, _ end: Int) -> Double {
        let t = min(1, max(0, Double(frame - start) / Double(end - start)))
        return t * t * (3 - 2 * t)
    }

    private func photo(_ index: Int) -> some View {
        EditSurfaceStyle.monitor.overlay {
            if let image = HomeArtwork.image(shots[index]) {
                Image(nsImage: image).resizable().scaledToFill()
            }
        }.clipped()
    }

    var body: some View {
        ZStack {
            if !effects {
                photo(min(frame / 36, shots.count - 1))
            } else if frame < 36 {
                night
                if frame > 28 { road.opacity(ease(28, 36)) }
            } else if frame < 84 {
                road
                if frame > 60 { sunset.opacity(ease(60, 84)) }
            } else if frame < 116 {
                sunset
                if frame > 100 { night.opacity(ease(100, 116)) }
            } else {
                night
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private var sunset: some View {
        photo(2).saturation(1.17).contrast(1.08)
    }

    // Prepare the monochrome plate once, rather than filtering a full photo at every tick.
    private static let monochrome: NSImage? = {
        guard let source = HomeArtwork.image("road2"),
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let gray = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        gray.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let result = gray.makeImage() else { return nil }
        return NSImage(cgImage: result, size: source.size)
    }()

    private var road: some View {
        let mix = ease(36, 66)
        return GeometryReader { geo in
            let cut = geo.size.width * mix
            ZStack(alignment: .leading) {
                if let gray = Self.monochrome {
                    Color.black.overlay { Image(nsImage: gray).resizable().scaledToFill() }.clipped()
                } else {
                    photo(1)
                }
                if mix > 0 {
                    photo(1).saturation(1.38).contrast(1.06)
                        .frame(width: geo.size.width)
                        .frame(width: cut, alignment: .leading).clipped()
                }
                if mix > 0 && mix < 1 {
                    LinearGradient(colors: [.white, .white, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.58))
                        .frame(width: 1.5).shadow(color: .black, radius: 2)
                        .offset(x: cut)
                }
            }
        }
    }

    private var night: some View {
        let intro = frame < 36
        let strength = intro ? 0.59 * (1 - ease(12, 34)) : ease(104, 135)
        let reveal = intro ? 0.55 + 0.45 * ease(0, 14) : ease(112, 132)
        return photo(0).saturation(1.18).contrast(1.06)
            .overlay(alignment: .top) {
                GeometryReader { geo in
                    let size = geo.size
                    let font = min(44, size.width * 0.049, size.height * 0.115)
                    Aurora83(phase: Double(frame) / 24)
                        .frame(height: size.height * 0.44)
                        .mask(LinearGradient(stops: [
                            .init(color: .white, location: 0.54),
                            .init(color: .clear, location: 0.79)
                        ], startPoint: .leading, endPoint: .trailing))
                        .opacity(strength)
                    if size.height > 154 {
                        VStack(spacing: font * 0.25) {
                            Text("NORDIC COAST")
                                .font(.system(size: font, weight: .light, design: .serif))
                                .tracking(font * (0.32 - 0.12 * reveal))
                                .lineLimit(1)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.85), radius: 4, y: 1)
                                .mask { Rectangle().scaleEffect(x: intro ? 1 : reveal, y: 1) }
                            HStack(spacing: 9) {
                                Rectangle().frame(width: font * 2.4 * reveal, height: 1)
                                Rectangle().frame(width: 5, height: 5).rotationEffect(.degrees(45))
                                Rectangle().frame(width: font * 2.4 * reveal, height: 1)
                            }.foregroundStyle(EditSurfaceStyle.overlayAccent)
                        }
                        .frame(width: size.width)
                        .offset(y: size.height * 0.13 + (1 - reveal) * 8)
                        .opacity(reveal * (intro ? 1 - ease(20, 32) : 1))
                    }
                }
            }
            .compositingGroup()
    }
}

/// Layered translucent bands in the sky. A fixed sample count bounds the drawing cost.
private struct Aurora83: View {
    let phase: Double

    var body: some View {
        SwiftUI.Canvas { context, size in
            let w = size.width
            let h = size.height
            context.blendMode = .screen
            for i in 0..<62 {
                let x = w * Double(i * 83 % 127) / 127
                let y = h * Double(i * i * 7 % 89) / 103
                let dot = i % 7 == 0 ? 1.7 : 0.9
                let light = 0.62 + 0.28 * sin(phase * 2.6 + Double(i))
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: dot, height: dot)),
                             with: .color(.white.opacity(light)))
            }
            for band in 0...1 {
                let tint = band == 0 ? Color(red: 0.05, green: 1, blue: 0.69) : Color(red: 0.54, green: 0.3, blue: 1)
                let offset = Double(band)
                var edge = Path()
                for i in 0...96 {
                    let t = Double(i) / 96
                    let wave = 0.23 * sin(6.7 * t + phase * 0.85 + offset)
                    let fold = 0.07 * sin(17 * t - phase * 1.6)
                    let point = CGPoint(x: t * w, y: h * (0.59 - offset * 0.24 + wave + fold))
                    if i == 0 { edge.move(to: point) } else { edge.addLine(to: point) }
                }
                var ribbon = edge
                ribbon.addLine(to: CGPoint(x: w, y: 0))
                ribbon.addLine(to: .zero)
                ribbon.closeSubpath()
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: max(2, h * 0.048)))
                    layer.fill(ribbon, with: .linearGradient(Gradient(colors: [tint.opacity(0.05), tint.opacity(0.61)]),
                                                            startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.74)))
                    layer.stroke(edge, with: .color(tint.opacity(0.85)), lineWidth: h * 0.045)
                }
            }
        }
        .blendMode(.screen)
        .mask(LinearGradient(colors: [.white, .white, .clear], startPoint: .top, endPoint: .bottom))
    }
}
