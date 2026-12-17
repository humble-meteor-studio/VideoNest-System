// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AVFoundation
import SwiftUI

struct FileInspector: View {
    @ObservedObject var playback: Playback
    var duplicate: DuplicateFile? = nil
    @State private var duplicateInfo: MediaInfo?
    @Environment(\.dismiss) private var dismiss
    @State private var completedProbe = false
    @State private var fileSize: Int64?

    private struct Probe: Equatable {
        let file: URL
        let repackaged: Bool
        let preparing: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("File Information").font(.title2.weight(.semibold))
            if let duplicate {
                // A comparison can include files outside the playback queue.
                // Never report the main player's tracks or source for these.
                let file = duplicate.url
                Text(file.lastPathComponent).font(.headline).textSelection(.enabled)
                Text(file.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(3).truncationMode(.middle)
                Form {
                    Section("Original File") {
                        LabeledContent("File Extension", value: file.pathExtension.uppercased())
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: duplicate.size, countStyle: .file))
                        LabeledContent("Modified", value: duplicate.modified.formatted())
                        if let duration = duplicateInfo?.duration {
                            LabeledContent("Duration", value: duration.formatted(.number.precision(.fractionLength(0...2))) + " s")
                        }
                    }
                    if let info = duplicateInfo {
                        trackSection("Original Video", tracks: info.videoTracks)
                        trackSection("Original Audio", tracks: info.audioTracks)
                        trackSection("Embedded Subtitles", tracks: info.subtitleTracks)
                    } else if completedProbe {
                        Text("Could not read the file’s technical details.").foregroundStyle(.secondary)
                    } else {
                        ProgressView("Reading file information…").controlSize(.small)
                    }
                }
                .formStyle(.grouped)
                .task(id: file) {
                    completedProbe = false
                    duplicateInfo = nil
                    if duplicate.unchanged, let info = try? await SystemInspector.inspect(file),
                       !Task.isCancelled, duplicate.unchanged { duplicateInfo = info }
                    if !Task.isCancelled { completedProbe = true }
                }
            } else if let take = playback.queue?.currentTake {
                CameraInspector(take: take)
            } else if let file = playback.queue?.current {
                Text(file.lastPathComponent).font(.headline).textSelection(.enabled)
                Text(file.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(3).truncationMode(.middle)

                let repackaged = playback.itemSource != nil && playback.itemSource != .original
                Form {
                    Section("Playback") {
                        if let source = playback.itemSource {
                            LabeledContent("Engine", value: "AVFoundation")
                            LabeledContent("Source", value: source.label)
                        } else {
                            LabeledContent("Status", value: pendingRoute)
                        }
                        if let reason = playback.engine.routeReason {
                            LabeledContent("Reason", value: reason)
                        }
                        if playback.engine.appliedDelayMS != 0 {
                            LabeledContent("Audio Delay", value: "\(playback.engine.appliedDelayMS) ms")
                        }
                        if let item = playback.player.currentItem, playback.phase == .ready {
                            PlaybackMeasurements(item: item).id(ObjectIdentifier(item))
                        }
                    }
                    Section("Original File") {
                        LabeledContent("File Extension", value: file.pathExtension.uppercased())
                        if let fileSize {
                            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))
                        }
                    }
                    Section(repackaged ? "Playback Media" : "Media") {
                        if let info = playback.mediaInfo {
                            if let duration = info.duration {
                                LabeledContent("Duration", value: duration.formatted(.number.precision(.fractionLength(0...2))) + " s")
                            }
                        } else if completedProbe {
                            Text("Could not read the file’s technical details.").foregroundStyle(.secondary)
                        } else {
                            ProgressView("Reading file information…").controlSize(.small)
                        }
                    }
                    if let info = playback.mediaInfo {
                        trackSection(repackaged ? "Playback Video" : "Original Video", tracks: info.videoTracks)
                        trackSection(repackaged ? "Playback Audio" : "Original Audio", tracks: info.audioTracks)
                        trackSection("Embedded Subtitles", tracks: info.subtitleTracks)
                    }
                }
                .formStyle(.grouped)
                .task(id: Probe(file: file, repackaged: repackaged, preparing: playback.preparing)) {
                    completedProbe = false
                    fileSize = nil
                    let size = await Task.detached { CacheStamp(file)?.size }.value
                    guard !Task.isCancelled else { return }
                    fileSize = size
                    await playback.inspectCurrent()
                    if !Task.isCancelled { completedProbe = true }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 570, height: 540)
    }

    private var pendingRoute: String {
        switch playback.phase {
        case .converting: "Preparing playback"
        case .cancelled: "Preparation canceled"
        case .failed: "Playback failed"
        default: "Opening file"
        }
    }

    @ViewBuilder
    private func trackSection(_ title: String, tracks: [MediaInfo.Track]) -> some View {
        if !tracks.isEmpty {
            Section(title) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    LabeledContent(track.label(number: index + 1)) {
                        Text(trackDetails(track)).multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func trackDetails(_ track: MediaInfo.Track) -> String {
        var details = [track.codec_name?.uppercased() ?? track.codec_long_name ?? "Unknown codec"]
        if let profile = track.profile { details.append(profile) }
        if let width = track.width, width > 0, let height = track.height, height > 0 { details.append("\(width) × \(height)") }
        if let rotation = track.side_data_list?.first?.rotation, rotation != 0 { details.append("Rotation \(rotation)°") }
        if let frameRate = track.frameRate, track.codec_type == "video" {
            details.append(frameRate.formatted(.number.precision(.fractionLength(0...3))) + " fps")
        }
        if let format = track.pix_fmt { details.append(format) }
        if let depth = track.bits_per_raw_sample.flatMap(Int.init), depth > 0 { details.append("\(depth)-bit") }
        if let primaries = track.color_primaries { details.append("Primaries: " + primaries) }
        if let matrix = track.color_space { details.append("Matrix: " + matrix) }
        if let transfer = track.color_transfer {
            switch transfer {
            case "smpte2084": details.append("HDR transfer: PQ")
            case "arib-std-b67": details.append("HDR transfer: HLG")
            default: details.append("Transfer: " + transfer)
            }
        }
        if let channels = track.channels, channels > 0 { details.append(channels == 1 ? "1 channel" : "\(channels) channels") }
        if let layout = track.channel_layout { details.append(layout) }
        if let rate = track.sample_rate.flatMap(Int.init), rate > 0 { details.append(rate.formatted() + " Hz") }
        return details.joined(separator: " · ")
    }
}

private struct PlaybackMeasurements: View {
    let item: AVPlayerItem
    @State private var presentation = CGSize.zero
    @State private var fps: Float?
    @State private var dropped: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let width = Int(exactly: presentation.width.rounded()), width > 0,
               let height = Int(exactly: presentation.height.rounded()), height > 0 {
                LabeledContent("Presentation Size", value: "\(width) × \(height)")
            }
            if let fps {
                LabeledContent("Current Frame Rate", value: fps.formatted(.number.precision(.fractionLength(0...3))) + " fps")
            }
            if let dropped {
                LabeledContent("Dropped Frames (Latest Log Entry)", value: dropped.formatted())
            }
        }
        .task {
            // These AVPlayer counters are not observable. Sample only while the inspector is open.
            while !Task.isCancelled {
                let log = await item.accessLog
                guard !Task.isCancelled else { return }
                dropped = (log?.events.last?.numberOfDroppedVideoFrames).flatMap { $0 >= 0 ? $0 : nil }
                presentation = item.presentationSize
                fps = item.tracks.lazy.map(\.currentVideoFrameRate).first { $0.isFinite && $0 > 0 }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

private struct CameraInspector: View {
    let take: Take
    @State private var metadata: ArchiveMetadata?

    var body: some View {
        Form {
            Section("360° Recording") {
                if let issue = take.issue {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
                }
                if take.playable {
                    LabeledContent("Profile", value: "Insta360 ONE R · 5.7K · H.264")
                    LabeledContent("Lenses", value: "2 × 2880 × 2880 at 29.97 fps")
                    LabeledContent("Duration", value: (Double(take.count) / frameRate)
                        .formatted(.number.precision(.fractionLength(0...2))) + " s")
                    LabeledContent("Seeking", value: take.members.count == 3 && take.issue == nil
                                   ? "LRV available" : "Original lenses")
                }
                if let metadata {
                    LabeledContent("Combined size", value: ByteCountFormatter.string(fromByteCount: metadata.size,
                                                                                     countStyle: .file))
                }
            }
            Section("Files in this recording") {
                ForEach(take.members, id: \.self) { url in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(url.lastPathComponent).fontWeight(.medium)
                        Text(url.deletingLastPathComponent().path).foregroundStyle(.secondary).font(.caption)
                    }.textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: take.version) {
            metadata = nil
            guard let master = take.master else { return }
            let value = await ArchiveIndex.shared.metadata(for: master, take: take)
            if !Task.isCancelled { metadata = value }
        }
    }
}
