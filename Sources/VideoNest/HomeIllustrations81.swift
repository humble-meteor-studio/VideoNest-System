// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Bundled examples only. No user media or player is opened by a landing view.
struct HomeIllustration81: View {
    let section: HomeSection
    let motionAllowed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HomeExample(section: section, animated: motionAllowed && !reduceMotion)
            .id(section)
            .accessibilityHidden(true)
    }
}

private struct HomeExample: View {
    let section: HomeSection
    let animated: Bool
    @State private var step = 0

    // Each demonstration runs once. Interrupting it leaves the final composition
    // in place, even when the user returns from a sheet or another app.
    private var phase: Int { animated ? step : 4 }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let width = max(0, min(size.width, size.height * 3.5))
            Group {
                switch section {
                case .cleanUp: duplicates(width)
                case .review: selection(width)
                case .quickEdit: trim(width)
                default: EmptyView()
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .id(animated)
        .task(id: animated) {
            guard animated, step == 0 else {
                step = 4
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(260))
                switch section {
                case .cleanUp:
                    withAnimation(.easeInOut(duration: 0.8)) { step = 1 }
                    try await Task.sleep(for: .milliseconds(580))
                    withAnimation(.easeOut(duration: 0.35)) { step = 4 }
                case .review:
                    for next in 1...4 {
                        withAnimation(.easeInOut(duration: 0.34)) { step = next }
                        if next < 4 { try await Task.sleep(for: .milliseconds(820)) }
                    }
                case .quickEdit:
                    withAnimation(.easeInOut(duration: 0.8)) { step = 1 }
                    try await Task.sleep(for: .milliseconds(540))
                    withAnimation(.easeInOut(duration: 1.65)) { step = 4 }
                default: break
                }
            } catch { /* SwiftUI cancelled this demonstration. */ }
        }
    }

    private func photo(_ name: String, width: CGFloat, height: CGFloat) -> some View {
        EditSurfaceStyle.monitor
            .frame(width: width, height: height)
            .overlay {
                if let image = HomeArtwork.image(name) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").foregroundStyle(.white.opacity(0.65))
                }
            }
            .clipped()
    }

    private func duplicates(_ width: CGFloat) -> some View {
        let w = width * 0.392
        let radius = width * 0.014
        return ZStack {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 1))
                p.addLine(to: CGPoint(x: width * 0.16, y: 1))
            }
            .stroke(EditSurfaceStyle.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .frame(width: width * 0.16, height: 2)
            ForEach(0..<2, id: \.self) { i in
                photo("cabin", width: w, height: w * 9 / 16)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: "film")
                            .font(.system(size: max(8, width * 0.025)))
                            .foregroundStyle(.white)
                            .padding(width * 0.008)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: radius * 0.5))
                            .padding(width * 0.012)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: radius))
                    .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.14)) }
                    .offset(x: (i == 0 ? -1 : 1) * width * (phase == 0 ? 0.154 : 0.272))
            }
            Image(systemName: "equal")
                .font(.system(size: max(8, width * 0.023), weight: .semibold))
                .foregroundStyle(EditSurfaceStyle.overlayAccent)
                .frame(width: width * 0.057, height: width * 0.057)
                .background(EditSurfaceStyle.monitor, in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.15)) }
                .opacity(phase > 1 ? 1 : 0)
        }
        .frame(width: width)
    }

    private func selection(_ width: CGFloat) -> some View {
        let gap = width * 0.012
        let card = (width - 2 * gap) / 3
        let radius = width * 0.013
        let index = phase == 1 ? 0 : (phase == 3 ? 2 : 1)
        let shape = RoundedRectangle(cornerRadius: radius)
        return HStack(spacing: gap) {
            ForEach(0..<3, id: \.self) { i in
                photo("road\(i + 1)", width: card, height: card * 0.61)
                    .overlay { Color.black.opacity(i == index ? 0 : 0.42) }
                    .clipShape(shape)
            }
        }
        .overlay(alignment: .leading) {
            shape.strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: max(1.5, width * 0.003))
                .frame(width: card)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "checkmark")
                        .font(.system(size: max(7, width * 0.021), weight: .bold))
                        .foregroundStyle(EditSurfaceStyle.ink)
                        .frame(width: width * 0.042, height: width * 0.042)
                        .background(EditSurfaceStyle.overlayAccent, in: Circle())
                        .padding(width * 0.011)
                }
                .offset(x: CGFloat(index) * (card + gap))
        }
    }

    private func trim(_ width: CGFloat) -> some View {
        let film = width * 0.968
        let h = film * 0.161
        let radius = film * 0.012
        let left = phase == 0 ? film * 0.05 : film / 7
        let right = phase == 0 ? film * 0.08 : 2 * film / 7
        let gold = EditSurfaceStyle.overlayAccent
        return ZStack(alignment: .leading) {
            HomeTrimScale().frame(width: film, height: film * 0.276)
            HStack(spacing: 0) {
                ForEach(1...7, id: \.self) { i in
                    photo("surf\(i)", width: film / 7, height: h)
                        .overlay(alignment: .leading) {
                            if i > 1 { Color.black.opacity(0.52).frame(width: 0.75) }
                        }
                }
            }
            .overlay {
                HStack(spacing: 0) {
                    Color.black.opacity(0.62).frame(width: left)
                    Spacer(minLength: 0)
                    Color.black.opacity(0.62).frame(width: right)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.18)) }
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(gold, lineWidth: max(1.5, film * 0.003))
                    .frame(width: film - left - right)
                    .overlay(alignment: .leading) { grip(film).offset(x: -film * 0.008) }
                    .overlay(alignment: .trailing) { grip(film).offset(x: film * 0.008) }
                    .offset(x: left)
            }
            .offset(y: -film * 0.023)
            Rectangle()
                .fill(.white)
                .frame(width: max(1, film * 0.002), height: film * 0.24)
                .overlay(alignment: .top) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: max(6, film * 0.018)))
                        .foregroundStyle(.white).fixedSize()
                }
                .shadow(color: .black.opacity(0.75), radius: 1)
                .offset(x: film * (phase < 2 ? 0.18 : 0.415), y: film * 0.01)
        }
    }

    private func grip(_ width: CGFloat) -> some View {
        Capsule().fill(EditSurfaceStyle.overlayAccent)
            .frame(width: width * 0.02, height: width * 0.062)
            .overlay {
                Image(systemName: "pause.fill")
                    .font(.system(size: max(4, width * 0.012)))
                    .foregroundStyle(EditSurfaceStyle.ink)
                    .fixedSize()
            }
    }
}

/// A fixed, illustrative waveform. Only the handles and playhead move.
private struct HomeTrimScale: View {
    var body: some View {
        SwiftUI.Canvas { context, size in
            let width = size.width
            let baseline = size.height * 0.87
            var lines = Path()
            for i in 0...16 {
                let x = width * (0.02 + CGFloat(i) * 0.06)
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x, y: width * (i % 4 == 0 ? 0.019 : 0.009)))
            }
            lines.move(to: CGPoint(x: 0, y: baseline))
            lines.addLine(to: CGPoint(x: width, y: baseline))
            context.stroke(lines, with: .color(EditSurfaceStyle.secondary.opacity(0.58)), lineWidth: 1)
            var bars = Path()
            for i in 1..<156 {
                let t = CGFloat(i) / 156
                let envelope = sin(.pi * t) * (0.62 + 0.38 * cos(39 * t))
                let peak = width * 0.026 * envelope * (0.78 + 0.22 * sin(113 * t))
                bars.move(to: CGPoint(x: width * t, y: baseline - peak))
                bars.addLine(to: CGPoint(x: width * t, y: baseline + peak))
            }
            context.stroke(bars, with: .color(EditSurfaceStyle.icon.opacity(0.72)),
                           style: StrokeStyle(lineWidth: max(1, width * 0.0027), lineCap: .round))
        }
    }
}
