// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI

struct SourceMonitorView: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var viewer: SourceMonitor
    @State private var choosingTargets = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                EditSurfaceStyle.monitor
                if let error = viewer.error {
                    Text(error).multilineTextAlignment(.center).padding(8)
                } else if let still = viewer.image {
                    Image(nsImage: still).resizable().scaledToFit()
                        .accessibilityLabel("Source image")
                } else if viewer.ready {
                    SourceMovie(player: viewer.player)
                } else if viewer.source != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Text(viewer.comparing ? "Choose a movie from Media to compare." : "Choose a source or select one in Media.")
                        .multilineTextAlignment(.center).padding(8)
                }
            }.foregroundStyle(.white).clipped()
                .previewScrub { beginSourceScrub() }
            VStack(spacing: 4) {
                scrubber.frame(height: 20).previewScrub { beginSourceScrub() }
                if let shot = viewer.shot {
                    if viewer.comparing {
                        HStack(spacing: 6) {
                            marks
                            Spacer(minLength: 0)
                            proposal
                        }.frame(height: 20)
                        HStack(spacing: 6) {
                            Button("Cancel") { model.returnToSequence() }
                            Spacer(minLength: 0)
                            target(shot)
                            Spacer(minLength: 0)
                            Button("Replace Picture") { model.replacePicture() }
                                .disabled(!model.canReplacePicture)
                                .help(model.replacementIssue ?? "Replace only this picture. Keep all audio and cuts.")
                        }.frame(height: 20)
                    } else {
                        HStack {
                            Text("Used \(interval(shot.clip.sourceIn, shot.clip.sourceOut))")
                                .font(EditSurfaceStyle.clock).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            target(shot)
                        }.frame(height: 20)
                        HStack {
                            Button("Return to Sequence") { model.returnToSequence() }
                            Spacer(minLength: 4)
                            Button("Try Another Shot…") { model.tryAnotherShot() }
                                .disabled(!viewer.ready || model.busy != nil)
                        }.frame(height: 20)
                    }
                } else {
                    marks.frame(height: 20)
                    placement.frame(height: 20)
                }
            }.padding(.horizontal, 12).frame(height: 78)
        }.font(EditSurfaceStyle.command).controlSize(.small)
            .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in viewer.update() }
            .onChange(of: model.generation, initial: true) { _, revision in
                if let shot = viewer.shot, shot.generation != revision { viewer.selectionChanged() }
            }
            .onDisappear { viewer.pause() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Label {
                Text("Source")
            } icon: {
                Image(systemName: "film").foregroundStyle(EditSurfaceStyle.overlayAccent)
            }.font(EditSurfaceStyle.title).fixedSize()
            if let source = viewer.source {
                Text(source.url.lastPathComponent).font(EditSurfaceStyle.metadata)
                    .lineLimit(1).truncationMode(.middle).help(source.url.path)
            }
            Spacer(minLength: 0)
            if viewer.comparing {
                Menu("Choose Shot") {
                    ForEach(model.project.sources.filter { $0.audioOnly != true && $0.isStill != true }) { source in
                        Button("\(source.url.lastPathComponent) · \(source.url.deletingLastPathComponent().path)") {
                            model.chooseShot(source)
                        }
                    }
                }.fixedSize().disabled(model.busy != nil)
            } else if viewer.shot != nil {
                if viewer.matched, let anchor = viewer.shot?.playhead {
                    MatchBadge(player: model.player, anchor: anchor)
                }
            } else {
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    model.loadViewer(url)
                }.disabled(model.busy != nil)
            }
        }.padding(.horizontal, 12).frame(height: 32)
    }

    private func beginSourceScrub() -> PreviewScrub? {
        guard model.busy == nil, viewer.ready, viewer.source?.isStill != true, viewer.limit > 0 else { return nil }
        let id = viewer.openID, resume = viewer.playing
        if model.player.playing { model.player.pause() }
        return PreviewScrub.frames(viewer.position,in:0..<viewer.limit,move:{ [weak viewer, weak model] tick, _ in
            guard let viewer, viewer.openID == id, model?.busy == nil else { return }
            viewer.seek(tick)
        },end:{ [weak viewer, weak model] allow in
            guard let viewer, viewer.openID == id, model?.busy == nil, allow, resume, !viewer.playing else { return }
            viewer.toggle()
        })
    }

    private var scrubber: some View {
        let times = viewer.source?.presentationTimes ?? []
        return HStack(spacing: 5) {
            Button("Previous Source Frame", systemImage: "backward.end.fill") {
                viewer.moveByPicture(forward: false)
            }.disabled(times.isEmpty || viewer.position <= (times.first ?? 0))
            Button("Play or pause Source", systemImage: viewer.playing ? "pause.fill" : "play.fill") {
                if model.player.playing { model.player.pause() }
                viewer.toggle()
            }.disabled(viewer.source?.isStill == true).font(.system(size: 16)).frame(width: 26)
            Button("Next Source Frame", systemImage: "forward.end.fill") {
                viewer.moveByPicture(forward: true)
            }.disabled(times.isEmpty || viewer.position >= (times.last ?? 0))
            Slider(value: Binding(get: { Double(viewer.position) }, set: { viewer.seek(Int64(exactly: $0.rounded(.down)) ?? viewer.limit) }),
                   in: 0...Double(max(1, viewer.limit))).controlSize(.mini).tint(EditSurfaceStyle.overlayAccent).accessibilityLabel("Source time")
            Text(EditSurfaceStyle.time(viewer.position)).fixedSize()
        }.buttonStyle(.borderless).font(EditSurfaceStyle.clock)
            .labelStyle(.iconOnly).disabled(!viewer.ready || model.busy != nil)
    }

    private var marks: some View {
        HStack(spacing: 6) {
            Button("In") { viewer.setMark(start: true, step: model.tick) }
            Text(interval(viewer.input, viewer.output)).font(EditSurfaceStyle.clock)
                .lineLimit(1).minimumScaleFactor(0.8)
            Button("Out") { viewer.setMark(start: false, step: model.tick) }
        }.disabled(!viewer.ready || model.busy != nil)
    }

    private func interval(_ start: Int64, _ end: Int64) -> String {
        String(format: "%.3f–%.3f s", Double(start) / Double(NLETime.scale), Double(end) / Double(NLETime.scale))
    }

    private func target(_ shot: NLEShot) -> some View {
        let range = interval(shot.clip.start, shot.clip.end)
        return Text("\(shot.trackCode) · \(range)")
            .font(EditSurfaceStyle.clock).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.75)
            .help("\(shot.trackName) · \(range) · Out is exclusive.")
    }

    @ViewBuilder private var proposal: some View {
        if let issue = model.replacementIssue {
            Text(issue.components(separatedBy: ". ").first ?? issue)
                .font(EditSurfaceStyle.metadata).lineLimit(1).minimumScaleFactor(0.8)
                .help(issue).accessibilityLabel(issue)
        } else if case .success(let range) = viewer.proposal {
            Text("Use \(interval(range.lowerBound, range.upperBound))")
                .font(EditSurfaceStyle.clock).lineLimit(1).minimumScaleFactor(0.75)
                .help("\((range.upperBound - range.lowerBound) / model.tick) frames · Audio unchanged.")
        }
    }

    private var placement: some View {
        let plan = Result { try model.routing.placement(in: model.sequence, video: viewer.source?.audioOnly != true, audio: viewer.hasAudio) }
        return HStack(spacing: 4) {
            Button("Track Targets", systemImage: "arrow.triangle.branch") { choosingTargets = true }
                .labelStyle(.iconOnly)
                .help("Choose video and audio destinations independently.")
                .guideOverlay(choosingTargets ? "tracks-put-a-cutaway-above-dialogue" : "")
                .popover(isPresented: $choosingTargets) {
                    SequenceTargets(model: model).frame(width: 230).padding()
                }
            switch plan {
            case .success(let target):
                Text(target.label).font(EditSurfaceStyle.metadata).lineLimit(1).minimumScaleFactor(0.7)
                    .help(target.label).foregroundStyle(EditSurfaceStyle.overlayAccent)
                Button("Insert") { model.placeViewer(overwrite: false) }
                Button("Overwrite") { model.placeViewer(overwrite: true) }
            case .failure(let issue):
                Text(issue.localizedDescription).lineLimit(1).help(issue.localizedDescription)
                    .font(EditSurfaceStyle.metadata).foregroundStyle(.orange)
            }
        }.disabled(!viewer.ready || viewer.input >= viewer.output || model.busy != nil)
    }
}

/// Keep the video unobstructed. The transport below handles Source commands.
private struct SourceMovie: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.allowsVideoFrameAnalysis = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Keep the saved return position, but show a match only while both pictures agree.
private struct MatchBadge: View {
    @ObservedObject var player: NLEPlayback
    let anchor: Int64
    var body: some View {
        if !player.playing && player.position == anchor {
            Label("Matched", systemImage: "checkmark")
                .font(EditSurfaceStyle.metadata)
                .accessibilityLabel("Matched source frame")
        }
    }
}
