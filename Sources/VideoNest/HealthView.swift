// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers

extension VideoHealthStatus {
    var symbol: String {
        switch self {
        case .healthy: "checkmark.circle.fill"
        case .recoverable: "bandage.fill"
        case .partiallyRecoverable: "exclamationmark.triangle.fill"
        case .damaged: "xmark.octagon.fill"
        case .unsupported: "nosign"
        case .unchecked: "circle.dotted"
        }
    }

    var tint: Color {
        switch self {
        case .healthy: .green
        case .recoverable: .yellow
        case .partiallyRecoverable: .orange
        case .damaged: .red
        case .unsupported: .secondary
        case .unchecked: .secondary
        }
    }
}

struct HealthBadge: View {
    let status: VideoHealthStatus
    var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(status.tint)
            .padding(3).background(.black.opacity(0.7), in: Circle())
            .accessibilityLabel("Video health: " + status.rawValue)
            .help("Video health · " + status.rawValue)
    }
}

/// A non-interactive band. The slider remains the only pointer target.
struct DamageBand: View {
    let ranges: [ClosedRange<Double>]
    let duration: Double
    var body: some View {
        SwiftUI.Canvas { context, size in
            guard duration.isFinite, duration > 0 else { return }
            for range in ranges where range.lowerBound.isFinite && range.upperBound.isFinite {
                let left = min(size.width, max(0, size.width * range.lowerBound / duration))
                let width = max(3, size.width * (range.upperBound - range.lowerBound) / duration)
                let rect = CGRect(x: min(left, max(0, size.width - 3)), y: 0, width: width, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.orange))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct HealthView: View {
    @ObservedObject var playback: Playback
    private var scan: HealthScan { playback.health }
    @Environment(\.dismiss) private var dismiss
    @State private var filter = HealthFilter.all
    @State private var selection = Set<URL>()
    @State private var includeSubfolders = false
    @State private var confirmRepair = false
    @State private var target: URL?
    @State private var pending = [URL]()

    private var active: URL? {
        guard let file = playback.activeFile, !MediaQueue.isCamera(file), !MediaQueue.isAudio(file) else { return nil }
        return file
    }

    private var scope: [URL] {
        let files = playback.browser.preview == nil ? playback.visibleFiles : playback.browser.matches.files
        return files.filter { !MediaQueue.isCamera($0) && !MediaQueue.isAudio($0) }
    }

    private func start(_ run: () -> Void) {
        selection.removeAll()
        filter = .all
        run()
    }

    private func folderPicker(prompt: String, message: String, create: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = create
        panel.allowsMultipleSelection = false
        panel.directoryURL = playback.browser.root
        panel.message = message
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private var actions: some View {
        HStack {
            if active == nil {
                Button("Check File…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = MediaQueue.videoExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
                    panel.prompt = "Check"
                    if panel.runModal() == .OK, let url = panel.url {
                        start { scan.checkCurrent(url) }
                        selection = [url]
                    }
                }
            } else if let active {
                Button("Check Current") {
                    start { scan.checkCurrent(active) }
                    selection = [active]
                }
                .help(active.lastPathComponent)
            }
            Button("Check List") { start { scan.check(scope) } }
                .disabled(scope.isEmpty)
                .help("Check regular videos in the visible list.")
            Divider().frame(height: 18)
            Button("Check Folder…") {
                let prompt = includeSubfolders ? "Check this folder and its subfolders." : "Check videos in this folder only."
                if let folder = folderPicker(prompt: "Check", message: prompt, create: false) {
                    start { scan.checkFolder(folder, recursive: includeSubfolders) }
                }
            }
            Toggle("Include Subfolders", isOn: $includeSubfolders).amberControl()
                .help("Applies to Check Folder. Uses the sidebar archive setting.")
            Spacer()
        }
        .disabled(scan.running)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Video Health Check", systemImage: "waveform.path.ecg").font(.title2.bold())
            Text("Check local videos in the background. Healthy means no problems were detected. Some playback formats and 360° recordings cannot be checked.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            actions
            HealthProgress(scan: scan)
            Divider()
            results
            Divider()
            HStack {
                Button("Clear Results") { start { scan.clear() } }
                    .disabled(scan.running || scan.files.isEmpty)
                Spacer()
                Button(scan.running ? "Run in Background" : "Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 620, idealWidth: 710, maxWidth: 860, minHeight: 420, idealHeight: 560, maxHeight: 720)
        .guideOverlay(confirmRepair ? "health-repair-several-recordings" : "")
        .onAppear { scan.revalidate() }
        .alert("Save \(pending.count) repaired \(pending.count == 1 ? "copy" : "copies")?", isPresented: $confirmRepair) {
            Button("Cancel", role: .cancel) {}
            Button("Save Copies") {
                if let target { scan.repair(pending, to: target) }
            }
        } message: {
            Text("Destination: \(target?.path ?? "")\n\nEach copy is verified before saving. Existing names are numbered. Originals stay unchanged. Missing footage and sound cannot be restored. Canceling keeps completed copies.")
        }
    }

    @ViewBuilder private var results: some View {
        let shown = filter == .all ? scan.files : scan.files.filter { filter.matches(scan.result($0)) }
        let eligible = scan.running ? [] : shown.filter { scan.result($0)?.repair != nil }
        let selected = selection.isEmpty ? [] : shown.filter(selection.contains)
        let repairable = eligible.filter(selection.contains)
        HStack {
            Picker("Show", selection: $filter) {
                ForEach(HealthFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(width: 225)
            .onChange(of: filter) { selection.removeAll() }
            Text("\(shown.count) of \(scan.files.count)").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Select Repairable") { selection = Set(eligible) }.disabled(scan.running || eligible.isEmpty)
        }
        List(shown, id: \.self, selection: $selection) { url in
            HealthRow(url: url, status: scan.result(url)?.status ?? .unchecked,
                      failure: scan.failures[url], copy: scan.saved[url])
                .tag(url)
        }
        .listStyle(.inset).amberControl()
        .frame(minHeight: 98)
        .overlay {
            if shown.isEmpty {
                Text(scan.files.isEmpty ? "No videos checked yet" : "No matching videos")
                    .foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
        if selected.count == 1, let url = selected.first {
            if let result = scan.result(url) {
                HealthDetails(result: result, playback: playback, file: url)
            } else {
                Text(scan.failures[url] ?? "This file has not been checked.").foregroundStyle(.secondary)
            }
        } else {
            Text("Select a video for details. Use Command-click to select more than one.")
                .font(.callout).foregroundStyle(.secondary)
        }
        HStack {
            Button("Open Selected") {
                dismiss()
                if selected.count == 1, let file = selected.first, playback.visibleFiles.contains(file) {
                    playback.select(file)
                } else {
                    playback.open(selected, expandSingle: false)
                }
            }.disabled(selected.isEmpty)
            if let file = selected.first, selected.count == 1, let saved = scan.saved[file] {
                Button("Show Copy") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
            }
            Spacer()
            Button("Repair Selected (\(repairable.count))…") {
                if let folder = folderPicker(prompt: "Choose", message: "Choose a destination for verified copies. Originals stay unchanged.", create: true) {
                    pending = repairable
                    target = folder
                    confirmRepair = true
                }
            }
            .amberPrimary().disabled(scan.running || repairable.isEmpty)
        }
    }
}

private struct HealthProgress: View {
    let scan: HealthScan
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(scan.message).font(.callout).monospacedDigit().lineLimit(2)
                if scan.running {
                    if let file = scan.current {
                        Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).font(.caption)
                        ProgressView(value: scan.fraction)
                    } else { ProgressView().controlSize(.small) }
                }
            }
            Spacer()
            if scan.running {
                Button(scan.cancelling ? "Canceling…" : "Cancel") { scan.cancel() }
                    .disabled(scan.cancelling)
            }
        }
    }
}

private struct HealthRow: View {
    let url: URL
    let status: VideoHealthStatus
    let failure: String?
    let copy: URL?
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(url.deletingLastPathComponent().path).lineLimit(1).truncationMode(.head)
                    .font(.caption).foregroundStyle(.secondary)
                if let failure { Text(failure).foregroundStyle(.red).font(.caption) }
                if let copy { Text("Saved · " + copy.lastPathComponent).font(.caption).foregroundStyle(.green) }
            }
            Spacer()
            Label(status.rawValue, systemImage: status.symbol)
                .foregroundStyle(status.tint).font(.callout).layoutPriority(1)
        }
        .padding(.vertical, 3)
        .help(url.path)
    }
}

private struct HealthDetails: View {
    let result: VideoHealthResult
    let playback: Playback
    let file: URL
    @Environment(\.dismiss) private var dismiss
    private func time(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 1, fractionalSecondsLength: 3)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(result.detail).lineLimit(3).help(result.detail)
            if let info = result.repair {
                Text("\(info.recoveredFrames) of \(info.originalFrames) frames · \(info.skippedFrames) skipped · Audio timing \(info.audioTimingRepaired ? "corrected" : "unchanged")")
                    .font(.caption).foregroundStyle(.secondary)
                if !result.damage.isEmpty {
                    DamageBand(ranges: result.damage, duration: info.duration)
                        .frame(height: 6).background(.quaternary, in: Capsule())
                }
            }
            if !result.damage.isEmpty {
                HStack {
                    Text("Affected times").font(.caption.bold())
                    ScrollView(.horizontal) {
                        LazyHStack {
                            ForEach(result.damage.indices, id: \.self) { index in
                                let range = result.damage[index]
                                let audio = result.repair?.audioGaps.contains(range) == true
                                let title = time(range.lowerBound) + " – " + time(range.upperBound)
                                Label(title, systemImage: audio ? "speaker.slash" : "film")
                                    .font(.caption).monospacedDigit()
                                    .help(audio ? "Audio gap" : "Picture issue")
                                if playback.activeFile == file, PlayerTransport(playback: playback).canSeek {
                                    Button("Jump") {
                                        PlayerTransport(playback: playback).seek(to: max(0, range.lowerBound - 1))
                                        dismiss()
                                    }.controlSize(.small)
                                }
                                Divider()
                            }
                        }
                    }.frame(height: 24)
                }
            }
        }
    }
}
