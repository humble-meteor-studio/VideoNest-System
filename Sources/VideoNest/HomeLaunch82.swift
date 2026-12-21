// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct HomeLaunch82: View {
    let studio: Bool
    let compact: Bool
    let perform: (HomeAction) -> Void

    var body: some View {
        HStack(spacing: compact ? 7 : 10) {
            Button { perform(studio ? .newProject : .files) } label: {
                Label(studio ? "New Project…" : "Open Video…", systemImage: studio ? "plus" : "play.fill")
                    .padding(.horizontal, compact ? 8 : 15)
                    .frame(height: compact ? 27 : 36)
            }
            .amberPrimary(inset: false)
            Button { perform(studio ? .openProject : .folder) } label: {
                Label(studio ? "Open Project…" : "Open Folder…", systemImage: "folder")
                    .foregroundStyle(.white)
                    .padding(.horizontal, compact ? 8 : 15)
                    .frame(height: compact ? 27 : 36)
                    .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: EditSurfaceStyle.corner))
            }
            .amberPrimary(emphasized: false, inset: false)
            .overlay {
                RoundedRectangle(cornerRadius: EditSurfaceStyle.corner)
                    .strokeBorder(.white.opacity(0.3)).allowsHitTesting(false)
            }
        }
        .font(.system(size: compact ? 12 : 14, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// A local six-second storyboard, independent of media, project history and the player.
struct StudioDemo82: View {
    let height: CGFloat
    let compact: Bool
    let motionAllowed: Bool
    let perform: (HomeAction) -> Void

    private static let shots = ["studio", "road2", "watch", "studio"]
    private static let frames = 144
    @State private var frame = 0
    @State private var playing = true
    @State private var effects = true

    private var dense: Bool { compact || height < 300 }
    private var hasTracks: Bool { height >= 225 }
    private var running: Bool { playing && motionAllowed && hasTracks }
    var body: some View {
        VStack(spacing: 0) {
            Button { perform(.newProject) } label: {
                StudioReel83(frame: frame, shots: Self.shots, effects: effects && hasTracks)
                    .overlay {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.25),
                            .init(color: .black.opacity(0.39), location: 0.57),
                            .init(color: .black.opacity(0.88), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        LinearGradient(colors: [.black.opacity(0.46), .clear], startPoint: .bottomLeading, endPoint: .topTrailing)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New Project")
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: dense ? 5 : 8) {
                    Text("Create a multitrack project")
                        .font(.system(size: dense ? 17 : 25, weight: .bold))
                    if height >= 105 {
                        Text(dense ? "Drop videos here to get started." : "Drop videos here or choose a template to get started.")
                            .font(.system(size: dense ? 12 : 14))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    HomeLaunch82(studio: true, compact: dense, perform: perform)
                        .padding(.top, dense ? 1 : 6)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .padding(dense ? 10 : 22)
            }
            if hasTracks { timeline }
        }
        .background(EditSurfaceStyle.monitor)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.13)).allowsHitTesting(false)
        }
        .task(id: running) {
            guard running, frame < Self.frames else { return }
            // One pass only. Stop immediately on manual selection, deactivation or dismissal.
            let start = ContinuousClock.now
            let first = frame
            for next in (first + 1)...Self.frames {
                do { try await Task.sleep(until: start + .milliseconds((next - first) * 1000 / 24), clock: .continuous) }
                catch { return }
                guard !Task.isCancelled, playing else { return }
                frame = next
            }
            playing = false
        }
    }

    private var timeline: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                if motionAllowed {
                    Button {
                        if frame >= Self.frames { frame = 0 }
                        playing.toggle()
                    } label: {
                        Image(systemName: running ? "pause.fill" : "play.fill")
                            .frame(width: 24, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(running ? "Pause sample" : "Play sample")
                }
                Text("Sample timeline").fontWeight(.semibold)
                Button {
                    effects.toggle()
                } label: {
                    Label("Effects", systemImage: effects ? "wand.and.stars" : "wand.and.rays")
                        .foregroundStyle(effects ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.secondary)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background((effects ? EditSurfaceStyle.overlayAccent : Color.white).opacity(0.11),
                                    in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(effects ? "Show original images" : "Show sample effects")
                .lineLimit(1)
                Spacer(minLength: 0)
                if !dense {
                    Text("Drag to preview").foregroundStyle(EditSurfaceStyle.secondary)
                }
                Text(String(format: "00:%02d:%02d", frame / 24, frame % 24))
                    .monospacedDigit().foregroundStyle(EditSurfaceStyle.overlayAccent)
            }
            .font(.system(size: dense ? 11 : 12))
            .frame(height: 20)
            HStack(spacing: 8) {
                VStack(spacing: 3) {
                    Text("V2").frame(height: 16)
                    Text("V1").frame(height: dense ? 22 : 32)
                    Text("A1").frame(height: 16)
                }
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(EditSurfaceStyle.secondary)
                .frame(width: 24)
                .padding(.top, 9)
                GeometryReader { geo in
                    let width = geo.size.width
                    let x = width * CGFloat(frame) / CGFloat(Self.frames)
                    ZStack(alignment: .topLeading) {
                        StudioTracks82(shots: Self.shots, dense: dense, width: width, effects: effects)
                        Rectangle().fill(EditSurfaceStyle.playhead)
                            .frame(width: 2).offset(x: x - 1)
                        Path { p in
                            p.move(to: CGPoint(x: x - 5, y: 0))
                            p.addLine(to: CGPoint(x: x + 5, y: 0))
                            p.addLine(to: CGPoint(x: x, y: 7))
                            p.closeSubpath()
                        }.fill(EditSurfaceStyle.playhead)
                    }
                    .frame(width: width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        playing = false
                        let progress = min(1, max(0, value.location.x / max(1, width)))
                        frame = Int((progress * CGFloat(Self.frames)).rounded())
                    })
                }
            }
            .frame(height: dense ? 69 : 79)
        }
        .padding(.horizontal, dense ? 10 : 15)
        .padding(.vertical, dense ? 6 : 10)
        .background(EditSurfaceStyle.nav)
    }
}

private struct StudioTracks82: View {
    let shots: [String]
    let dense: Bool
    let width: CGFloat
    let effects: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            SwiftUI.Canvas { context, size in
                for i in 0...48 {
                    let tick = CGRect(x: size.width * CGFloat(i) / 48, y: 0, width: 1, height: i % 4 == 0 ? 6 : 3)
                    context.fill(Path(tick), with: .color(.white.opacity(0.36)))
                }
            }.frame(height: 6)
            HStack(spacing: 2) {
                ForEach(shots.indices, id: \.self) { i in
                    let cue = StudioReel83.cues[i]
                    RoundedRectangle(cornerRadius: 3)
                        .fill(effects ? cue.tint : .white.opacity(0.06))
                        .overlay {
                            Label(cue.name, systemImage: cue.icon)
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .opacity(effects ? 1 : 0.55)
                        }
                }
            }.frame(height: 16)
            HStack(spacing: 2) {
                ForEach(shots.indices, id: \.self) { i in
                    Color.clear.overlay {
                        if let image = HomeArtwork.image(shots[i]) {
                            HStack(spacing: 0) {
                                ForEach(0..<(dense ? 2 : 3), id: \.self) { _ in
                                    Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }.clipped()
                                }
                            }
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 3))
                }
            }.frame(height: dense ? 22 : 32)
            SwiftUI.Canvas { context, size in
                var bars = Path()
                for x in stride(from: 0.0, to: Double(size.width), by: 2) {
                    let h = 2 + abs(sin(x * 0.043) * 6 + cos(x * 0.31) * 4 + sin(x * 1.7) * 3)
                    bars.addRect(CGRect(x: x, y: (16 - h) / 2, width: 1, height: h))
                }
                context.fill(bars, with: .color(.white.opacity(0.68)))
            }
            .frame(height: 16)
            .background(Color(red: 0.09, green: 0.35, blue: 0.35), in: RoundedRectangle(cornerRadius: 3))
        }.frame(width: width)
    }
}
