// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

struct LiveMulticamView: View {
    @ObservedObject var model: SequenceEditor
    @Binding var dirty: Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var desk = LiveMulticam()
    @State private var revision: UInt64 = 0
    @State private var problem = ""
    var start: Int64
    private var cameras: [NLECameraAngle] { model.sequence.cameraAngles?.filter { $0.lane == nil } ?? [] }
    private var last: Int64 { max(0, model.sequence.duration - 1) / model.tick }
    private var frame: Int64 { min(last, desk.position / model.tick) }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(desk.status).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("Click or 1–4 to cut · Shift + 1–4 to cue").foregroundStyle(.secondary)
                Text(desk.drops.map { "\($0) drops" } ?? "Drops —").foregroundStyle((desk.drops ?? 0) > 0 ? Color.orange : .secondary)
                    .help("Dropped frames reported by the media decoders during live preview.")
            }.font(.caption)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(Array(cameras.enumerated()), id: \.element.id) { n, angle in
                    tile(n, angle)
                }
            }
            HStack {
                Button(desk.playing ? "Pause" : "Play", systemImage: desk.playing ? "pause.fill" : "play.fill") {
                    if desk.playing { desk.pause() } else { desk.play() }
                }.keyboardShortcut(.space, modifiers: [])
                Button("Previous", systemImage: "backward.frame.fill") { desk.seek(desk.position - model.tick) }.disabled(frame == 0)
                Slider(value: Binding(get: { Double(frame) }, set: {
                    desk.seek(min(last, max(0, Int64($0.rounded()))) * model.tick)
                }), in: 0...Double(max(1, last)), step: 1).amberControl()
                Button("Next", systemImage: "forward.frame.fill") { desk.seek(desk.position + model.tick) }.disabled(frame >= last)
                Text(SequenceText.timestamp(desk.position)).monospacedDigit()
                Button("Take") { if let id = desk.preview { desk.take(id) } }
                    .keyboardShortcut(.return, modifiers: []).disabled(desk.preview == nil)
            }.labelStyle(.iconOnly).disabled(!desk.ready)
            HStack {
                Menu("Cuts · \(desk.boundaries.count)") {
                    ForEach(desk.boundaries, id: \.self) { cut in
                        Button(SequenceText.timestamp(cut)) { desk.seek(cut) }
                    }
                }.fixedSize().disabled(desk.boundaries.isEmpty)
                if let cut = desk.nearest {
                    Text("Roll " + SequenceText.timestamp(cut)).font(.caption.monospacedDigit())
                    Group {
                        Button("−1f") { desk.roll(-model.tick) }
                        Button("+1f") { desk.roll(model.tick) }
                    }.disabled(desk.playing)
                }
                Spacer()
                Button("Reset") { desk.reset(); problem = "" }.disabled(!desk.changed)
                Button("Apply Cuts") { commit() }.amberPrimary().disabled(!desk.changed)
            }
            if !desk.issue.isEmpty || !problem.isEmpty {
                Text(problem.isEmpty ? desk.issue : problem).font(.caption).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .task {
            model.player.pause()
            revision = model.generation
            await desk.prepare(model.project, index: model.sequenceIndex, offline: model.offline,
                               proxies: model.proxyEnabled, start: start)
        }
        .onChange(of: desk.changed) { _, value in dirty = value }
        .onDisappear { desk.close() }
        .previewScrub {
            guard last > 0 && desk.ready else { return nil }
            return PreviewScrub.frames(desk.position, in: 0..<model.sequence.duration, move: { tick, _ in desk.seek(tick) })
        }
    }

    private func tile(_ n: Int, _ angle: NLECameraAngle) -> some View {
        let monitor = desk.screens[angle.id]
        let active = desk.active == angle.id, cued = desk.preview == angle.id
        let available = monitor?.available(at: desk.position) == true
        let digit = String(n + 1)
        return VStack(spacing: 2) {
            Button { desk.take(angle.id) } label: {
                ZStack {
                    Color.black
                    if let monitor {
                        CameraScreen(player: monitor.player).opacity(available ? 1 : 0)
                        if !available { Text("Outside sync range") }
                    } else { Text(desk.ready ? "Missing camera · Relink in Media" : "Waiting for camera") }
                }.frame(height: 106).clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(active ? EditSurfaceStyle.accent : cued ? Color.white : .clear, lineWidth: 3))
            }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character(digit)), modifiers: []).disabled(!available)
            HStack {
                Text(digit + (active ? " · LIVE" : cued ? " · NEXT" : "")).bold()
                    .foregroundStyle(active ? EditSurfaceStyle.accent : Color.primary)
                Text(monitor?.filename ?? "—").lineLimit(1).truncationMode(.middle)
                Spacer()
                if monitor?.proxy == true { Text("Proxy") }
                Button("Cue") { desk.preview = angle.id }.buttonStyle(.borderless)
                    .keyboardShortcut(KeyEquivalent(Character(digit)), modifiers: [.shift])
                    .disabled(active || !available)
            }.font(.caption)
        }
    }

    private func commit() {
        desk.pause()
        guard let next = desk.draft, revision == model.generation, !model.closed, model.busy == nil else {
            problem = "Sequence changed. Reopen Live Multicam."
            return
        }
        do {
            try model.commit(next)
            model.player.seek(desk.position)
            dirty = false
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

private struct CameraScreen: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = AVPlayerLayer(player: player)
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        if let layer = view.layer as? AVPlayerLayer, layer.player !== player { layer.player = player }
    }
}
