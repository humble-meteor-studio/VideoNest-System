// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class ClipEditor: ObservableObject {
    @Published var sequenceEditor: SequenceEditor?
    @Published var projectSetup: ProjectSetupModel?
    @Published var otherProjects = [SequenceEditor]()
    @Published var openingProject = false
    var sequenceStore: NLEDocumentStore { NLEDocumentStore(directory: ReviewStore.storageDirectory) }

    var returnsHome = false
    var returnsToReview = false
    var returnTitle: String {
        if returnsHome { return "Return to Home" }
        return returnsToReview ? "Return to Review" : "Return to Player"
    }

    func startProject(_ launch: ProjectLaunch, expectedIDs: [URL: String]? = nil) {
        guard timeline == nil, offlineProject == nil, sequenceEditor == nil, busy == nil else { return }
        switch launch {
        case .blank:
            newProject()
        case .template(let url):
            run("Reading project layout…") {
                let layout = try await ProjectLaunch.layout(from: url, store: self.sequenceStore)
                try Task.checkCancellation()
                self.sequenceEditor = try SequenceEditor(layout, store: self.sequenceStore, pristine: true)
            }
        case .kept(let urls):
            returnsToReview = true
            run("Preparing \(urls.count) kept videos…") {
                let project = try await ProjectLaunch.selection(urls, expectedIDs: expectedIDs)
                try Task.checkCancellation()
                self.sequenceEditor = try SequenceEditor(project, store: self.sequenceStore)
            }
        }
    }

    @Published var transferIssue: String?

    func multitrack() {
        guard let timeline, busy == nil, sequenceEditor == nil else { return }
        stop()
        if timeline.settings.audioOnly || timeline.clips.contains(where: { preparedURLs[$0.url] != nil }) {
            transferIssue = timeline.settings.audioOnly
                ? "Audio Only is enabled. Turn it off to transfer picture edits, or save the audio as a separate file."
                : "This edit depends on prepared media. Save a separate movie, then add it to Studio. The exported picture edits will be flattened."
            return
        }
        run("Preparing a separate multitrack project…") {
            do {
                let project = try await SequenceImport.migrate(timeline)
                try Task.checkCancellation()
                self.sequenceEditor = try SequenceEditor(project, store: self.sequenceStore)
            } catch {
                try Task.checkCancellation()
                self.transferIssue = error.localizedDescription
            }
        }
    }

    func recoverSequence(_ url: URL) {
        guard sequenceEditor == nil else { return }
        stop()
        run("Opening multitrack project…") {
            guard let file = try await SequenceImport.read(url, store: self.sequenceStore) else {
                throw EditProject.invalid
            }
            try Task.checkCancellation()
            self.sequenceEditor = try SequenceEditor(file.project, file: file, store: self.sequenceStore)
        }
    }
    let draft = EditDraft()
    @Published private(set) var offlineProject: EditProject?
    @Published private(set) var unavailable: [URL] = []
    @Published var timeline: EditTimeline? {
        didSet {
            guard original != nil, let timeline, let oldValue,
                  Self.decisionsDiffer(timeline, oldValue) else { return }
            if dirty {
                draft.capture(EditProject(timeline: timeline, expanded: expanded, zoom: zoom)) { [weak self] message in
                    self?.error = message
                }
            } else {
                draft.discard()
            }
        }
    }
    @Published var selectedClip: Int?
    @Published var sourceDurations: [URL: Double] = [:]
    private let media = EditMedia()
    var preparedURLs: [URL: URL] { media.preparedURLs }
    @Published var history = EditHistory()
    @Published var expanded = false
    @Published var focus = false
    @Published var zoom = 1.0
    @Published var busy: String?
    @Published var progress = 0.0
    @Published var error: String?
    @Published var saved: URL?
    @Published var confirming = false
    @Published var discard = false
    @Published var revision = 0
    @Published var audioTracks = 0
    @Published var isPlaying = false
    @Published var previewRange = false
    var shortcut: ((NSEvent) -> Bool)?
    let player = AVPlayer()
    let scrubFrames = QuickScrubFrames()
    private var operation: Task<Void, Never>?
    private(set) var prepared: ClipExport.Plan?
    private var candidates: [ClipExport.Plan] = []
    @Published var pendingChange: EditTimeline?
    @Published var batchResult: String?
    private var candidate: ClipExport.Plan? {
        get { candidates.first }
        set { candidates = newValue.map { [$0] } ?? [] }
    }
    private var generation = UUID()
    private var pendingDrag: EditTimeline?
    private var clock = EditSampleClock(tracks: [:], mappings: [:])
    @Published private(set) var outputPreview: AVQueuePlayer?
    private var previewEnd: AnyCancellable?
    private var previewPlans = [ClipExport.Plan]()
    private var original: EditTimeline?
    private var projectRevision: EditDraft.Revision?
    private(set) var detachedDocument = false

    // Called at close, on Retry, or when edits revert to their baseline.
    // Playhead updates never need to touch the project file.
    private var projectFileChanged: Bool {
        guard let revision = projectRevision else { return false }
        return (try? MediaSelection(revision.url)) != revision.identity
    }

    var dirty: Bool {
        if projects.contains(where: \.dirty) { return true }
        if let original, let timeline, Self.decisionsDiffer(timeline, original) { return true }
        return detachedDocument || projectFileChanged
    }

    private static func decisionsDiffer(_ timeline: EditTimeline, _ original: EditTimeline) -> Bool {
        return timeline.clips != original.clips || timeline.settings != original.settings || timeline.start != original.start
            || timeline.end != original.end || timeline.ranges != original.ranges
    }

    private func run(_ label: String, _ block: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        busy = label
        progress = 0
        error = nil
        let key = UUID()
        generation = key
        operation = Task { [weak self] in
            defer {
                if self?.generation == key { self?.operation = nil; self?.busy = nil }
            }
            do { try await block() }
            catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
        }
    }

    private func source(_ file: URL) async throws -> EditTimeline.Clip {
        guard let stamp = CacheStamp(file) else { throw ClipExport.Failure.changed }
        let url = try await media.prepare(file)
        let clip = try await EditTimeline.source(file, preparedURL: url)
        guard stamp == clip.stamp else { throw ClipExport.Failure.changed }
        sourceDurations[file] = clip.endSeconds
        return clip
    }

    func load(_ file: URL, at time: Double) {
        run("Opening clip…") {
            let input = try await self.source(file)
            let state = EditTimeline(input, at: time)
            try await self.install(state)
            self.original = state
        }
    }

    @Published private(set) var projectURL: URL?

    private func protectSnapshot(_ project: EditProject) {
        guard projectFileChanged || detachedDocument else { return }
        detachedDocument = true
        if draft.current == nil {
            draft.capture(project) { [weak self] in self?.error = $0 }
        }
    }

    func loadProject(_ url: URL) {
        guard timeline == nil, offlineProject == nil || projectURL == url else { return }
        run("Opening project…") {
            if self.offlineProject == nil, let collected = try await NLEPortable.open(url) {
                try Task.checkCancellation()
                self.sequenceEditor = try SequenceEditor(collected, store: self.sequenceStore)
                return
            }
            if self.offlineProject == nil, let file = try await SequenceImport.read(url, store: self.sequenceStore) {
                try Task.checkCancellation()
                self.sequenceEditor = try SequenceEditor(file.project, file: file, store: self.sequenceStore)
                return
            }
            // Retry reconnects the media for the decisions already shown.
            // The project file itself might have moved or been replaced.
            let project: EditProject
            let revision: EditDraft.Revision
            if let cached = self.offlineProject {
                guard let loaded = self.projectRevision else { throw EditProject.invalid }
                project = cached
                revision = loaded
            } else {
                let identity = try MediaSelection(url)
                project = try await EditProject.readOffline(url)
                guard try MediaSelection(url) == identity else { throw MediaMove.MoveError.changed }
                revision = EditDraft.Revision(url: url, identity: identity)
            }
            let missing = await project.unavailableSources()
            try Task.checkCancellation()
            if !missing.isEmpty {
                self.projectRevision = revision
                self.protectSnapshot(project)
                self.unavailable = missing
                self.offlineProject = project
                self.projectURL = url
                return
            }
            let state = project.timeline
            for file in Set(state.clips.map(\.url)) {
                try Task.checkCancellation()
                let source = try await self.source(file)
                guard state.clips.allSatisfy({ $0.url != file || ($0.stamp == source.stamp && $0.endSeconds <= source.endSeconds + 0.000001) })
                else { throw EditProject.invalid }
            }
            try await self.install(state)
            self.projectRevision = revision
            self.protectSnapshot(project)
            self.original = state
            self.offlineProject = nil
            self.unavailable = []
            self.projectURL = self.detachedDocument || EditDraft.contains(url) ? nil : url
            self.expanded = project.expanded
            self.zoom = project.zoom
        }
    }

    var projectSaveLabel: String {
        if offlineProject != nil { return "Save Offline Copy…" }
        return projectURL == nil ? "Save Project…" : "Save New Revision…"
    }

    func saveProject() { saveProject(to: nil) }

    private func projectDestination(source: URL, offline: Bool) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: EditProject.ext) ?? .data]
        panel.directoryURL = offline ? .documentsDirectory : (projectURL ?? source).deletingLastPathComponent()
        let name = (projectURL ?? source).deletingPathExtension().lastPathComponent
        let stem = name.replacingOccurrences(of: #" - Revision( [0-9]+)?$"#, with: "", options: .regularExpression)
        let suffix = offline ? " - Offline" : (projectURL == nil ? "" : " - Revision")
        let base = (projectURL == nil ? name : stem) + suffix
        let directory = panel.directoryURL
        panel.nameFieldStringValue = (1...999).lazy.map {
            base + ($0 == 1 ? "" : " \($0)") + "." + EditProject.ext
        }.first { filename in
            guard let directory else { return true }
            return !FileManager.default.fileExists(atPath: directory.appendingPathComponent(filename).path)
        } ?? (base + " " + UUID().uuidString + "." + EditProject.ext)
        if offline {
            panel.prompt = "Save Offline Copy"
            panel.message = "Only edit settings and original file references will be saved. Reconnect the unchanged originals before exporting."
        } else if projectURL != nil {
            panel.prompt = "Save New Revision"
            panel.message = "Save a separate project file and continue editing it. The previous revision stays unchanged."
        } else {
            panel.message = "Use a new name. Projects store local paths and edit settings. Keep the originals in place."
        }
        let validator = StudioName()
        panel.delegate = validator
        return withExtendedLifetime(validator, { panel.runModal() }) == .OK ? panel.url : nil
    }

    func saveProject(to destination: URL?) {
        let project = offlineProject ?? timeline.map { EditProject(timeline: $0, expanded: expanded, zoom: zoom) }
        guard let project, let source = project.timeline.clips.first?.url, busy == nil else { return }
        stop()
        run("Saving project…") {
            let missing = await project.unavailableSources()
            let offline = self.offlineProject != nil || !missing.isEmpty
            try Task.checkCancellation()
            guard let url = destination ?? self.projectDestination(source: source, offline: offline) else { return }
            let revision: EditDraft.Revision
            if offline { revision = try await project.saveOfflineCopy(to: url) }
            else { revision = try await project.save(to: url) }
            self.projectRevision = revision
            self.detachedDocument = false
            self.projectURL = url
            if self.timeline != nil { self.original = project.timeline }
            self.draft.discard()
        }
    }

    func cancel() { operation?.cancel() }
    func shutdown() {
        projects.forEach { $0.shutdown() }
        otherProjects.removeAll()
        shortcut = nil
        endOutputPreview()
        cancel()
        stop()
        scrubFrames.clear()
        player.replaceCurrentItem(with: nil)
    }

    private func install(_ state: EditTimeline) async throws {
        guard state.clips.count <= EditProject.clipLimit else { throw EditProject.tooManyClips }
        try media.checkSources(Set(state.clips.map(\.url)))
        // A split changes the editing decisions but not the pictures or sound.
        // Keep the decoded frame, waveform and filmstrip across split/undo/redo.
        if let old = timeline, let prepared, player.currentItem?.status == .readyToPlay,
           state.settings == old.settings, state.playbackSpans == old.playbackSpans {
            try prepared.checkSources()
            candidate = nil
            if old.clips != state.clips { selectedClip = nil }
            timeline = state
            revision += 1
            if old.time != state.time || abs(player.currentTime().seconds - state.time) > 0.000001 {
                seek(state.time)
            }
            return
        }
        var settings = state.settings
        settings.audioOnly = false
        let plan = try await ClipExport.prepare(state.clips, settings: settings, preparedURLs: preparedURLs)
        var timing: [URL: [CMTimeMapping]] = [:]
        var sources: [URL: AVAssetTrack] = [:]
        var count = 0
        for url in Set(state.clips.map(\.url)) {
            try Task.checkCancellation()
            let asset = ClipExport.localAsset(preparedURLs[url] ?? url)
            count = max(count, try await asset.loadTracks(withMediaType: .audio).count)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                sources[url] = track
                timing[url] = try await track.load(.segments).filter { !$0.isEmpty }.map(\.timeMapping)
            }
        }
        try Task.checkCancellation()
        clock = EditSampleClock(tracks: sources, mappings: timing)
        audioTracks = count
        prepared = plan
        scrubFrames.clear()
        player.replaceCurrentItem(with: plan.playerItem())
        candidate = nil
        if timeline?.clips != state.clips { selectedClip = nil }
        timeline = state
        revision += 1
        seek(state.time)
    }

    func apply(_ edit: @escaping (inout EditTimeline) -> Void) {
        guard let old = timeline, busy == nil else { return }
        stop()
        var next = old
        edit(&next)
        guard next != old else { return }
        if !old.ranges.isEmpty, next.ranges == old.ranges, old.clips != next.clips,
           !next.retainsPositions(of: old) {
            next.ranges = []
            pendingChange = next
            return
        }
        // A split may change the floating-point sum by one ULP.
        let limit = next.duration
        next.ranges = next.ranges.map { EditRange(id: $0.id, start: $0.start, end: min($0.end, limit)) }
        run("Preparing preview…") {
            try await self.install(next)
            self.history.record(old)
        }
    }

    func addClips() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = EditMedia.nativeExtensions.union(EditMedia.compatibilityExtensions).sorted().compactMap {
            UTType(filenameExtension: $0)
        }
        picker.allowsMultipleSelection = true
        stop()
        guard picker.runModal() == .OK else { return }
        addClips(picker.urls)
    }

    func addClips(_ urls: [URL]) {
        guard let old = timeline, !urls.isEmpty, busy == nil else { return }
        guard urls.count + old.clips.count <= EditProject.clipLimit else {
            error = EditProject.tooManyClips.localizedDescription
            return
        }
        stop()
        run("Checking clips…") {
            var next = old
            for file in urls {
                try Task.checkCancellation()
                let source = try await self.source(file)
                next.clips.append(source)
            }
            next.replace(next.clips, at: old.duration)
            try await self.install(next)
            self.history.record(old)
        }
    }

    func undo(redo: Bool = false) {
        guard let current = timeline, busy == nil else { return }
        var copy = history
        guard let state = copy.restore(current, redo: redo) else { return }
        stop()
        run("Restoring edit…") {
            try await self.install(state)
            self.selectedClip = nil
            self.history = copy
        }
    }

    private var dragDecoder: PreviewDecoder?

    func stop() {
        dragDecoder = nil
        scrubFrames.finish()
        player.pause()
        isPlaying = false
        previewRange = false
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    func seek(_ seconds: Double) { seek(seconds, showLastIncludedFrame: false) }

    func scrubPlayhead(_ seconds: Double) { seek(seconds, showLastIncludedFrame:false, dragging:true) }

    private func seek(_ seconds: Double, showLastIncludedFrame: Bool, dragging: Bool = false) {
        guard let t = timeline, seconds.isFinite else { return }
        if !dragging || dragDecoder == nil { stop() }
        if dragging && dragDecoder == nil { dragDecoder = PreviewDecoder() }
        let x = min(max(seconds, 0), t.duration)
        timeline?.time = x
        // Preview the included side of an exclusive Out without moving the
        // logical boundary. A repeated O or a contiguous I must use that edge.
        let shown = showLastIncludedFrame ? max(t.start, x - 0.00001) : x
        guard let target = try? ClipExport.presentationTime(min(shown, max(0, t.duration - 0.00001))) else { return }
        if let dragDecoder {
            scrubFrames.update(player, timeline: t, target: target.seconds, transform: prepared?.previewTransform ?? .identity)
            dragDecoder.seek(player, seconds:target.seconds, final:false)
        } else {
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func step(_ delta: Int) {
        guard let t = timeline, busy == nil else { return }
        stop()
        guard let position = moved(t, from: t.time, steps: delta) else { return }
        seek(position)
    }

    private func moved(_ t: EditTimeline, from point: Double, steps: Int) -> Double? {
        var position = point
        for _ in 0..<steps.magnitude {
            guard let next = clock.adjacent(t, to: position, forward: steps > 0) else {
                error = "Frame timing is unavailable here. Set an exact time instead."
                return nil
            }
            if next == position { break }
            position = next
        }
        return position
    }

    func play(selection: Bool = false) {
        guard let t = timeline else { return }
        if isPlaying { stop(); return }
        if selection || t.time >= t.duration - 0.001 { seek(selection ? t.start : 0) }
        guard let end = try? ClipExport.presentationTime(t.end) else { return }
        previewRange = selection
        player.currentItem?.forwardPlaybackEndTime = selection ? end : .invalid
        player.play()
        isPlaying = true
    }

    func tick() {
        if let item = player.currentItem, item.status == .failed {
            stop()
            error = item.error?.localizedDescription ?? "The preview could not be played."
            player.replaceCurrentItem(with: nil)
            return
        }
        guard isPlaying, let t = timeline else { return }
        let time = player.currentTime().seconds
        if time.isFinite {
            timeline?.time = min(t.duration, max(0, time))
            if time >= (previewRange ? t.end : t.duration) - 0.001 || player.timeControlStatus == .paused { stop() }
        }
    }

    func boundary(_ first: Bool, _ seconds: Double, dragging: Bool = false) {
        guard let t = timeline, busy == nil, seconds.isFinite else { return }
        guard let snapped = clock.frameStart(t, at: seconds) else {
            error = "Frame timing is unavailable here. Set an exact time instead."
            return
        }
        updateBoundary(t, first: first, point: snapped, newMark: !dragging, dragging: dragging)
    }

    private func updateBoundary(_ old: EditTimeline, first: Bool, point: Double,
                                newMark: Bool = false, dragging: Bool = false) {
        var t = old
        // Starting another range with I/O must never clamp to a previous
        // range. Dragging or nudging a handle cannot move its opposite edge.
        if first {
            if newMark && point >= t.end { t.end = t.duration }
            guard let latest = moved(t, from: t.end, steps: -1) else { return }
            t.start = min(point, latest)
        } else {
            if newMark && point < t.start { t.start = 0 }
            guard let earliest = moved(t, from: t.start, steps: 1) else { return }
            t.end = max(point, earliest)
        }
        guard t.start >= 0, t.end <= t.duration, t.start < t.end else { return }
        if pendingDrag == nil { pendingDrag = old }
        candidate = nil
        timeline = t
        seek(first ? t.start : t.end, showLastIncludedFrame: !first, dragging: dragging)
        if !dragging { finishDrag() }
    }

    func finishDrag() {
        scrubFrames.finish()
        dragDecoder?.finish(player)
        dragDecoder = nil
        if let old = pendingDrag, let t = timeline, old.start != t.start || old.end != t.end { history.record(old) }
        pendingDrag = nil
    }

    func nudge(_ first: Bool, by steps: Int) {
        guard let t = timeline, busy == nil,
              let point = moved(t, from: first ? t.start : t.end, steps: steps) else { return }
        updateBoundary(t, first: first, point: point)
    }

    func select(start: Double, end: Double) {
        guard var t = timeline, busy == nil, start >= 0, end <= t.duration, end > start else { return }
        if t.start != start || t.end != end {
            history.record(t)
            t.start = start
            t.end = end
            timeline = t
            candidate = nil
        }
        seek(start)
    }

    func editRanges(_ change: (inout [EditRange]) -> Void) {
        guard var t = timeline, busy == nil else { return }
        let old = t
        change(&t.ranges)
        guard old != t else { return }
        stop()
        history.record(old)
        timeline = t
        candidate = nil
    }

    func markRange() {
        guard let t = timeline, t.canMark else { return }
        editRanges { $0.append(EditRange(id: UUID(), start: t.start, end: t.end)) }
    }

    enum Output { case selection, joined, separate, entireEdit }

    var outputCount: Int { candidates.count }
    var outputDuration: Double { candidates.reduce(0) { $0 + $1.duration } }

    func confirmSave(_ output: Output = .selection) { prepareOutput(output, preview: false) }
    func previewOutput(_ output: Output = .selection) { prepareOutput(output, preview: true) }

    // AVQueuePlayer normally consumes its last item. Keep the final item
    // attached and rewind, so the sheet remains playable without re-exporting.
    func replayOutput(play: Bool = true) {
        guard let queue = outputPreview, !previewPlans.isEmpty else { return }
        queue.pause()
        if queue.items().count != previewPlans.count {
            queue.replaceCurrentItem(with: previewPlans[0].playerItem())
            for plan in previewPlans.dropFirst() { queue.insert(plan.playerItem(), after:nil) }
        }
        queue.seek(to:.zero, toleranceBefore:.zero, toleranceAfter:.zero)
        if play { queue.play() }
    }

    func endOutputPreview() {
        previewEnd = nil
        previewPlans.removeAll()
        outputPreview?.pause()
        outputPreview?.removeAllItems()
        outputPreview = nil
    }

    private func prepareOutput(_ output: Output, preview: Bool) {
        guard let t = timeline, busy == nil else { return }
        stop()
        candidate = nil
        run("Checking output…") { [self] in
            let groups: [[EditTimeline.Clip]]
            switch output {
            case .entireEdit: groups = [t.clips]
            case .selection: groups = [t.range(t.start, t.end)]
            case .joined: groups = [t.sequence]
            case .separate: groups = t.ranges.map { t.range($0.start, $0.end) }
            }
            guard !groups.isEmpty else { throw ClipExport.Failure.range }
            guard groups.reduce(0, { $0 + $1.count }) <= EditProject.clipLimit else { throw EditProject.tooManyClips }
            try self.media.checkSources(Set(groups.flatMap { $0.map(\.url) }))
            var plans: [ClipExport.Plan] = []
            for group in groups {
                try Task.checkCancellation()
                let plan = try await ClipExport.prepare(group, settings: t.settings, preparedURLs: self.preparedURLs)
                plans.append(plan)
                self.progress = Double(plans.count) / Double(groups.count)
            }
            try Task.checkCancellation()
            if preview {
                // Use the export compositions, including their own crop,
                // orientation and canvas. Keep the edit playhead untouched.
                let queue = AVQueuePlayer(items: plans.map { $0.playerItem() })
                queue.isMuted = self.player.isMuted
                queue.volume = self.player.volume
                queue.actionAtItemEnd = .pause
                self.previewPlans = plans
                self.previewEnd = NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification)
                    .receive(on:RunLoop.main)
                    .sink { [weak self, weak queue] notification in
                        guard let self, let queue, self.outputPreview === queue,
                              let item = notification.object as? AVPlayerItem, item === queue.currentItem else { return }
                        if queue.items().count > 1 {
                            queue.advanceToNextItem()
                            queue.play()
                        } else {
                            self.replayOutput(play:false)
                        }
                    }
                self.outputPreview = queue
                queue.play()
            } else {
                self.candidates = plans
                self.confirming = true
            }
        }
    }

    var saveTitle: String {
        if candidates.count > 1 { return "Choose Folder…" }
        return candidate?.isPassthrough == true ? "Save without re-encoding" : "Re-encode and save"
    }

    var saveDetails: String {
        guard let plan = candidate else { return "" }
        let options = timeline?.settings ?? .init()
        if candidates.count > 1 {
            let losses = Set(candidates.flatMap(\.lossWarnings)).sorted()
            let warning = losses.isEmpty ? "" : " " + losses.joined(separator: " ")
            let count = candidates.filter { !$0.isPassthrough }.count
            let bytes = candidates.compactMap(\.estimatedBytes).map(Double.init)
            let total = bytes.reduce(0, +)
            let formats = Set(candidates.map { $0.fileExtension.uppercased() }).sorted().joined(separator: ", ")
            let size = bytes.count == candidates.count && total < Double(Int64.max)
                ? " · ≈ " + ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file) : ""
            var note = options.audioOnly ? "AAC audio only." : "Each copy uses its first exported clip for framing."
            if count > 0 && !options.audioOnly {
                note += " \(options.quality.title) quality."
                if options.quality != .high && options.audioIndex != nil { note += " Re-encoded audio is stereo AAC." }
            }
            if !preparedURLs.isEmpty { note += " Prepared media may differ from the original." }
            return "\(candidates.count) numbered files · \(editTime(outputDuration)) · \(formats)\(size)\n\(count) will be re-encoded. \(note)\(warning) Other tracks and subtitles are omitted.\n\nCompleted copies are kept if you cancel."
        }
        let layout = plan.outputSize != nil && prepared?.outputSize != plan.outputSize
            ? "Output uses the first exported clip’s dimensions, which differ from the timeline preview.\n\n" : ""
        return layout + "\(editTime(plan.duration)) · \(plan.fileExtension.uppercased()) · \(plan.method)\n\n" + plan.details
    }

    func save() {
        guard let plan = candidate, let source = timeline?.clips.first?.url else { return }
        if candidates.count > 1 {
            let folder = NSOpenPanel()
            folder.canChooseDirectories = true
            folder.canChooseFiles = false
            folder.canCreateDirectories = true
            folder.prompt = "Save Ranges"
            folder.directoryURL = source.deletingLastPathComponent()
            if folder.runModal() == .OK, let url = folder.url { saveBatch(in: url) }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: plan.fileExtension) ?? .movie]
        let parent = source.deletingLastPathComponent()
        panel.directoryURL = parent
        let stem = source.deletingPathExtension().lastPathComponent + " (Edited)"
        let suggested = (1...999).lazy.map { i in
            stem + (i == 1 ? "" : " \(i)") + "." + plan.fileExtension
        }.first { !FileManager.default.fileExists(atPath: parent.appendingPathComponent($0).path) }
        panel.nameFieldStringValue = suggested ?? ("Copy-" + UUID().uuidString + "." + plan.fileExtension)
        panel.message = "Choose a new filename. Existing files are always protected."
        let validator = StudioName()
        panel.delegate = validator
        guard withExtendedLifetime(validator, { panel.runModal() }) == .OK, let url = panel.url else { return }
        save(to: url)
    }

    func saveBatch(in folder: URL) {
        guard busy == nil, candidates.count > 1, let source = timeline?.clips.first?.url else { return }
        let plans = candidates
        candidate = nil
        let stem = String(source.deletingPathExtension().lastPathComponent.prefix(40))
        let targets = plans.enumerated().map { index, plan in
            folder.appendingPathComponent(stem + String(format: " - %02d.", index + 1) + plan.fileExtension)
        }
        if let conflict = targets.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            error = "\(conflict.lastPathComponent) already exists. Choose another folder."
            return
        }
        run("Saving and verifying ranges…") {
            let key = self.generation
            var completed = 0
            do {
                for (i, plan) in plans.enumerated() {
                    try Task.checkCancellation()
                    try await ClipExport.save(plan, to: targets[i], allowReencoding: !plan.isPassthrough) { fraction in
                        Task { @MainActor in
                            if self.generation == key {
                                self.progress = (Double(i) + fraction) / Double(plans.count)
                            }
                        }
                    }
                    completed += 1
                }
                self.batchResult = "\(completed) copies saved and verified in \(folder.path)."
            } catch {
                let reason = Task.isCancelled ? "Cancelled." : error.localizedDescription
                let last = completed > 0 ? "\nLast saved: " + targets[completed - 1].lastPathComponent : ""
                self.batchResult = "\(reason)\n\(completed) of \(plans.count) copies saved in \(folder.path)." + last
            }
        }
    }

    func save(to url: URL) {
        guard let plan = candidate, busy == nil else { return }
        candidate = nil
        run("Saving and verifying…") {
            let key = self.generation
            try await ClipExport.save(plan, to: url, allowReencoding: !plan.isPassthrough) { fraction in
                Task { @MainActor in if self.generation == key { self.progress = fraction } }
            }
            self.saved = url
        }
    }
}

func editTime(_ seconds: Double) -> String {
    let ms = Int(max(0, seconds.isFinite ? seconds : 0) * 1000 + 0.5)
    return String(format: "%02d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000)
}
