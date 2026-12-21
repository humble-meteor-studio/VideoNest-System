// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum ProjectSetupMode: String, Codable, CaseIterable {
    case automatic = "Automatic", preset = "From Preset", custom = "Custom"
}

@MainActor final class ProjectSetupModel: ObservableObject, Identifiable {
    @Published var name = "Untitled" {
        didSet { if oldValue != name, error != nil { error = nil } }
    }
    @Published var location: URL
    @Published var mode = ProjectSetupMode.automatic
    @Published var settings = NLESettings()
    @Published var videoTracks = 2
    @Published var audioTracks = 2
    @Published var autoSave = true
    @Published var proxies = false
    @Published var copyMedia = false
    @Published var skipNext = false
    @Published var makeDefault = false
    @Published var presetName = "Full HD"
    @Published var error: String?
    @Published private(set) var importing = false
    @Published var busy = false
    @Published var loading = false
    @Published var preview: NSImage?
    @Published var media: [URL] = []
    @Published var summary = ""
    @Published private(set) var presets = ProjectPreset.standard
    @Published private(set) var favoriteNames = Set<String>()
    @Published private(set) var recentNames = [String]()
    @Published var startWorkspace = "Edit"
    @Published var preferredDelivery = ProjectCreation.defaultDelivery
    @Published private(set) var suggestedName = ""
    private var selectedPlan: ProductionPlan?
    private var beforeTemplate: ProjectPreset?
    private var customDraft: ProjectPreset?

    var production: ProductionPlan? {
        guard selectedPlan != nil || startWorkspace != "Edit" || preferredDelivery != ProjectCreation.defaultDelivery else { return nil }
        var plan = selectedPlan ?? ProductionPlan(videoNames: [], audioNames: [], workspace: startWorkspace,
                                                   delivery: preferredDelivery)
        plan.workspace = startWorkspace
        plan.delivery = preferredDelivery
        return plan.resized(videoTracks: videoTracks, audioTracks: audioTracks)
    }

    var recommendation: ProjectPreset? {
        guard let detected else { return nil }
        return ProjectPreset.recommended(for: detected)
    }

    var mismatch: String? {
        guard let detected, mode != .automatic else { return nil }
        let ratio = Int128(detected.width) * Int128(settings.height) != Int128(detected.height) * Int128(settings.width)
        let rate = settings.frameDuration != detected.frameDuration
        switch (ratio, rate) {
        case (true, true): return "Aspect ratio and frame rate differ from your first video."
        case (true, false): return "Aspect ratio differs from your first video."
        case (false, true): return "Frame rate differs from your first video."
        default: return nil
        }
    }

    var suggestedRate: String? {
        guard let detected, settings.frameDuration != detected.frameDuration else { return nil }
        return detected.frameRateLabel
    }

    func useSourceRate() {
        guard !busy, let detected else { return }
        var format = settings
        format.fpsNumerator = detected.fpsNumerator
        format.fpsDenominator = detected.fpsDenominator
        settings = format
    }

    func matchFrameSizeAndRate() {
        guard !busy, let detected else { return }
        ProjectFormat.apply(detected, to: &settings)
    }

    // The preview and commit share the same resolved preset, including any
    // custom values that would be restored when leaving a production plan.
    private func resolved(_ preset: ProjectPreset) -> ProjectPreset {
        guard preset.builtIn, preset.production == nil else { return preset }
        var target = beforeTemplate ?? (selectedPlan == nil ? current(presetName) : preset)
        target.settings.width = preset.settings.width
        target.settings.height = preset.settings.height
        target.name = preset.name
        return target
    }

    private var suggestedPreset: ProjectPreset? {
        guard let detected, let recommendation else { return nil }
        var preset = resolved(recommendation)
        preset.settings.fpsNumerator = detected.fpsNumerator
        preset.settings.fpsDenominator = detected.fpsDenominator
        return preset
    }

    var recommendationChanges: [String] {
        guard let target = suggestedPreset else { return [] }
        let snapshot = current(presetName)
        func fields(_ preset: ProjectPreset) -> [(String, String)] {
            let s = preset.settings
            let plan = preset.production ?? ProductionPlan(videoNames: [], audioNames: [], workspace: "Edit",
                                                            delivery: ProjectCreation.defaultDelivery).resized(videoTracks: preset.videoTracks, audioTracks: preset.audioTracks)
            let bg = s.background ?? NLEBackground()
            let delivery = ["mp4": "H.264 MP4", "render": "H.264 MOV", "hevc": "HEVC MOV",
                            "proRes": "ProRes 422", "proResHQ": "ProRes 422 HQ"]
            return [
                ("Preset", preset.name), ("Frame", "\(s.width) × \(s.height)"), ("Rate", s.frameRateLabel),
                ("Color", "\(s.colorSpace) · \(s.bitDepth)-bit"),
                ("Audio", "\(s.channels) ch · \(s.sampleRate) Hz"),
                ("Background", "\(bg.red), \(bg.green), \(bg.blue) · blur \(bg.blur ? "on" : "off")"),
                ("Video tracks", plan.videoNames.joined(separator: ", ")),
                ("Audio tracks", plan.audioNames.joined(separator: ", ")),
                ("Start in", plan.workspace), ("Export", delivery[plan.delivery] ?? plan.delivery),
                ("Proxies", preset.proxies ? "On" : "Off"), ("Auto-save & backup", preset.autoSave ? "On" : "Off")
            ]
        }
        var changes = zip(fields(snapshot), fields(target)).compactMap { before, after in
            before.1 == after.1 ? nil : "\(before.0)   \(before.1) → \(after.1)"
        }
        if mode != .preset { changes.insert("Setup   \(mode.rawValue) → From Preset", at: 0) }
        return changes
    }

    func selectRecommendation() {
        guard !busy, let target = suggestedPreset else { return }
        suggestedName = ""
        beforeTemplate = nil
        restore(Options(mode: .preset, format: target))
        error = nil
    }

    func toggleFavorite(_ item: ProjectPreset) {
        guard !busy, presets.contains(where: { $0.name == item.name }) else { return }
        if !favoriteNames.insert(item.name).inserted { favoriteNames.remove(item.name) }
        defaults.set(favoriteNames.sorted(), forKey: Self.favoriteKey)
    }

    private func rememberUse(_ name: String) {
        guard presets.contains(where: { $0.name == name }) else { return }
        recentNames = Array(([name] + recentNames.filter { $0 != name }).prefix(10))
        defaults.set(recentNames, forKey: Self.recentKey)
    }

    private func uniqueName(_ base: String) -> String {
        if !contains(base) { return base }
        var number = 1
        while true {
            let suffix = number == 1 ? " Copy" : " Copy \(number)"
            var prefix = String(base.prefix(60 - suffix.count))
            while prefix.utf8.count + suffix.utf8.count > 240 { prefix.removeLast() }
            let candidate = prefix.trimmingCharacters(in: .whitespacesAndNewlines) + suffix
            if !contains(candidate) { return candidate }
            number += 1
        }
    }

    func duplicatePreset(_ item: ProjectPreset) {
        guard !busy else { return }
        if item.name != presetName || mode != .preset { selectPreset(item) }
        suggestedName = uniqueName(item.name)
        customDraft = current(item.name)
        mode = .custom
        error = nil
    }

    func importPreset() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import Preset"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(url)
    }

    func importFile(_ url: URL) {
        guard !busy, !finished else { return }
        guard presets.count < ProjectPreset.standard.count + 40 else {
            error = "Remove a saved preset before adding another."
            return
        }
        busy = true
        importing = true
        error = nil
        operation = Task {
            defer { importing = false; busy = false; operation = nil }
            do {
                var preset = try await Task.detached { try ProjectPreset.read(from: url) }.value
                try Task.checkCancellation()
                preset.name = uniqueName(preset.name)
                presets.append(preset)
                persistPresets()
                busy = false
                selectPreset(preset)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    func exportPreset(_ item: ProjectPreset) {
        guard !busy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = item.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".json"
        panel.prompt = "Export Preset"
        panel.message = "Choose a new file. Only preset settings are shared."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let preset = item.name == presetName && mode == .preset ? current(item.name) : item
        do {
            try preset.write(to: url)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @Published private(set) var compatibility: StudioMediaCheck?
    private var checkedStamps: [URL: [Int64]]?
    var intervals: SceneCollection?
    var reviewTitle = "Kept videos"
    var selectionIssue: @MainActor @Sendable () -> String? = { nil }
    let fromReview: Bool
    var hasLast: Bool { saved(Self.lastKey) != nil }
    var validation: String? {
        ProjectCreation.validation(name: name, settings: settings, videoTracks: videoTracks, audioTracks: audioTracks)
    }
    var canCreate: Bool {
        compatibility == nil && !busy && !loading && validation == nil && (media.isEmpty || detected != nil || mode != .automatic)
    }

    private struct Options: Codable {
        let mode: ProjectSetupMode
        let format: ProjectPreset
    }
    static let skipKey = "skipProjectSetup"
    static let defaultKey = "projectSetup.default"
    private static let lastKey = "projectSetup.last"
    private static let presetsKey = "projectSetup.presets"
    static let folderKey = "projectSetup.folder"
    private let defaults: UserDefaults
    private let store: NLEDocumentStore
    private let expectedIDs: [URL: String]?
    private let stillValid: () -> Bool
    private var inspected: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var detected: NLESettings?
    var autoMatched: Bool { detected != nil }
    private var automaticFallback = NLESettings()
    private static let favoriteKey = "projectSetup.favorites"
    private static let recentKey = "projectSetup.recent"
    private var previewIdentity: [Int64]?
    private var finished = false
    var onCancel: () -> Void = {}
    var onCreated: (NLEDocument) throws -> Void = { _ in }
    var resolveMismatch: @MainActor (NLESettings, NLESettings) -> Bool? = ProjectSetupModel.ask

    init(defaults: UserDefaults = .standard, store: NLEDocumentStore? = nil,
         kept: [URL]? = nil, expectedIDs: [URL: String]? = nil,
         stillValid: @escaping () -> Bool = { true }) {
        self.defaults = defaults
        self.store = store ?? NLEDocumentStore(directory: ReviewStore.storageDirectory)
        self.expectedIDs = expectedIDs
        fromReview = kept != nil
        self.stillValid = stillValid
        location = defaults.url(forKey: Self.folderKey) ?? URL.moviesDirectory.appending(path: "VideoNest", directoryHint: .isDirectory)
        proxies = defaults.bool(forKey: "autoEditProxies")
        skipNext = defaults.bool(forKey: Self.skipKey)
        if let data = defaults.data(forKey: Self.presetsKey),
           let values = try? JSONDecoder().decode([ProjectPreset].self, from: data) {
            for p in values.prefix(40) where !p.builtIn && p.valid && !contains(p.name) { presets.append(p) }
        }
        let known = Set(presets.map(\.name))
        favoriteNames = known.intersection(defaults.stringArray(forKey: Self.favoriteKey) ?? [])
        recentNames = Array((defaults.stringArray(forKey: Self.recentKey) ?? []).filter(known.contains).prefix(10))
        if let stored = saved(Self.defaultKey) { restore(stored) }
        if let kept {
            name = "Kept Videos"
            inspect(kept)
        }
    }

    private func saved(_ key: String) -> Options? {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Options.self, from: data), value.format.valid else { return nil }
        return value
    }

    private func current(_ title: String) -> ProjectPreset {
        ProjectPreset(name: title, settings: settings, videoTracks: videoTracks,
                      audioTracks: audioTracks, autoSave: autoSave, proxies: proxies, production: production)
    }

    private func restore(_ value: Options) {
        let p = value.format
        presetName = p.name
        mode = value.mode == .preset && !contains(p.name) ? .custom : value.mode
        settings = p.settings
        if mode == .automatic { automaticFallback = settings }
        selectedPlan = p.production
        startWorkspace = p.production?.workspace ?? "Edit"
        preferredDelivery = settings.isHLG ? "hevc" : (p.production?.delivery ?? ProjectCreation.defaultDelivery)
        if mode == .custom { customDraft = p }
        videoTracks = p.videoTracks
        audioTracks = p.audioTracks
        proxies = p.proxies
        autoSave = p.autoSave
        if mode == .automatic, let detected { ProjectFormat.apply(detected, to: &settings) }
    }

    func useLast() {
        if let last = saved(Self.lastKey) { customDraft = nil; beforeTemplate = nil; restore(last); error = nil }
    }

    func setMode(_ next: ProjectSetupMode) {
        guard !busy, next != mode else { return }
        if mode == .custom { customDraft = current(presetName) }
        mode = next
        error = nil
        switch mode {
        case .automatic:
            if selectedPlan != nil {
                let name = presetName
                let fallback = automaticFallback
                restore(Options(mode: .automatic, format: beforeTemplate ?? ProjectPreset.standard[0]))
                automaticFallback = fallback
                beforeTemplate = nil
                presetName = name
            }
            ProjectFormat.apply(detected ?? automaticFallback, to: &settings)
            if detected == nil && !loading && !media.isEmpty { error = "Choose From Preset or Custom to set the timeline format." }
        case .preset:
            selectPreset(presets.first { $0.name == presetName } ?? ProjectPreset.standard[0])
        case .custom:
            if let customDraft { restore(Options(mode: .custom, format: customDraft)) }
        }
    }

    func selectPreset(_ preset: ProjectPreset) {
        guard !busy else { return }
        suggestedName = ""
        if preset.builtIn && preset.production == nil {
            restore(Options(mode: .preset, format: resolved(preset)))
            beforeTemplate = nil
        } else {
            if beforeTemplate == nil && production == nil { beforeTemplate = current(presetName) }
            restore(Options(mode: .preset, format: preset))
        }
        error = nil
    }

    private func contains(_ title: String) -> Bool {
        presets.contains { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }
    }

    private func persistPresets() {
        defaults.set(try? JSONEncoder().encode(presets.filter { !$0.builtIn }), forKey: Self.presetsKey)
    }

    func savePreset(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = current(title)
        guard !busy, item.valid else { error = "Use valid timeline settings and a preset name of 1–60 characters."; return }
        guard !contains(title) else { error = "This preset name is already in use."; return }
        guard presets.count < ProjectPreset.standard.count + 40 else { error = "Remove a saved preset before adding another."; return }
        presets.append(item)
        suggestedName = ""
        presetName = title
        persistPresets()
        error = nil
    }

    func deletePreset(_ item: ProjectPreset) {
        guard !busy, !item.builtIn else { return }
        presets.removeAll { !$0.builtIn && $0.name == item.name }
        favoriteNames.remove(item.name)
        recentNames.removeAll { $0 == item.name }
        defaults.set(favoriteNames.sorted(), forKey: Self.favoriteKey)
        defaults.set(recentNames, forKey: Self.recentKey)
        if item.name == presetName {
            presetName = "Full HD"
            if mode == .preset { mode = .custom }
        }
        persistPresets()
    }

    func chooseFolder() {
        guard !busy else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.directoryURL = location
        picker.prompt = "Choose"
        if picker.runModal() == .OK, let url = picker.url { location = url; error = nil }
    }

    func chooseMedia() {
        guard !busy, !fromReview else { return }
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.allowedContentTypes = MediaQueue.videoExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        picker.prompt = "Add Videos"
        if picker.runModal() == .OK { addMedia(picker.urls) }
    }

    func addMedia(_ urls: [URL]) {
        guard !busy, !fromReview, !urls.isEmpty else { return }
        guard urls.allSatisfy({ $0.isFileURL && !$0.hasDirectoryPath && MediaQueue.videoExtensions.contains($0.pathExtension.lowercased()) })
        else { error = "Choose local video files. Folders and project documents cannot be added here."; return }
        var seen = Set(media)
        inspect(media + urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted })
    }

    func clearMedia() {
        guard !busy, !fromReview else { return }
        inspect([])
        copyMedia = false
    }

    func retryMedia() { if !busy { inspect(media) } }

    func useCompatible() {
        guard !busy, let check = compatibility, !check.ready.isEmpty else { return }
        if let issue = selectionIssue() { error = issue; return }
        do {
            if let intervals {
                let excluded = Set(intervals.scenes.filter { check.stamps[$0.url] == nil }.map(\.id))
                self.intervals = try intervals.skipping(excluded)
            }
            if fromReview { reviewTitle = intervals?.summary ?? "Compatible selection (\(check.ready.count)) · Whole videos" }
            inspect(check.ready, accepted: check.stamps)
        } catch { self.error = error.localizedDescription }
    }

    private func inspect(_ urls: [URL], accepted: [URL: [Int64]]? = nil) {
        compatibility = nil
        checkedStamps = accepted
        inspected?.cancel()
        media = urls
        summary = ""
        error = nil
        detected = nil
        previewIdentity = nil
        preview = nil
        loading = !urls.isEmpty
        guard let url = urls.first else {
            if mode == .automatic { ProjectFormat.apply(automaticFallback, to: &settings) }
            return
        }
        inspected = Task { [weak self] in
            if accepted == nil {
                do {
                    let report = try await StudioMediaCheck.inspect(urls, expected: self?.expectedIDs)
                    try Task.checkCancellation()
                    if !report.problems.isEmpty {
                        self?.compatibility = report
                        self?.loading = false
                        return
                    }
                    self?.checkedStamps = report.stamps
                } catch { return }
            }
            let stamp = self?.checkedStamps?[url]
            guard !Task.isCancelled else { return }
            self?.previewIdentity = stamp
            do {
                guard stamp != nil else { throw NLEImport.Failure.changed }
                let found = try await ProjectFormat.detect(url)
                guard !Task.isCancelled, let self else { return }
                self.detected = found
                self.summary = ProjectFormat.label(found)
                if self.mode == .automatic { ProjectFormat.apply(found, to: &self.settings) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.summary = "No automatic match"
                if self.mode == .automatic { self.error = error.localizedDescription }
            }
            self?.loading = false
            let generator = AVAssetImageGenerator(asset: NLEImport.restrictedAsset(url))
            generator.maximumSize = CGSize(width: 1280, height: 800)
            generator.appliesPreferredTrackTransform = true
            if let frame = try? await generator.image(at: .zero).image,
               !Task.isCancelled { self?.preview = NSImage(cgImage: frame, size: .zero) }
        }
    }

    private static func ask(video: NLESettings, timeline: NLESettings) -> Bool? {
        let alert = NSAlert()
        alert.messageText = "Match the timeline to your first video?"
        alert.informativeText = "Video  " + ProjectFormat.label(video) + "\nTimeline  " + ProjectFormat.label(timeline)
        alert.addButton(withTitle: "Keep Project Settings")
        alert.addButton(withTitle: "Match Frame Size and Rate")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertSecondButtonReturn: return true
        default: return nil
        }
    }

    func cancel() {
        guard !finished else { return }
        if busy { operation?.cancel(); return }
        inspected?.cancel()
        finished = true
        onCancel()
    }

    func create() {
        guard !finished, canCreate else { return }
        if let issue = selectionIssue() { error = issue; return }
        guard stillValid() else { error = "The selection has changed. Close this dialog and check the videos again."; return }
        let usedPreset = mode == .preset ? presetName : nil
        if mode != .automatic, let detected, !ProjectFormat.matches(detected, settings) {
            guard let match = resolveMismatch(detected, settings) else { return }
            // Match only the picture format, preserving the production layout.
            if match { ProjectFormat.apply(detected, to: &settings) }
        }
        let request = ProjectCreation(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            location: location, settings: settings, videoTracks: videoTracks, audioTracks: audioTracks,
            autoSave: autoSave, proxies: proxies, automatic: mode == .automatic,
            copyMedia: copyMedia && !media.isEmpty, media: media, expectedIDs: expectedIDs,
            previewIdentity: previewIdentity, production: production,
            intervals: intervals, selectionIssue: selectionIssue, checkedStamps: checkedStamps)
        busy = true
        error = nil
        operation = Task {
            defer { busy = false; operation = nil }
            do {
                let file = try await request.create(store: store)
                // A successfully committed document owns the outcome even if
                // cancellation arrived during the final atomic move.
                inspected?.cancel()
                try onCreated(file)
                finished = true
                if let usedPreset { rememberUse(usedPreset) }
                let options = Options(mode: mode, format: current(presetName))
                if let data = try? JSONEncoder().encode(options) {
                    defaults.set(data, forKey: Self.lastKey)
                    if makeDefault { defaults.set(data, forKey: Self.defaultKey) }
                }
                defaults.set(location, forKey: Self.folderKey)
                defaults.set(skipNext, forKey: Self.skipKey)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.error = "Creation cancelled. Your settings are still here."
                } else { self.error = error.localizedDescription }
            }
        }
    }

    func consumeShortcut() { defaults.set(false, forKey: Self.skipKey) }

    func blankProject() -> NLEProject {
        var result = ProjectLaunch.emptyProject()
        result.autoSave = autoSave
        result.automaticBackup = autoSave
        result.autoProxies = proxies
        result.sequences[0].settings = settings
        result.sequences[0].matchFirstVideo = mode == .automatic
        ProjectCreation.applyLayout(to: &result, video: videoTracks, audio: audioTracks, plan: production)
        return result
    }
}
