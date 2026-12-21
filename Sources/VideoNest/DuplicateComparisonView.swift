// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import SwiftUI

struct DuplicateComparisonView: View {
    @ObservedObject var player: DuplicateComparisonPlayer
    let files: [DuplicateFile]
    let offsets: [URL: Double]
    @Binding var selected: URL?
    let health: HealthScan
    let expanded: Bool
    var paneActions: DuplicatePaneActions? = nil
    let toggleExpanded: () -> Void

    private struct Input: Equatable {
        let url: URL
        let offset: Double
    }

    private var paired: Bool { files.count == 2 }
    private func letter(_ url: URL) -> String { files.first?.url == url ? "A" : "B" }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { proxy in
                let split = paired && !player.solo
                let width = split ? max(0, (proxy.size.width - 10) / 2) : proxy.size.width
                // Keep both layers attached while switching. A/B changes only
                // visibility, never the active player item or its timestamp.
                ForEach(files) { file in
                    let hidden = player.solo && player.focus != file.url
                    pane(file)
                        .frame(width: width, height: proxy.size.height)
                        .offset(x: split && file.url != files.first?.url ? width + 10 : 0)
                        .opacity(hidden ? 0 : 1)
                        .allowsHitTesting(!hidden)
                        .accessibilityHidden(hidden)
                }
            }
            controls
        }
        .previewScrub { player.beginScrub() }
        .task(id: files.map { Input(url: $0.url, offset: offsets[$0.url] ?? 0) }) {
            await player.load(files, offsets: offsets, selected: selected)
        }
        .onChange(of: selected) { if let selected { player.select(selected) } }
        .onChange(of: player.focus) {
            if let focus = player.focus, files.contains(where: { $0.url == focus }), selected != focus {
                selected = focus
            }
        }
        .onDisappear { player.stop() }
    }

    private func pane(_ file: DuplicateFile) -> some View {
        let side = player.sides.first { $0.url == file.url }
        let active = player.focus == file.url && paired
        let finding = health.findings[file.url]
        let status = finding?.stamp == player.stamps[file.url] && finding?.stamp != nil
            ? finding?.result.status ?? .unchecked : .unchecked
        return Button { player.select(file.url) } label: {
            VStack(spacing: 4) {
                ZStack {
                    Color.black
                    if player.loading {
                        ProgressView().controlSize(.small).colorScheme(.dark)
                    } else if let side, player.failure == nil {
                        ComparisonSurface(player: side.player).allowsHitTesting(false)
                    } else {
                        Label(player.failure ?? (player.stamps[file.url] == nil
                              ? "File changed or unavailable. Scan again."
                              : "A/B preview unavailable for this file. Select this pane, then choose Open in Player for additional format support."),
                              systemImage: "film")
                            .foregroundStyle(.white).font(.callout).multilineTextAlignment(.leading).padding(10)
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(active ? EditSurfaceStyle.accent : .clear, lineWidth: 2)
                }
                HStack(spacing: 6) {
                    if paired {
                        Text(letter(file.url)).font(.caption.bold())
                            .foregroundStyle(active ? EditSurfaceStyle.accent : .secondary)
                    }
                    Text(file.url.lastPathComponent).font(.callout.weight(.medium))
                        .truncationMode(.middle).help(file.url.path)
                    Spacer(minLength: 0)
                    if let side {
                        Text(clock(side.start + player.position, precise: true))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                HStack(spacing: 6) {
                    Text(side.map(videoSummary) ?? " ").lineLimit(1).minimumScaleFactor(0.85)
                        .help("Resolution, codec, frame rate, average file bitrate and full duration")
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    Text(side.map(trackSummary) ?? " ").lineLimit(1).minimumScaleFactor(0.85)
                        .help(side.map(trackDetails) ?? "Track information unavailable")
                    Spacer(minLength: 0)
                    Label(status.rawValue, systemImage: status.symbol)
                        .foregroundStyle(status.tint).fixedSize()
                        .help("Video health · " + status.rawValue)
                }
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let actions = paneActions {
                DuplicatePaneMenu(actions: actions, target: .init(file, group: actions.review.index, files: files))
            }
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func videoSummary(_ side: DuplicateComparisonPlayer.Side) -> String {
        var labels = [String]()
        if let video = side.info.videoTracks.first {
            if let w = video.width, let h = video.height {
                labels.append(video.swapsAxes ? "\(h)×\(w)" : "\(w)×\(h)")
            }
            if let codec = video.codec_name { labels.append(codec.uppercased()) }
            if let rate = video.frameRate { labels.append(rate.formatted(.number.precision(.fractionLength(0...2))) + " fps") }
        }
        let mbps = Double(side.stamp.size) * 8 / side.duration / 1_000_000
        labels.append(mbps.formatted(.number.precision(.fractionLength(1...2))) + " Mbps")
        labels.append(clock(side.duration))
        return labels.joined(separator: " · ")
    }

    private func trackSummary(_ side: DuplicateComparisonPlayer.Side) -> String {
        let audio = side.info.audioTracks
        let subs = side.info.subtitleTracks.count
        var labels: [String] = []
        if audio.count > 1 {
            labels.append("\(audio.count) audio tracks")
        } else if let first = audio.first {
            let codec = first.codec_name?.uppercased() ?? "Audio"
            let channels = first.channels.map { " \($0)ch" } ?? ""
            labels.append(codec + channels)
        } else {
            labels.append("No audio")
        }
        labels.append("\(subs) embedded " + (subs == 1 ? "sub" : "subs"))
        return labels.joined(separator: " · ")
    }

    private func trackDetails(_ side: DuplicateComparisonPlayer.Side) -> String {
        let tracks = side.info.audioTracks + side.info.subtitleTracks
        guard !tracks.isEmpty else { return "No audio or embedded subtitles" }
        return tracks.prefix(16).map { track in
            [track.codec_type == "audio" ? "Audio" : "Subtitle", track.codec_name?.uppercased(),
             track.channels.map { DuplicateText.count($0, "channel") }, track.sample_rate.map { "\($0) Hz" },
             track.language, track.title].compactMap { $0 }.joined(separator: " · ")
        }.joined(separator: "\n")
    }

    private func clock(_ seconds: Double, precise: Bool = false) -> String {
        let digits = precise ? 3 : 0
        return Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600
            ? .hourMinuteSecond(padHourToLength: 1, fractionalSecondsLength: digits)
            : .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: digits)))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Group {
                control("Previous frame", "backward.end.fill") { player.step(-1) }
                control(player.playing ? "Pause" : "Play", player.playing ? "pause.fill" : "play.fill",
                        player.togglePlayback)
                control("Next frame", "forward.end.fill") { player.step(1) }
                Text(clock(player.position)).font(.caption.monospacedDigit())
                Slider(value: Binding(get: { player.position }, set: player.seek),
                       in: 0...max(0.001, player.duration), onEditingChanged: player.scrub)
                    .amberControl().accessibilityLabel(paired ? "Shared timeline" : "Timeline")
                    .accessibilityValue(clock(player.position, precise: true))
                    .help(paired ? "Seek within the overlapping section" : "Seek")
                Text(clock(player.duration)).font(.caption.monospacedDigit())
            }
            .disabled(!player.ready)
            sound
            if paired {
                Picker("View", selection: Binding<URL?>(get: { player.solo ? player.focus : nil }, set: player.show)) {
                    Text("A").tag(files.first?.url)
                    Image(systemName: "rectangle.split.2x1").accessibilityLabel("Side by side").tag(URL?.none)
                    Text("B").tag(files.last?.url)
                }
                .labelsHidden().pickerStyle(.segmented).amberControl().frame(width: 108)
                .help("Show A, both videos or B. Press Tab to switch.")
            }
            control(expanded ? "Exit full screen" : "Full screen",
                    expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    toggleExpanded)
        }
        .controlSize(.small).buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: 18).fill(.clear)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
        }
    }

    private var sound: some View {
        let audible = player.sides.filter { !$0.info.audioTracks.isEmpty }
        let name = player.audio.map { paired ? "Audio " + letter($0) : "Audio on" } ?? "Muted"
        return Menu {
            Picker("Audio", selection: Binding(get: { player.audio }, set: player.listen)) {
                Text("Mute").tag(URL?.none)
                ForEach(audible, id: \.url) { side in
                    let prefix = paired ? letter(side.url) + " · " : ""
                    Text(prefix + side.url.lastPathComponent).tag(Optional(side.url))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: player.audio == nil ? "speaker.slash.fill" : "speaker.wave.2.fill")
                if paired, let url = player.audio { Text(letter(url)).font(.caption.bold()) }
            }
            .frame(width: paired ? 38 : 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(audible.isEmpty).help("Choose audio · " + name).accessibilityLabel("Choose audio · " + name)
    }

    private func control(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel(title).help(title)
    }
}

private struct ComparisonSurface: NSViewRepresentable {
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
