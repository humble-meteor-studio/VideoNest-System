// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import SwiftUI

struct SmartFilter: Codable, Equatable, Sendable {
    enum Orientation: String, Codable, CaseIterable {
        case any = "Any", portrait = "Portrait", landscape = "Landscape", square = "Square"
    }

    enum Presence: String, Codable, CaseIterable {
        case any = "Any", present = "Present", absent = "Absent"
        func accepts(_ value: Bool) -> Bool { self == .any || (self == .present) == value }
    }

    struct Limits: Codable, Equatable, Sendable {
        var minimum = ""
        var maximum = ""
        var isEmpty: Bool { minimum.isEmpty && maximum.isEmpty }

        private func number(_ string: String) -> Double? {
            guard let value = Double(string.replacingOccurrences(of: ",", with: ".")),
                  value.isFinite, value >= 0 else { return nil }
            return value
        }

        var valid: Bool {
            let low = number(minimum), high = number(maximum)
            return (minimum.isEmpty || low != nil) && (maximum.isEmpty || high != nil)
                && (low ?? 0) <= (high ?? .infinity)
        }

        func accepts(_ value: Double?) -> Bool {
            if isEmpty { return true }
            guard let value, value.isFinite else { return false }
            return value >= (number(minimum) ?? 0) && value <= (number(maximum) ?? .infinity)
        }
    }

    var formats = ""
    var folder = ""
    var videoCodec = ""
    var audioCodec = ""
    var duration = Limits()
    var size = Limits()
    var width = Limits()
    var height = Limits()
    var frameRate = Limits()
    var orientation: Orientation = .any
    var subtitles: Presence = .any
    var audio: Presence = .any
    var modifiedFrom: Date?
    var modifiedThrough: Date?
    var rating: ReviewStatus?

    var needsMetadata: Bool {
        !videoCodec.isEmpty || !audioCodec.isEmpty || !duration.isEmpty || !size.isEmpty
            || !width.isEmpty || !height.isEmpty || !frameRate.isEmpty || orientation != .any
            || subtitles != .any || audio != .any || modifiedFrom != nil || modifiedThrough != nil
    }

    var isEmpty: Bool { !needsMetadata && rating == nil && formats.isEmpty && folder.isEmpty }
    var valid: Bool {
        if let modifiedFrom, let modifiedThrough,
           Calendar.current.compare(modifiedFrom, to: modifiedThrough, toGranularity: .day) == .orderedDescending {
            return false
        }
        return [duration, size, width, height, frameRate].allSatisfy(\.valid)
    }

    private func accepts(_ query: String, values: [String]) -> Bool {
        if query.isEmpty { return true }
        return query.split(separator: ",").contains { term in
            let name = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !name.isEmpty && values.contains { $0.lowercased() == name }
        }
    }

    // The playback queue supplies the rating predicate from its identity cache.
    func matches(_ url: URL, metadata: ArchiveMetadata?) -> Bool {
        guard accepts(formats, values: [url.pathExtension, "." + url.pathExtension]),
              folder.isEmpty || url.deletingLastPathComponent().path.localizedStandardContains(folder) else { return false }
        if !needsMetadata { return true }
        guard let item = metadata,
              accepts(videoCodec, values: item.videoCodecs), accepts(audioCodec, values: item.audioCodecs),
              duration.accepts(item.duration), size.accepts(Double(item.size) / 1_000_000),
              height.accepts(item.height.map(Double.init)), width.accepts(item.width.map(Double.init)),
              frameRate.accepts(item.frameRate), audio.accepts(item.hasAudio), subtitles.accepts(item.hasSubtitles)
        else { return false }
        if let modifiedFrom, item.modified < Calendar.current.startOfDay(for: modifiedFrom) { return false }
        if let modifiedThrough, Calendar.current.compare(item.modified, to: modifiedThrough, toGranularity: .day) == .orderedDescending {
            return false
        }
        if orientation == .any { return true }
        guard let w = item.width, let h = item.height else { return false }
        return orientation == (w == h ? .square : w > h ? .landscape : .portrait)
    }
}

struct SmartFilterView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SmartFilter
    @State private var name = ""
    @AppStorage("smartFilterPresets.v1") private var saved = Data()
    let apply: (SmartFilter) -> Void

    init(initial: SmartFilter, apply: @escaping (SmartFilter) -> Void) {
        _draft = State(initialValue: initial)
        self.apply = apply
    }

    private var presets: [String: SmartFilter] {
        (try? JSONDecoder().decode([String: SmartFilter].self, from: saved)) ?? [:]
    }

    private func store(_ key: String, filter: SmartFilter?) {
        var filters = presets
        filters[key] = filter
        if let data = try? JSONEncoder().encode(filters) { saved = data; name = "" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Smart Filters").font(.headline)
                Spacer()
                Menu("Saved Filters") {
                    let keys = presets.keys.sorted()
                    ForEach(keys, id: \.self) { key in
                        Button(key) { if let filter = presets[key] { draft = filter } }
                    }
                    Divider()
                    Menu("Delete Saved Filter") {
                        ForEach(keys, id: \.self) { key in
                            Button(key, role: .destructive) { store(key, filter: nil) }
                        }
                    }
                }.disabled(presets.isEmpty).fixedSize()
            }
            Divider()
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow { Text("Format"); TextField("mkv, mp4, insv", text: $draft.formats) }
                    GridRow { Text("Folder"); TextField("Path contains", text: $draft.folder) }
                    GridRow { Text("Video codec"); TextField("h264, hevc", text: $draft.videoCodec) }
                    GridRow { Text("Audio codec"); TextField("aac, ac3", text: $draft.audioCodec) }
                    range("Duration (sec)", $draft.duration)
                    range("File size (MB)", $draft.size)
                    range("Width (px)", $draft.width)
                    range("Height (px)", $draft.height)
                    range("Frame rate", $draft.frameRate)
                    GridRow {
                        Text("Orientation")
                        Picker("Orientation", selection: $draft.orientation) {
                            ForEach(SmartFilter.Orientation.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden()
                    }
                    presence("Audio tracks", $draft.audio)
                    presence("Subtitles", $draft.subtitles)
                    GridRow {
                        Text("Review")
                        Picker("Review", selection: $draft.rating) {
                            Text("All statuses").tag(ReviewStatus?.none)
                            ForEach(ReviewStatus.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }.labelsHidden()
                    }
                    date("Modified from", $draft.modifiedFrom)
                    date("Through", $draft.modifiedThrough)
                }
                .textFieldStyle(.roundedBorder)
                .padding(3)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(515, max(220, (NSScreen.main?.visibleFrame.height ?? 750) - 245)))
            if !draft.valid { Text("Enter nonnegative values and check the range order.").foregroundStyle(.red).font(.caption) }
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            HStack {
                TextField("New filter name", text: $name)
                Button("Save") { store(key, filter: draft) }
                    .disabled(key.isEmpty || presets[key] != nil || draft.isEmpty || !draft.valid)
            }
            Divider()
            HStack {
                Button("Clear All Filters") { apply(SmartFilter()); dismiss() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(draft); dismiss() }.amberPrimary().keyboardShortcut(.defaultAction).disabled(!draft.valid)
            }
        }
        .padding(14).frame(width: 350)
    }

    private func presence(_ title: String, _ value: Binding<SmartFilter.Presence>) -> some View {
        GridRow {
            Text(title)
            Picker(title, selection: value) {
                ForEach(SmartFilter.Presence.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
        }
    }

    private func range(_ title: String, _ limits: Binding<SmartFilter.Limits>) -> some View {
        GridRow {
            Text(title)
            HStack {
                TextField("Min", text: limits.minimum).accessibilityLabel("Minimum " + title)
                TextField("Max", text: limits.maximum).accessibilityLabel("Maximum " + title)
            }
        }
    }

    private func date(_ title: String, _ value: Binding<Date?>) -> some View {
        GridRow {
            Toggle(title, isOn: Binding(get: { value.wrappedValue != nil },
                                        set: { value.wrappedValue = $0 ? Date() : nil }))
            DatePicker(title, selection: Binding(get: { value.wrappedValue ?? Date() }, set: { value.wrappedValue = $0 }),
                       displayedComponents: .date).labelsHidden().disabled(value.wrappedValue == nil)
        }
    }
}

extension SmartFilter {
    func select(from files: [URL], takes: [URL: Take] = [:], progress: @MainActor @Sendable (Double) -> Void) async -> Set<URL>? {
        if isEmpty { return nil }
        var result = Set<URL>()
        let needsProbe = needsMetadata
        var path = SmartFilter()
        path.formats = formats
        path.folder = folder
        for (index, url) in files.enumerated() {
            if Task.isCancelled { return nil }
            if index.isMultiple(of: 32) { await progress(Double(index) / Double(files.count)) }
            guard path.matches(url, metadata: nil) else { continue }
            if !needsProbe { result.insert(url); continue }
            // Size and date belong to the file, even when AVFoundation cannot inspect its tracks.
            if !MediaQueue.isCamera(url), videoCodec.isEmpty, audioCodec.isEmpty,
               width.isEmpty, height.isEmpty, frameRate.isEmpty, duration.isEmpty,
               orientation == .any, audio == .any, subtitles == .any {
                guard let stamp = CacheStamp(url), size.accepts(Double(stamp.size) / 1_000_000) else { continue }
                if let modifiedFrom, stamp.modified < Calendar.current.startOfDay(for: modifiedFrom) { continue }
                if let modifiedThrough, Calendar.current.compare(stamp.modified, to: modifiedThrough, toGranularity: .day) == .orderedDescending { continue }
                result.insert(url)
                continue
            }
            let metadata = await ArchiveIndex.shared.metadata(for: url, take: takes[url])
            if matches(url, metadata: metadata) { result.insert(url) }
        }
        return result
    }
}
