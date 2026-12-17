// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct LiquidFrames: View {
    let targeted: Bool
    let chooseFiles: () -> Void
    let chooseFolder: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var active

    var body: some View {
        GeometryReader { geo in
            let scale = min(1.35, geo.size.width / 610, geo.size.height / 560)
            let compact = scale < 0.75
            let buttonFont = Font.system(size: compact ? 13 : 17, weight: .medium)
            VStack(spacing: 0) {
                FrameStack(spread: targeted && !reduceMotion, lit: targeted,
                           moving: active && !reduceMotion)
                    .scaleEffect(scale)
                    .frame(width: 350 * scale, height: 236 * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Text("VideoNest")
                    .font(.system(size: 50 * scale, weight: .bold))
                    .tracking(-0.7 * scale)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 16 * scale) {
                    Button(action: chooseFiles) {
                        Label("Open Files…", systemImage: "film")
                            .font(buttonFont)
                            .frame(minWidth: compact ? 106 : 172, minHeight: compact ? 28 : 34)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color(red: 0.02, green: 0.37, blue: 0.96))
                    .overlay {
                        Capsule().strokeBorder(LinearGradient(
                            colors: [.white.opacity(0.8), .clear, ice.opacity(0.9)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    Button(action: chooseFolder) {
                        Label("Open Folder…", systemImage: "folder")
                            .font(buttonFont)
                            .frame(minWidth: compact ? 106 : 172, minHeight: compact ? 28 : 34)
                    }
                    .buttonStyle(.glass)
                }
                .buttonBorderShape(.capsule)
                .controlSize(compact ? .regular : .large)
                .padding(.top, 30 * scale)
                Text("Drop files or a folder here")
                    .font(.system(size: max(12, 17 * scale), weight: .medium))
                    .foregroundStyle(targeted ? .white : .white.opacity(0.7))
                    .padding(.top, 26 * scale)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background { NightSky().allowsHitTesting(false).accessibilityHidden(true) }
    }
}

private let ice = Color(red: 0.13, green: 0.91, blue: 1)
private let azure = Color(red: 0.02, green: 0.38, blue: 1)
private let iris = Color(red: 0.46, green: 0.32, blue: 1)

private struct NightSky: View {
    var body: some View {
        SwiftUI.Canvas { context, size in
            let w = size.width, h = size.height
            let bounds = Path(CGRect(origin: .zero, size: size))
            context.fill(bounds, with: .radialGradient(
                Gradient(colors: [Color(red: 0.018, green: 0.066, blue: 0.16), .black]),
                center: CGPoint(x: w * 0.5, y: h * 0.4), startRadius: 0, endRadius: w * 0.66))
            // Fine, tapered arcs at opposing corners, outside the controls.
            for _ in 0..<2 {
                var arc = Path()
                arc.move(to: CGPoint(x: -0.02*w, y: 0.36*h))
                arc.addQuadCurve(to: CGPoint(x: 0.40*w, y: 0.06*h),
                                 control: CGPoint(x: 0.12*w, y: 0.16*h))
                let start = CGPoint(x: 0, y: 0.34*h), end = CGPoint(x: w*0.36, y: 0.06*h)
                let light = Gradient(colors: [.clear, azure, ice, azure, .clear, .clear])
                let beam = GraphicsContext.Shading.linearGradient(light, startPoint: start, endPoint: end)
                context.drawLayer { glow in
                    glow.opacity = 0.55
                    glow.addFilter(.blur(radius: 13))
                    glow.stroke(arc, with: beam, lineWidth: 10)
                }
                context.stroke(arc, with: beam, lineWidth: 0.6)
                context.translateBy(x: w, y: h * 0.88)
                context.rotate(by: .degrees(180))
            }
        }
    }
}

private struct FrameStack: View {
    let spread: Bool
    let lit: Bool
    let moving: Bool

    var body: some View {
        ZStack {
            Ellipse().fill(azure.opacity(lit ? 0.65 : 0.32))
                .frame(width: 248, height: 128).blur(radius: 36)
            ForEach([1, 0, -1], id: \.self) { depth in
                let z = CGFloat(depth)
                let slide = z * (spread ? 68 : 40) - 5
                let lift = -z * (spread ? 37 : 24)
                // Diffuse reflections sit just beneath the lower bevels.
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [azure, ice, azure, iris], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 172, height: 29).blur(radius: 12).opacity(0.64)
                    .offset(x: slide, y: lift + 85)
                GlassFrame(front: depth == -1, moving: moving)
                    .transformEffect(CGAffineTransform(a: 1, b: 0.063, c: 0, d: 1, tx: 0, ty: -6))
                    .offset(x: slide, y: lift)
            }
        }
        .frame(width: 350, height: 236)
        .offset(y: -22)
        .animation(.smooth(duration: 0.38), value: spread)
    }
}

private struct GlassFrame: View {
    let front: Bool
    let moving: Bool
    private let pane = RoundedRectangle(cornerRadius: 24, style: .continuous)

    var body: some View {
        ZStack {
            pane.fill(LinearGradient(colors: [.white, azure, .blue, .white, ice, azure, iris, .white],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { pane.strokeBorder(.white.opacity(0.88), lineWidth: 0.8) }
                .offset(x: 10, y: -3)
            pane.fill(LinearGradient(colors: [ice, azure, .white, azure, ice, iris],
                                     startPoint: .top, endPoint: .bottom))
                .offset(x: 5, y: -1)
            surface
                .overlay {
                    if moving {
                        // Only the narrow highlight travels. The glass itself stays still.
                        LinearGradient(colors: [.clear, ice.opacity(0.14), .white.opacity(0.32), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: 76, height: 244)
                            .rotationEffect(.degrees(23))
                            .phaseAnimator([false, true]) { beam, right in
                                beam.offset(x: right ? 172 : -172)
                            } animation: { _ in .easeInOut(duration: 6) }
                            .blendMode(.plusLighter)
                    }
                }
                .clipShape(pane)
                .overlay { pane.strokeBorder(.white.opacity(0.8), lineWidth: 0.9) }
            if front {
                Image(systemName: "play.fill")
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: ice, radius: 9)
                    .shadow(color: azure, radius: 15)
                    .offset(x: 3)
            }
        }
        .frame(width: 190, height: 138)
    }

    private var surface: some View {
        SwiftUI.Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let face = Path(roundedRect: rect, cornerRadius: 24, style: .continuous)
            let navy = Color(red: 0.01, green: 0.034, blue: 0.16)
            context.fill(face, with: .linearGradient(Gradient(colors: [azure, navy, .indigo, azure]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 60, y: 160)))
            func flare(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ color: Color) {
                context.fill(face, with: .radialGradient(Gradient(colors: [color, color.opacity(0)]),
                             center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius))
            }
            flare(40, 16, 106, azure.opacity(0.8))
            flare(170, 35, 72, navy)
            flare(48, 85, 74, navy)
            flare(5, 120, 35, ice)
            flare(100, 130, 57, ice)
            flare(175, 130, 45, iris)
            flare(161, 98, 42, navy.opacity(0.8))
            var ribbon = Path()
            ribbon.move(to: CGPoint(x: 0, y: 131))
            ribbon.addCurve(to: CGPoint(x: 205, y: 101), control1: CGPoint(x: 105, y: 148),
                            control2: CGPoint(x: 121, y: 56))
            let glow = GraphicsContext.Shading.linearGradient(Gradient(colors: [.clear, ice, .white, iris, .white]),
                                    startPoint: CGPoint(x: 0, y: 130), endPoint: CGPoint(x: 173, y: 100))
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: 6))
                layer.stroke(ribbon, with: glow, lineWidth: 8)
            }
            context.stroke(ribbon, with: glow, lineWidth: 0.7)
            let edge = Gradient(colors: [.white, ice, azure, .white, ice, iris, .white])
            for inset in [3.0, 7.0] {
                let bevel = Path(roundedRect: rect.insetBy(dx: inset, dy: inset),
                                 cornerRadius: 24 - inset, style: .continuous)
                context.stroke(bevel, with: .linearGradient(edge, startPoint: .zero,
                               endPoint: CGPoint(x: 170, y: 150)), lineWidth: inset == 3 ? 2 : 0.6)
            }
            flare(19, 8, 24, .white.opacity(0.87))
            flare(55, 134, 12, ice)
            flare(181, 84, 15, ice.opacity(0.9))
            flare(7, 86, 23, ice.opacity(0.66))
            flare(134, 3, 13, .white.opacity(0.46))
            flare(160, 135, 22, .white.opacity(0.85))
        }
    }
}
