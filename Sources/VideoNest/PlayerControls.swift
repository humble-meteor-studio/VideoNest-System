// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit
import SwiftUI

/// The overlay never changes the video surface's size. Keep the centre buttons
/// fixed even when a file has no soundtrack or cannot use the system routes.
struct PlayerControls: View {
    let transport: PlayerTransport
    let playerView: AVPlayerView
    @ObservedObject var footer: FullScreenFooter
    let sidebarWidth: CGFloat
    let subtitles: String
    @Binding var placement: UnitPoint?
    @State private var drag: CGSize?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerPreferences.skipInterval) private var interval = PlayerPreferences.defaultSkipSeconds
    @State private var scrub: Double?
    @State private var choosingSpeed = false

    struct Layout {
        let frame: CGRect
        let compact: Bool
        private let travel: CGSize
        private let left: CGFloat

        init(size: CGSize, sidebar: CGFloat, placement: UnitPoint? = nil) {
            let width = min(458, max(0, size.width - sidebar - 24))
            compact = width < 398
            let height: CGFloat = compact ? 154 : 100
            let gap = min(162, max(62, size.height * 0.175))
            left = sidebar + 12
            // Keep the preferred position relative to the window. Opening the
            // sidebar constrains the displayed position without overwriting it.
            travel = CGSize(width: max(0, size.width - width - 24),
                            height: max(0, size.height - height - 8 - 62))
            let x = 12 + (placement?.x ?? 0.5) * travel.width
            let y = if let placement { 8 + placement.y * travel.height } else { size.height - height - gap }
            frame = CGRect(x: max(left, x), y: max(8, y), width: width, height: height)
        }

        func moved(by delta: CGSize) -> CGRect {
            CGRect(x: min(12 + travel.width, max(left, frame.minX + delta.width)),
                   y: min(8 + travel.height, max(8, frame.minY + delta.height)),
                   width: frame.width, height: frame.height)
        }

        func position(after delta: CGSize) -> UnitPoint {
            let result = moved(by: delta)
            return UnitPoint(x: travel.width > 0 ? (result.minX - 12) / travel.width : 0.5,
                             y: travel.height > 0 ? (result.minY - 8) / travel.height : 1)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = Layout(size: proxy.size, sidebar: sidebarWidth, placement: placement)
            let frame = layout.moved(by: drag ?? .zero)
            let visible = footer.isVisible
            if !subtitles.isEmpty {
                let bottomInset: CGFloat = if visible && proxy.size.height - frame.maxY < 144 {
                    proxy.size.height - frame.minY + 10
                } else {
                    visible || footer.isBottomBarVisible ? 62 : 24
                }
                Text(subtitles)
                    .font(.title3.weight(.medium)).multilineTextAlignment(.center)
                    .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.black.opacity(0.78), in: .rect(cornerRadius: 6))
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.leading, sidebarWidth)
                    .padding(.bottom, bottomInset)
                    .allowsHitTesting(false)
            }
            TimelineView(.animation(minimumInterval: 0.1, paused: !visible)) { _ in
                panel(compact: layout.compact)
            }
            .padding(.horizontal, layout.compact ? 10 : 16)
            .frame(width: frame.width, height: frame.height)
            .foregroundStyle(EditSurfaceStyle.icon)
            .buttonStyle(.plain)
            .overlay(alignment: .top) {
                Capsule().fill(.white.opacity(drag == nil ? 0.38 : 0.8))
                    .frame(width: 32, height: 3).padding(.top, 6)
                    .allowsHitTesting(false)
            }
            .background {
                // Only the glass behind the controls handles movement. Sliders
                // and buttons keep their own tracking and accessibility actions.
                PanelDragSurface { delta, ended in
                    if ended {
                        if let delta { placement = layout.position(after: delta) }
                        drag = nil
                    } else { drag = delta }
                } reset: {
                    placement = nil
                }
            }
            .glassEffect(.regular, in: .rect(cornerRadius: 21))
            .position(x: frame.midX, y: frame.midY)
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 20)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: visible)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .onChange(of: frame, initial: true) { footer.transportFrame = frame }
        }
        .onAppear { footer.show() }
        .onChange(of: drag != nil) { footer.setInteraction(.moving, active: drag != nil) }
        .onChange(of: choosingSpeed) { footer.setInteraction(.speed, active: choosingSpeed) }
        .onDisappear {
            finishSeek()
            footer.setInteraction(.moving, active: false)
            footer.setInteraction(.volume, active: false)
            footer.setInteraction(.speed, active: false)
            footer.transportFrame = .zero
        }
    }

    @ViewBuilder private func panel(compact: Bool) -> some View {
        VStack(spacing: compact ? 4 : 9) {
            if compact {
                transportButtons
                volumeControls
                timeBar
                tools
            } else {
                ZStack {
                    HStack(spacing: 0) {
                        volumeControls
                        Spacer(minLength: 0)
                        tools
                    }
                    transportButtons
                }
                timeBar
            }
        }
    }

    private var transportButtons: some View {
        HStack(spacing: 0) {
            arrow(-1)
            control(transport.isPlaying ? "Pause" : "Play",
                    icon: transport.isPlaying ? "pause.fill" : "play.fill",
                    size: 26, width: 40, action: transport.togglePlaying)
            arrow(1)
        }
        .frame(height: 37)
    }

    private func arrow(_ direction: Int) -> some View {
        let forward = direction > 0
        let useSkip = transport.usesTimedSkip
        let seconds = max(1, interval)
        let skip = (forward ? "Skip Forward " : "Skip Back ") + String(seconds) + (seconds == 1 ? " Second" : " Seconds")
        let step = forward ? "Next Frame" : "Previous Frame"
        let enabled = useSkip ? transport.canSkip : transport.canStep(direction)
        return control(useSkip ? skip : step, icon: forward ? "forward.end.fill" : "backward.end.fill",
                       size: 16, width: 32) {
            if useSkip { transport.skip(Double(direction * seconds)) }
            else { transport.step(direction) }
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.35)
    }

    @ViewBuilder private var volumeControls: some View {
        if transport.hasAudio {
            HStack(spacing: 2) {
                let muted = transport.muted
                let icon = muted ? "speaker.slash.fill" : transport.volume == 0 ? "speaker.fill" :
                    transport.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"
                control(muted ? "Unmute" : "Mute", icon: icon, action: transport.toggleMute)
                    .foregroundStyle(muted ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
                if transport.supportsVolume {
                    Slider(value: Binding(get: { transport.volume }, set: transport.setVolume),
                           in: 0...1, onEditingChanged: { footer.setInteraction(.volume, active: $0) })
                        .amberControl().frame(width: 80)
                        .accessibilityLabel("Volume")
                }
            }
        }
    }

    private var timeBar: some View {
        let length = transport.duration
        let elapsed = scrub ?? transport.currentTime
        return HStack(spacing: 8) {
            Text(timestamp(elapsed))
            Slider(value: Binding(get: { min(max(0, elapsed), length) }, set: { value in
                scrub = value
                transport.previewSeek(to: value)
            }), in: 0...(length > 0 ? length : 1), onEditingChanged: { editing in
                if editing { footer.setInteraction(.position, active: true) }
                else { finishSeek() }
            })
            .overlay(alignment: .bottom) {
                let ranges = transport.damage
                if !ranges.isEmpty {
                    DamageBand(ranges: ranges, duration: length)
                        .frame(height: 4).padding(.horizontal, 6).offset(y: 2)
                }
            }
            .amberControl()
            .disabled(length <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityValue(timestamp(elapsed))
            .accessibilityAdjustableAction { direction in
                let delta = Double(max(1, interval))
                transport.seek(to: transport.currentTime + (direction == .increment ? delta : -delta))
            }
            Text(length > 0 ? timestamp(length) : "–:––")
        }
        .foregroundStyle(.white.opacity(0.7))
        .font(EditSurfaceStyle.clock).lineLimit(1)
    }

    private func finishSeek() {
        if let scrub { transport.seek(to: scrub) }
        scrub = nil
        footer.setInteraction(.position, active: false)
    }

    private var tools: some View {
        HStack(spacing: 2) {
            if transport.supportsSystemControls {
                PlayerSystemControls(playerView: playerView) { footer.setInteraction(.routes, active: $0) }
            }
            if transport.supportsRate {
                control("Playback Speed", icon: "speedometer") { choosingSpeed.toggle() }
                    .foregroundStyle(choosingSpeed || transport.rate != 1 ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
                    .accessibilityValue(transport.rate.formatted() + "×")
                    .popover(isPresented: $choosingSpeed) {
                        Picker("Playback Speed", selection: Binding(get: { transport.rate }, set: transport.setRate)) {
                            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                                Text(rate.formatted() + "×").tag(rate)
                            }
                        }.pickerStyle(.radioGroup).amberControl().padding()
                    }
            }
            let full = footer.isFullScreen
            control(full ? "Exit Full Screen" : "Enter Full Screen",
                    icon: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                playerView.window?.toggleFullScreen(nil)
            }.foregroundStyle(full ? EditSurfaceStyle.overlayAccent : EditSurfaceStyle.icon)
        }
    }

    private func control(_ title: String, icon: String, size: CGFloat = 16, width: CGFloat = 28,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .medium))
                .frame(width: width, height: max(28, size + 8)).contentShape(Rectangle())
        }.help(title).accessibilityLabel(title)
    }

    private func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int32.max) else { return "–:––" }
        let t = Int(seconds)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%02d:%02d", t / 60, t % 60)
    }
}

private struct PanelDragSurface: NSViewRepresentable {
    let move: (CGSize?, Bool) -> Void
    let reset: () -> Void

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.handlers = self
        view.toolTip = "Drag to move controls. Double-click to reset."
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.handlers = nil
    }

    final class Surface: NSView {
        var handlers: PanelDragSurface?
        private var start: CGPoint?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { start = nil; handlers?.reset() }
            else { start = event.locationInWindow }
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let point = event.locationInWindow
            handlers?.move(CGSize(width: point.x - start.x, height: start.y - point.y), false)
        }
        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            let point = event.locationInWindow
            let delta = CGSize(width: point.x - start.x, height: start.y - point.y)
            handlers?.move(hypot(delta.width, delta.height) >= 3 ? delta : nil, true)
        }
    }
}
