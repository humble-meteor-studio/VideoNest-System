// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine
import MetalKit
import SwiftUI
#if SWIFT_PACKAGE
import Nest360
#endif

typealias PresentedFrame = @MainActor @Sendable (NSWindow) -> Void

/// Sample only while waiting for the first picture. Paused layers expose their
/// displayed buffer directly. At playback speed use a temporary, non-suppressing
/// output on this item and sample at the receiving display's last refresh time.
@MainActor
final class DisplayReceipt: NSObject {
    private var link: CADisplayLink?
    private weak var view: NSView?
    private weak var item: AVPlayerItem?
    private var layer: (() -> AVPlayerLayer?)?
    private var valid: (() -> Bool)?
    private var presented: PresentedFrame?
    private var sampleOutput: AVPlayerItemVideoOutput?

    func awaitFrame(in view: NSView, item: AVPlayerItem, layer: @escaping () -> AVPlayerLayer?,
                    valid: @escaping () -> Bool, presented: @escaping PresentedFrame) {
        cancel()
        self.view = view
        self.item = item
        self.layer = layer
        self.valid = valid
        self.presented = presented
        let tick = view.displayLink(target: self, selector: #selector(refresh))
        link = tick
        tick.add(to: .main, forMode: .common)
    }

    @objc private func refresh() {
        guard let view, let item, valid?() == true else { cancel(); return }
        guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty,
              let window = view.window, window.isVisible, window.occlusionState.contains(.visible),
              window.screen != nil, let layer = layer?(), layer.isReadyForDisplay, !layer.isHidden,
              layer.opacity > 0, !layer.videoRect.isEmpty, let player = layer.player,
              player.currentItem === item, item.status == .readyToPlay else { return }
        if player.rate == 0 {
            guard layer.displayedReadOnlyPixelBuffer() != nil else { return }
        } else {
            guard let output = sampleOutput, let link else {
                let output = FrameExport.output()
                item.add(output)
                sampleOutput = output
                return
            }
            let time = output.itemTime(forHostTime: link.timestamp)
            guard time.isNumeric else { return }
            let sample = output.pixelBufferAndDisplayTime(forItemTime: time)
            guard sample.pixelBuffer != nil, sample.itemTimeForDisplay.isNumeric,
                  sample.itemTimeForDisplay <= time else { return }
        }
        let action = presented
        cancel()
        action?(window)
    }

    func cancel() {
        link?.invalidate()
        link = nil
        if let item, let sampleOutput { item.remove(sampleOutput) }
        sampleOutput = nil
        item = nil
        layer = nil
        valid = nil
        presented = nil
    }
}

struct DisplayContent: View {
    @AppStorage("displayMetadataFolder") private var includeFolder = false
    @ObservedObject var playback: Playback
    let role: DisplayRole
    let comparison: DuplicateComparisonPlayer?

    var body: some View {
        ZStack {
            Color.black
            if playback.editingVideo || playback.showsDuplicates || !playback.isHome {
                if playback.showsDuplicates {
                    if let comparison { ComparisonOutput(pair: comparison, role: role) }
                } else if playback.workspace == .editor, let editor = playback.clipEditor {
                    EditOutput(editor: editor, role: role)
                } else if playback.workspace == .studio, let player = playback.studioPlayer {
                    ProjectionOutput(player: player)
                } else if playback.workspace == .player {
                    if role == .metadata {
                        metadata
                    } else if role == .video, playback.hasVideo, let file = playback.activeFile {
                        watch(file).id(file).id(playback.reviewGeneration)
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).preferredColorScheme(.dark)
    }

    @ViewBuilder private func watch(_ file: URL) -> some View {
        let generation = playback.reviewGeneration
        let presented: PresentedFrame = { [weak playback] window in
            playback?.acknowledgePicture(file, generation: generation, external: true, window: window)
        }
        if let camera = playback.camera, camera.current == playback.queue?.currentTake {
            ProjectionOutput(player: camera, presented: playback.needsDisplayReceipt ? presented : nil)
        } else if let direct = playback.engine.hevc {
            HEVCView(session: direct, presented: playback.needsDisplayReceipt ? presented : nil)
                .id(ObjectIdentifier(direct))
        } else if !playback.cameraActive, let item = playback.player.currentItem {
            OutputLayer(player: playback.player, presented: playback.needsDisplayReceipt ? presented : nil)
                .id(ObjectIdentifier(item))
        }
    }

    @ViewBuilder private var metadata: some View {
        if let file = playback.activeFile {
            VStack(alignment: .leading, spacing: 16) {
                Label(playback.reviewing ? "Review" : "Watch", systemImage: "film").foregroundStyle(EditSurfaceStyle.icon)
                Text(file.lastPathComponent).font(.largeTitle.bold())
                if includeFolder {
                    Text(file.deletingLastPathComponent().path).foregroundStyle(.secondary)
                }
                if let position = playback.visiblePosition {
                    Text("\(position + 1) / \(playback.visibleFiles.count)").monospacedDigit()
                }
                if let label = playback.itemSource?.label { Text(label) }
            }.font(.title2).padding(36)
        }
    }
}

private struct ComparisonOutput: View {
    @ObservedObject var pair: DuplicateComparisonPlayer
    let role: DisplayRole
    var body: some View {
        if pair.ready && !pair.loading {
            HStack(spacing: 0) {
                ForEach(pair.sides, id: \.url) { side in
                    let index = pair.displaySlot(for: side.url)
                    if (role == .a && index == 0) || (role == .b && index == 1) ||
                        (role == .comparison && (!pair.solo || pair.focus == side.url)) {
                        OutputLayer(player: side.player).id(ObjectIdentifier(side.player))
                    }
                }
            }
        }
    }
}

private struct OutputLayer: NSViewRepresentable {
    let player: AVPlayer
    var presented: PresentedFrame?

    @MainActor final class Surface: NSView {
        let video = AVPlayerLayer()
        var observer: AnyCancellable?
        let receipt = DisplayReceipt()
        var presented: PresentedFrame?
        func verify() {
            guard let presented, video.isReadyForDisplay, let item = video.player?.currentItem else { return }
            receipt.awaitFrame(in: self, item: item, layer: { [weak self] in self?.video }, valid: { [weak self, weak item] in
                guard let self, let item else { return false }
                return self.video.player?.currentItem === item && item.status == .readyToPlay &&
                    self.video.isReadyForDisplay && self.presented != nil
            }, presented: presented)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { receipt.cancel() } else { verify() }
        }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.wantsLayer = true
        view.layer = view.video
        view.video.videoGravity = .resizeAspect
        view.video.player = player
        view.observer = view.video.publisher(for: \.isReadyForDisplay)
            .receive(on: RunLoop.main).sink { [weak view] _ in view?.verify() }
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        let start = view.presented == nil && presented != nil
        view.presented = presented
        if start { view.verify() }
        if presented == nil { view.receipt.cancel() }
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.receipt.cancel()
        view.observer = nil
        view.video.player = nil
    }
}

// Reuse the same decoded lens surfaces and renderer without taking ownership of
// the interactive canvas, the camera's capture receipt, or its audio clock.
private struct ProjectionOutput: NSViewRepresentable {
    @ObservedObject var player: Player
    var presented: PresentedFrame?

    func makeNSView(context: Context) -> Projection {
        let view = Projection(frame: .zero, device: player.gpu.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm
        return view
    }
    func updateNSView(_ view: Projection, context: Context) {
        view.player = player
        view.presented = presented
        view.needsDisplay = true
        view.requestInitialDisplay()
    }

    final class Projection: ReceiptSurface {
        weak var player: Player?
        override func draw(_ dirtyRect: NSRect) {
            guard let player, let image = player.image, let drawable = currentDrawable else { return }
            do {
                let buffer = try player.gpu.encode(image, direction: player.direction, target: drawable.texture,
                                                   mode: player.mode, motion: player.smoothing)
                if let presented, !image.isProxy {
                    drawable.addPresentedHandler { [weak self] output in
                        guard output.presentedTime > 0 else { return }
                        Task { @MainActor [weak self] in
                            if let window = self?.window { presented(window) }
                        }
                    }
                }
                buffer.present(drawable)
                buffer.commit()
            } catch { isHidden = true }
        }
    }
}

private struct EditOutput: View {
    @ObservedObject var editor: ClipEditor
    let role: DisplayRole
    var body: some View {
        if let model = editor.sequenceEditor {
            if role == .video {
                ProgramOutput(player: model.player, model: model)
            } else if role.interactive {
                StudioOutput(model: model, role: role)
            }
        } else if role == .video {
            let player: AVPlayer = editor.outputPreview ?? editor.player
            OutputLayer(player: player).id(ObjectIdentifier(player))
        }
    }
}

private struct ProgramOutput: View {
    @ObservedObject var player: NLEPlayback
    @ObservedObject var model: SequenceEditor
    var body: some View {
        if !model.closed, !model.checkingMedia, model.sequence.duration > 0,
           player.error == nil, model.missingSource(at: player.position) == nil,
           let frame = player.frame {
            Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
        }
    }
}

private struct StudioOutput: View {
    @ObservedObject var model: SequenceEditor
    let role: DisplayRole
    private var player: NLEPlayback { model.player }
    @State private var tracks = false
    @State private var recording = false
    @State private var sync = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label(role.rawValue, systemImage: "display").font(.headline)
                Spacer()
                Button("Dock Back") { VideoDisplays.shared.stop() }
            }.padding(.horizontal)
            if !model.closed {
                panel.disabled(model.busy != nil)
            }
        }
        .padding(10).background(EditSurfaceStyle.panel)
        .guideSection(displayHelpAnchor)
        .sheet(isPresented: $tracks) { SequenceTracksView(model: model).guideSection("tracks-add-and-arrange-tracks") }
        .sheet(isPresented: $sync) { SequenceSyncView(model: model) }
        .sheet(isPresented: $recording) { SequenceRecordingView(model: model).guideSection("recording-record-a-voice-over") }
    }

    private var displayHelpAnchor: String {
        switch role {
        case .media: "sources-import-and-organize-project-media"
        case .source: "sources-insert-a-selected-passage"
        case .inspector: "inspector-resize-and-position-a-shot"
        case .effects: "effects-build-an-effect-stack"
        case .color: "color-balance-a-shot"
        case .mixer: model.mixerHelpAnchor
        case .timeline: "edit"
        default: "displays-move-an-editing-panel"
        }
    }

    @ViewBuilder private var panel: some View {
        switch role {
        case .media: SequenceMediaPanel(model: model, player: player)
        case .source: SourceMonitorView(model: model, viewer: model.viewer)
        case .inspector: SequenceInspector(model: model)
        case .effects, .color: SequencePicturePanel(model: model, color: role == .color)
        case .mixer: SequenceMixer(model: model, player: player, close: { VideoDisplays.shared.stop() },
                                  sync: { player.pause(); sync = true }, record: { player.pause(); recording = true })
        case .timeline: timeline
        default: EmptyView()
        }
    }
    private var sequence: NLESequence { model.sequence }
    private var timeline: some View {
        NLETimelineView(model: model, manageTracks: { player.pause(); tracks = true },
                        project: model.project, sequence: sequence, player: player,
                        selection: $model.selection, seek: player.seek, edit: model.apply,
                        command: model.command, moveMark: model.moveMark, offline: model.offline,
                        moveClip: model.moveClip, dropSource: model.placeDropped,
                        trackAction: { id, action in
                            model.update { doc, i in try doc.sequences[i].changeTrack(id, action) }
                        },
                        roll: { id, delta in model.useTool(.roll(delta: delta), ids: [id]) },
                        editKey: { clip, result in
                            model.update { doc, i in
                                let edited = try result.get()
                                try TimelineKeys.apply(clip, edited: edited, to: &doc.sequences[i])
                            }
                        },
                        resize: { _ in },
                        beginDrag: { player.pause() })
            .padding(.horizontal, 12)
    }
}
