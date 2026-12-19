// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct VisualStoryboard: View {
    let source: VisualSource
    let playback: Playback
    let back: () -> Void
    let jump: (Double) -> Void
    @State private var reader: VisualReader?
    @State private var count = 12
    @State private var interval = 0.0...0.0
    @State private var cursor = 0.0
    @State private var images: [Double: CGImage] = [:]
    @State private var completed = 0
    @State private var marks = [VisualBookmark]()
    @State private var name = ""
    @State private var loading = true
    @State private var error: String?
    @State private var changed = false
    @State private var writable = false
    @FocusState private var editing: Bool

    private var store: VisualBookmarks { VisualBookmarks(source: source, directory: ReviewStore.storageDirectory) }
    private var samples: [Double] { VisualTimeline.samples(in: interval, count: count) }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button(action: back) { Label("Visual Review", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction)
                Text("Storyboard").font(.headline)
                Text(source.url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button("Add to Edit", systemImage: "plus.rectangle.on.rectangle") {
                    collect(interval.lowerBound, end: interval.upperBound)
                }.disabled(changed || reader == nil || interval.lowerBound >= interval.upperBound)
                    .help("Add the interval between Set Start and Set End")
            }
            if changed {
                ContentUnavailableView("Video changed", systemImage: "exclamationmark.triangle",
                                       description: Text("Return to Visual Review and check the new file."))
            } else if loading {
                ProgressView("Opening storyboard…").frame(maxHeight: .infinity)
            } else {
                if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                if let reader {
                    timeline(reader)
                    gallery
                } else {
                    ContentUnavailableView("No sample images", systemImage: "clock",
                        description: Text("Enter a time in seconds, or open this video in the player for timing information."))
                    HStack {
                        TextField("Seconds", value: $cursor, format: .number).frame(width: 120)
                        Button("Open at Time") { use(cursor) }
                    }
                }
                bookmarks
            }
        }
        .controlSize(.small)
        .onExitCommand { if editing { editing = false } else { back() } }
        .task {
            let active = playback.activeFile == source.url && (try? MediaSelection(source.url)) == playback.selectedIdentity
            let transport = PlayerTransport(playback: playback)
            let opened = await VisualReader.open(source, fallback: active ? transport.duration : 0, compatible: true)
            guard !Task.isCancelled else { return }
            reader = opened
            if let opened {
                interval = 0...opened.duration
                if active { cursor = min(transport.currentTime, max(0, opened.duration - 0.001)) }
            }
            do { marks = try store.read(); writable = true }
            catch { self.error = "Bookmarks could not be read. Existing data was preserved." }
            loading = false
            while !Task.isCancelled {
                guard source.ordinaryMovie else { invalidate(); return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func timeline(_ reader: VisualReader) -> some View {
        VStack(spacing: 6) {
            HStack {
                Picker("Samples", selection: $count) {
                    ForEach([12, 24, 48], id: \.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 200)
                Spacer()
                Button("Set Start") { interval = cursor...interval.upperBound }.disabled(cursor >= interval.upperBound)
                Button("Set End") { interval = interval.lowerBound...cursor }.disabled(cursor <= interval.lowerBound)
                Button("Full Video") { interval = 0...reader.duration }
            }
            HStack {
                Text(VisualTimeline.time(interval.lowerBound))
                Slider(value: $cursor, in: interval).amberControl().accessibilityLabel("Bookmark or sample boundary")
                Text(VisualTimeline.time(interval.upperBound))
                Button("Go to " + VisualTimeline.time(cursor, precise: true)) { use(cursor) }
            }.font(.caption.monospacedDigit())
            HStack {
                Text("Samples can miss events. Click to jump or use the slider to narrow the interval.")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(completed)/\(samples.count)")
            }.font(.caption)
        }
    }

    private var gallery: some View {
        let times = samples
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 162), spacing: 10)], spacing: 10) {
                ForEach(times, id: \.self) { time in
                    Button { use(time) } label: {
                        Color.black.aspectRatio(16/9, contentMode: .fit)
                            .overlay {
                                if let image = images[time] {
                                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                                } else { Label("Time only", systemImage: "clock").font(.caption).foregroundStyle(.secondary) }
                            }
                            .overlay(alignment: .bottomLeading) {
                                Text(VisualTimeline.time(time, precise: true)).font(.caption.monospacedDigit())
                                    .padding(4).background(.black.opacity(0.8), in: .rect(cornerRadius: 4)).padding(4)
                            }
                            .clipShape(.rect(cornerRadius: 8))
                    }.buttonStyle(.plain)
                    .accessibilityLabel("Jump to " + VisualTimeline.time(time, precise: true))
                    .contextMenu {
                        Button("Add to Edit") { collect(time) }
                        Button("Use Time for Bookmark") { cursor = time; editing = true }
                        Button("More Samples Here") {
                            cursor = time
                            let span = (interval.upperBound - interval.lowerBound) / Double(times.count)
                            interval = time...min(interval.upperBound, time + span)
                        }
                    }
                }
            }
        }
        .task(id: times) {
            // One read at a time, at most 48 images, no shared cache across movies.
            images = [:]
            completed = 0
            guard let reader else { return }
            for time in times {
                let frame = await reader.frame(at: time)
                guard !Task.isCancelled, !changed else { return }
                guard source.current else { invalidate(); return }
                images[time] = frame
                completed += 1
            }
        }
    }

    private var bookmarks: some View {
        HStack {
            TextField("Bookmark name", text: $name).focused($editing)
            Button("Save Bookmark") {
                let mark = VisualBookmark(id: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), time: cursor)
                save((marks + [mark]).sorted { $0.time < $1.time })
            }.disabled(!writable || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !valid(cursor))
            Menu("Bookmarks (\(marks.count))") {
                ForEach(marks) { mark in
                    Button(VisualTimeline.time(mark.time, precise: true) + "  " + mark.name) { use(mark.time) }
                }
                Divider()
                Menu("Add to Edit from Bookmark") {
                    ForEach(marks) { mark in
                        Button(VisualTimeline.time(mark.time, precise: true) + "  " + mark.name) {
                            collect(mark.time)
                        }
                    }
                }
                Menu("Delete Bookmark") {
                    ForEach(marks) { mark in
                        Button(VisualTimeline.time(mark.time, precise: true) + "  " + mark.name) {
                            save(marks.filter { $0.id != mark.id })
                        }
                    }
                }
            }.disabled(marks.isEmpty).fixedSize()
        }
    }

    private func valid(_ time: Double) -> Bool {
        time.isFinite && time >= 0 && time <= (reader?.duration ?? 1e9)
    }

    private func collect(_ start: Double, end: Double? = nil) {
        guard source.ordinaryMovie else { invalidate(); return }
        guard valid(start), start < (reader?.duration ?? 1e9) else {
            error = "Choose a time before the end of the video."
            return
        }
        editing = false
        playback.addToEdit(url: source.url, seconds: start)
        playback.sceneEnd = end
    }

    private func use(_ time: Double) {
        guard source.ordinaryMovie else { invalidate(); return }
        guard valid(time) else { error = "Choose a time in the video."; return }
        jump(time)
    }

    private func invalidate() {
        changed = true
        images = [:]
        marks = []
        reader = nil
    }

    private func save(_ updated: [VisualBookmark]) {
        do {
            try store.save(updated)
            marks = updated
            name = ""
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
