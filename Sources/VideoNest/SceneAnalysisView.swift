// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI

struct SceneAnalysisView: View {
    let urls: [URL]
    var addToBoard: ((URL, Double, Double, String) -> Bool)? = nil
    let addToEdit: (URL, Double, Double, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = SceneAnalysisSession()
    @State private var selected: URL?
    @State private var draft: Choice?
    @State private var accepted: [UUID: Choice] = [:]
    @State private var rejected = Set<UUID>()
    @State private var message: String?
    @State private var preview = AVPlayer()
    @State private var highlighted = false

    private struct Choice: Equatable {
        let id: UUID
        let url: URL
        let reason: String
        var name: String
        var start: Double
        var end: Double

        init(_ suggestion: SceneAnalysis.Suggestion, _ url: URL) {
            self.id = suggestion.id
            self.url = url
            self.reason = suggestion.reason
            self.name = suggestion.kind.rawValue
            self.start = suggestion.start
            self.end = suggestion.end
        }

        func valid(_ report: SceneAnalysis) -> Bool {
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                start.isFinite && end.isFinite && start >= 0 && start < end && end <= report.duration
        }
    }

    private var file: URL? { selected ?? urls.first }
    private var report: SceneAnalysis? { file.flatMap { session.reports[$0] } }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("Scene Analysis", systemImage: "waveform.badge.magnifyingglass").font(.title2.bold())
                Spacer()
                if session.running {
                    Button(session.paused ? "Resume" : "Pause") { session.pause(!session.paused) }
                    Button("Cancel Analysis") { session.cancel() }
                } else {
                    Button("Analyze Selected") { if let file { run([file]) } }
                        .amberPrimary().disabled(file == nil)
                    if urls.count > 1 {
                        Button("Analyze All (\(urls.count))") {
                            if let file { run([file] + urls.filter { $0 != file }) }
                        }
                    }
                }
            }
            HStack {
                Picker("Source", selection: Binding(get: { file }, set: chooseFile)) {
                    ForEach(urls, id: \.self) { url in
                        Text(url.lastPathComponent).tag(Optional(url)).help(url.path)
                    }
                }.frame(maxWidth: 350)
                Spacer()
                if let current = session.current {
                    Text(current.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    ProgressView(value: session.fraction).frame(width: 108)
                }
                if session.cancelled { Text("Cancelled") }
                Text("\(session.reports.count + session.released.count) scanned · \(session.reused) reused")
            }.controlSize(.small)
            if !session.released.isEmpty {
                Text("\(session.released.count) results released to save memory. Select a file and use Analyze Selected to load it again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 14) {
                findings.frame(width: 310)
                Divider()
                if let report, let draft, draft.url == report.url, report.current {
                    inspector(draft, report)
                } else {
                    ContentUnavailableView("Review before adding", systemImage: "film",
                        description: Text("Preview a suggestion, adjust its range and approve it. Analysis alone never changes the timeline."))
                }
            }
            if let message { Text(message).font(.callout).lineLimit(2) }
            Divider()
            HStack {
                if let before = session.before, let latest = session.latest {
                    Text(metrics(before, latest)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("Local analysis only runs when requested.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18).frame(width: 840, height: 565)
        .onDisappear {
            session.cancel()
            preview.pause()
            preview.replaceCurrentItem(with: nil)
        }
    }

    private func metrics(_ first: SceneAnalysis.Measurement, _ last: SceneAnalysis.Measurement) -> String {
        func size(_ bytes: Int?) -> String {
            bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "–"
        }
        let seconds = String(format: "%.2f s", last.uptime - first.uptime)
        let disk = last.internalVolume.map { $0 ? "Internal" : "External" } ?? "Disk"
        return "\(seconds)  ·  Peak \(size(Int(last.peakBytes)))  ·  Cache \(size(last.cacheBytes))  ·  " +
            "\(disk) free \(size(first.freeBytes)) → \(size(last.freeBytes))"
    }

    @ViewBuilder private var findings: some View {
        if let file, let error = session.errors[file] {
            ContentUnavailableView("Analysis unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if let file, session.released.contains(file) {
            ContentUnavailableView("Result released", systemImage: "memorychip",
                description: Text("Use Analyze Selected when the batch finishes. Saved scenes are unaffected."))
        } else if let result = report {
            if result.current {
                VStack(alignment: .leading) {
                    Text("Approx. 5 picture samples/s · " + (result.hasAudio ? "Audio track 1" : "No audio track"))
                        .font(.caption).foregroundStyle(.secondary)
                    if result.limited { Text("Showing the first 4,096 suggestions.").foregroundStyle(.orange) }
                    let remaining = result.suggestions.filter { !rejected.contains($0.id) }
                    if remaining.isEmpty {
                        ContentUnavailableView("No suggestions left", systemImage: "checkmark")
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(remaining) { item in
                                    let choice = accepted[item.id] ?? Choice(item, result.url)
                                    if accepted[item.id] != nil {
                                        row(choice).draggable(item.id.uuidString)
                                    } else { row(choice) }
                                }
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView("Source changed", systemImage: "exclamationmark.triangle",
                                       description: Text("Check the original and analyze it again."))
            }
        } else if session.running {
            ProgressView(session.paused ? "Paused" : "Analyzing…")
        } else {
            ContentUnavailableView("Find scenes", systemImage: "film.stack",
                description: Text("Look for cuts, dark frames, silence, still images and possible intros or endings. Short events can be missed."))
        }
    }

    private func row(_ value: Choice) -> some View {
        Button {
            draft = value
            message = nil
            cue(value, play: false)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(value.name).lineLimit(1)
                    Text(VisualTimeline.time(value.start, precise: true) + " – " +
                         VisualTimeline.time(value.end, precise: true)).font(.caption.monospacedDigit())
                }
                Spacer()
                if accepted[value.id] != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }
            .padding(8).background(draft?.id == value.id ? EditSurfaceStyle.accent.opacity(0.12) :
                                    Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if draft?.id == value.id {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(EditSurfaceStyle.accent, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(draft?.id == value.id ? .isSelected : [])
    }

    private func inspector(_ value: Choice, _ report: SceneAnalysis) -> some View {
        let approved = accepted[value.id] == value
        return VStack(alignment: .leading, spacing: 8) {
            VideoPlayer(player: preview).frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .previewScrub {
                    guard value.valid(report) else { return nil }
                    return PreviewScrub.movie(preview,span:value.start...value.end)
                }
            Text(value.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Scene name", text: binding(\.name, value))
            HStack {
                Text("In (s)")
                TextField("In", value: binding(\.start, value), format: .number.precision(.fractionLength(0...3)))
                Text("Out (s)")
                TextField("Out", value: binding(\.end, value), format: .number.precision(.fractionLength(0...3)))
                Button("Preview") { cue(value, play: true) }.disabled(!value.valid(report))
            }
            HStack {
                Button("Reject") {
                    accepted[value.id] = nil
                    rejected.insert(value.id)
                    preview.pause()
                    draft = nil
                    message = nil
                }
                Button(approved ? "Approved" : "Approve") { accepted[value.id] = value }
                    .disabled(approved || !value.valid(report))
                Spacer()
                if let addToBoard {
                    Button("Add to Storyboard") {
                        guard authorized(value) else { return }
                        message = addToBoard(value.url, value.start, value.end, value.name)
                            ? "Scene added to Storyboard." : "Check the source or remove the existing scene from Storyboard first."
                    }.disabled(!approved)
                }
                Button("Add to Collection") { collect(value) }.disabled(!approved)
            }
            Button("Drag an approved scene here or click to add to Edit") { insert(value) }
                .buttonStyle(.plain).padding(10).frame(maxWidth: .infinity)
                .background(highlighted ? EditSurfaceStyle.accent.opacity(0.12) : Color.secondary.opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 9))
                .foregroundStyle(approved ? EditSurfaceStyle.accent : .secondary)
                .dropDestination(for: String.self) { ids, _ in
                    guard ids.count == 1, let id = UUID(uuidString: ids[0]), let choice = accepted[id] else { return false }
                    return insert(choice)
                } isTargeted: { highlighted = $0 }
        }.textFieldStyle(.roundedBorder)
    }

    private func binding<T>(_ key: WritableKeyPath<Choice, T>, _ value: Choice) -> Binding<T> {
        Binding(get: { value[keyPath: key] }, set: { newValue in
            preview.pause()
            accepted[value.id] = nil
            draft?[keyPath: key] = newValue
            message = nil
        })
    }

    private func chooseFile(_ url: URL?) {
        preview.pause()
        draft = nil
        selected = url
        message = nil
        if let url { session.prioritize(url) }
    }

    private func run(_ files: [URL]) {
        preview.pause()
        draft = nil
        accepted.removeAll()
        rejected.removeAll()
        message = nil
        session.start(files)
    }

    private func cue(_ value: Choice, play: Bool) {
        preview.pause()
        guard let report, report.current, value.valid(report) else {
            message = "Check the source and time range."
            return
        }
        do {
            let item = AVPlayerItem(asset: try SystemInspector.localAsset(value.url))
            item.forwardPlaybackEndTime = CMTime(seconds: value.end, preferredTimescale: 60_000)
            preview.isMuted = true
            preview.replaceCurrentItem(with: item)
            preview.seek(to: CMTime(seconds: value.start, preferredTimescale: 60_000),
                         toleranceBefore: .zero, toleranceAfter: .zero)
            if play { preview.play() }
        } catch { message = error.localizedDescription }
    }

    private func authorized(_ value: Choice) -> Bool {
        guard accepted[value.id] == value else { message = "Approve the range first."; return false }
        guard let report = session.reports[value.url], report.current, value.valid(report) else {
            message = "This result is out of date. Check the original and analyze it again."
            return false
        }
        return true
    }

    @discardableResult private func insert(_ value: Choice) -> Bool {
        guard authorized(value) else { return false }
        preview.pause()
        addToEdit(value.url, value.start, value.end, value.name)
        return true
    }

    private func collect(_ value: Choice) {
        guard authorized(value) else { return }
        do {
            var shelf = try SceneCollection.load(directory: ReviewStore.storageDirectory)
            try shelf.add(url: value.url, start: value.start, end: value.end, name: value.name)
            shelf.lastSource = value.url
            shelf.lastSeconds = value.start
            guard authorized(value) else { return }
            try shelf.save(directory: ReviewStore.storageDirectory)
            message = "Saved to Scene Collection."
        } catch { message = error.localizedDescription }
    }
}
