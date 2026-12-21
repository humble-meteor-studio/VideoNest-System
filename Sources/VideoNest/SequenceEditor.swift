// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Synchronization
import Combine
import SwiftUI

/// Serialize draft writes even if the user saves or closes during a write.
actor SequenceStorage {
    // All tabs use one Recovery directory. Its on-disk write lock is
    // nonblocking, so serialize our local draft transactions across tabs.
    // The revision and directory checks still run for every write.
    private static let draftWriter = Mutex(())
    private let store: NLEDocumentStore
    private var recovery: NLERevision?
    private var latest: UInt64 = 0

    init(store: NLEDocumentStore, draft: NLERevision?) {
        self.store = store
        recovery = draft?.requiresNewFile == true ? nil : draft
    }

    func capture(_ value: NLEProject, number: UInt64) throws -> NLERevision? {
        guard number > latest else { return nil }
        latest = number
        let prior = recovery
        recovery = try Self.draftWriter.withLock { _ in
            try store.saveDraft(value, replacing: prior).revision
        }
        return recovery
    }

    func clear(through number: UInt64) throws {
        guard number >= latest else { return }
        latest = number
        if let recovery {
            try Self.draftWriter.withLock { _ in try store.clearDraft(recovery) }
        }
        recovery = nil
    }

    func retryBackup(_ file: NLEDocument) -> NLEDocument {
        store.backedUp(file)
    }

    func save(_ value: NLEProject, url: URL, prior: NLERevision?) throws -> NLEDocument {
        try store.save(value, to: url, replacing: prior)
    }
}

@MainActor final class SequenceEditor: ObservableObject {
    let tabID = UUID()
    @Published var guideVisible = UserDefaults.standard.object(forKey: "studio9.guided") as? Bool ?? true {
        didSet { UserDefaults.standard.set(guideVisible, forKey: "studio9.guided") }
    }
    @Published var outputChoice = StudioOutputChoice()
    @Published var studioProgress: StudioProgress?
    private(set) var portraitSources = Set<UUID>()
    @Published var guideJump: StudioTool?
    @Published var studioMemory = StudioMemory()
    @Published var storyboard = [StudioCard]()
    var visibleReferences = [SequenceLibrary.Item]()
    @Published var libraryCount = 0
    @Published var libraryUnrated = 0
    @Published var libraryOnlyPhotos = false
    @Published var libraryImport = false
    @Published var libraryPicked = [SequenceLibrary.Item]()
    @Published var motionExpanded = false
    @Published var audioDrafts = SequenceAudioDrafts()
    var mixerSection = SequenceMixer.Panel.tracks
    // Remember each tab's working choices without editing the saved template.
    var workspaceChoice: String?
    @Published var deliveryChoice: String?
    var deliveryPreferences = [UUID: SequenceDelivery.Preferences]()
    var separateDelivery = false
    var relinkAfterExportReview: UUID?
    let created = ContinuousClock.now
    @Published private(set) var history: NLEHistory {
        didSet {
            cutCache = nil
            timelineIndex = nil
            if let reviewTrackID, !sequence.tracks.contains(where: { $0.id == reviewTrackID && $0.kind == .video }) {
                self.reviewTrackID = nil
            }
        }
    }
    let cutVisited = PassthroughSubject<Void, Never>()
    private var cutCache: NLECutIndex?
    struct TimelineIndex {
        let tracks: [UUID: NLETrackIndex]
        let sources: [UUID: NLESource]
        let duration: Int64
        let used: Set<UUID>
    }
    var studioPanelState: (media: Bool, inspector: Bool, hidden: Bool, mixer: Bool)?
    var librarySelection: UUID?
    var libraryQuery = ""
    var libraryFilter = SequenceLibrary.Filter.all
    var libraryGroup: UUID?
    var libraryRating = 0
    var libraryProxyOnly = false
    var studioTrackSizes: [UUID: (CGFloat?, [UUID: CGFloat], Bool)] = [:]
    var studioViewports: [UUID: (zoom: Double, offset: Int64)] = [:]
    var draggingTimeline = false
    @Published var cancelTimelineDrag = false
    private var timelineIndex: TimelineIndex?
    var indexed: TimelineIndex {
        if let timelineIndex { return timelineIndex }
        let index = TimelineIndex(tracks: Dictionary(uniqueKeysWithValues: sequence.tracks.map { ($0.id, NLETrackIndex($0)) }),
                                  sources: Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) }),
                                  duration: sequence.duration, used: Set(sequence.tracks.flatMap(\.clips).map(\.sourceID)))
        timelineIndex = index
        return index
    }
    @Published var reviewTrackID: UUID? {
        didSet { cutCache = nil }
    }
    var cutIndex: NLECutIndex {
        if let cutCache { return cutCache }
        let index = NLECutIndex(sequence, selection: selection, trackID: reviewTrackID)
        cutCache = index
        return index
    }
    @Published var selection = Set<UUID>() {
        didSet {
            if selection != oldValue {
                cutCache = nil
                viewer.selectionChanged()
            }
        }
    }
    @Published private(set) var checkingMedia = false
    @Published var offline = Set<UUID>()
    @Published var busy: String?
    @Published var notice: String?
    @Published var message: String?
    @Published var looping = false
    @Published var mode = Mode.precision {
        didSet {
            if oldValue == .precision && mode != .precision {
                viewer.pause()
                viewer.selectionChanged()
            }
        }
    }
    @Published var inPoint: Int64 = 0
    @Published var outPoint: Int64?
    @Published var routing = NLETrackRouting()
    // Pair selector used by existing keyboard automation.
    var targetLayer: Int {
        get {
            guard case .track(let id) = routing.video,
                  let ordinal = sequence.tracks.filter({ $0.kind == .video }).firstIndex(where: { $0.id == id })
            else { return 1 }
            return ordinal + 1
        }
        set {
            let tracks = sequence.tracks.filter { $0.kind == .video }
            guard newValue > 0, newValue <= tracks.count else { return }
            routing = NLETrackRouting(video: .track(tracks[newValue - 1].id))
        }
    }
    @Published var dual = false {
        didSet { if oldValue && !dual { viewer.selectionChanged() } }
    }
    @Published var composing = false
    @Published var showInspector = true
    @Published var showLibrary = false
    @Published var proxyEnabled = UserDefaults.standard.bool(forKey: "autoEditProxies")
    var autoProxyAttempts = Set<UUID>()
    @Published private var warnings = [UUID: String]()
    var formatWarning: String? {
        let visible = sequence.tracks.filter { $0.kind == .video && $0.hidden != true }
        let messages = Set(visible.flatMap(\.clips).compactMap { warnings[$0.sourceID] })
        return messages.isEmpty ? nil : messages.sorted().joined(separator: " ")
    }
    let viewer = SourceMonitor()
    private var proxies = [UUID: NLESource]()
    @Published var previewFormats = false
    @Published var exportOptions = false
    @Published var running: NLEExportJob?
    @Published var progress = 0.0
    @Published private(set) var document: NLEDocument?
    @Published private(set) var draftRevision: NLERevision?
    @Published private(set) var draftIssue: String?
    @Published private(set) var draftPending = false
    @Published private(set) var saveIssue: String?
    @Published private(set) var savingTo: URL?
    @Published private(set) var retryingBackup = false
    enum Mode: String, CaseIterable { case quick = "Quick Edit", precision = "Precision Edit", trim = "Focus Trim" }
    let player = NLEPlayback()
    private let storage: SequenceStorage
    private let owner = UUID()
    private(set) var generation: UInt64 = 0
    private var saved: NLEProject?
    private var checking: Task<Void, Never>?
    var work: Task<Void, Never>?
    var pasteboard: (NLESequence, Set<UUID>)?
    var enterTrimAtEnd = false
    @Published var focusStart = true
    @Published var closeRequested = false
    @Published var renaming = false
    private(set) var closed = false
    private var draftTask: Task<Void, Never>?
    var project: NLEProject { history.project }
    var sequence: NLESequence { project.sequences[sequenceIndex] }
    var sequenceIndex: Int { project.sequences.firstIndex { $0.id == project.activeSequenceID } ?? 0 }
    var tick: Int64 { sequence.settings.frameDuration ?? 1 }
    var dirty: Bool { saved != project }
    var selected: NLEClip? { sequence.tracks.lazy.flatMap(\.clips).first { self.selection.contains($0.id) } }
    var used: Set<UUID> { indexed.used }
    var ready: Bool { busy == nil && offline.isDisjoint(with: used) && indexed.duration > 0 }
    var canPreview: Bool { busy == nil && !checkingMedia && indexed.duration > 0 }
    // Opening the sheet does not authorize an export. Its source map checks the actual
    // intervals (including transition tails) and the frozen job verifies them again.
    var canReviewExport: Bool { canPreview && running == nil && !closed }
    var audioSaveNote: String? {
        let n = audioDrafts.count
        return n > 0 ? "\(n) audio \(n == 1 ? "change" : "changes") not applied" : nil
    }
    /// Follow the actual preview, including outgoing transition handles.
    func missingSource(at tick: Int64) -> NLESource? {
        guard !offline.isEmpty else { return nil }
        let index = indexed
        for track in sequence.tracks {
            guard let table = index.tracks[track.id], let clip = table.clip(at: tick) else { continue }
            if offline.contains(clip.sourceID) { return index.sources[clip.sourceID] }
            if let fade = clip.transition?.duration ?? clip.audioCrossfade,
               tick - clip.start < fade, clip.start > 0, let prior = table.clip(at: clip.start - 1),
               prior.end == clip.start, offline.contains(prior.sourceID) { return index.sources[prior.sourceID] }
        }
        return nil
    }
    var regions: [Range<Int64>] {
        sequence.marks.compactMap { mark -> Range<Int64>? in
            guard mark.anchor == .sequence, !mark.isTitle, mark.subtitle != true, mark.start < sequence.duration else { return nil }
            return mark.start..<min(mark.end, sequence.duration)
        }.sorted { $0.lowerBound < $1.lowerBound }
    }

    init(_ project: NLEProject, file: NLEDocument? = nil, store: NLEDocumentStore, pristine: Bool = false) throws {
        try NLEDocument.validate(project)
        history = try NLEHistory(project: project)
        if let enabled = project.autoProxies { proxyEnabled = enabled }
        let isDraft = file?.revision.isDraft == true
        document = isDraft ? nil : file
        draftRevision = isDraft ? file?.revision : nil
        notice = file?.revision.requiresNewFile == true ? "Earlier project · Save As keeps the original readable in earlier versions." : file?.backupWarning
        // An untouched new layout has no decisions to save or recover.
        saved = pristine ? project : (isDraft ? nil : file?.project)
        storage = SequenceStorage(store: store, draft: isDraft ? file?.revision : nil)
        SequenceDependencies.shared.setOpen(project, owner: owner)
        if file == nil && !pristine { capture() }
        studioMemory = StudioMemory.load(project)
        if let page = studioMemory.pages[sequence.id] {
            workspaceChoice = page.tool.desk.rawValue
            studioPanelState = (page.media, page.inspector, page.hidden, page.mixer)
            selection = page.selection.intersection(sequence.tracks.flatMap(\.clips).map(\.id))
            for (id, info) in studioMemory.pages { studioViewports[id] = (info.zoom, info.offset) }
        }
        verify(at: studioMemory.pages[sequence.id]?.position ?? project.playhead)
    }

    func verify(at position: Int64) {
        checking?.cancel()
        proxies = [:]
        warnings.removeAll()
        portraitSources.removeAll()
        player.unload(at: max(0, min(position, indexed.duration - 1)))
        checkingMedia = true
        offline = Set(project.sources.map(\.id))
        let visibleIDs = used
        let inputs = project.sources.filter { visibleIDs.contains($0.id) }
            + project.sources.filter { !visibleIDs.contains($0.id) }
        let reserved = inputs.flatMap { source in
            var urls = [source.url]
            if proxyEnabled, let copy = source.variants.last(where: { $0.kind == .proxy }) {
                urls.append(copy.url)
            }
            return urls
        }
        NLEProxyCache.protect(reserved, owner: tabID)
        checking = Task { [weak self] in
            for source in inputs {
                guard !Task.isCancelled else { return }
                if (try? await NLEMedia.verify(source)) != nil, !Task.isCancelled {
                    if self?.proxyEnabled == true, source.variants.contains(where: { $0.kind == .proxy }) {
                        let proxy: NLESource?
                        do {
                            let candidate = try await NLEImport.proxy(for: source)
                            try await NLEProxyWriter.checkLayout(source, candidate)
                            proxy = candidate
                        } catch { proxy = nil }
                        guard !Task.isCancelled else { return }
                        self?.proxies[source.id] = proxy
                        if proxy == nil { self?.notice = "Proxy mismatch. Preview uses the original." }
                    }
                    let info = await NLEImport.sourceInfo(source)
                    guard !Task.isCancelled else { return }
                    if info.portrait { self?.portraitSources.insert(source.id) }
                    if let warning = info.warning { self?.warnings[source.id] = warning }
                    self?.offline.remove(source.id)
                }
            }
            guard let self, !Task.isCancelled else { return }
            checkingMedia = false
            refresh(at: player.position)
            SequenceProxyController.shared.consider(self)
        }
    }

    private func refresh(at time: Int64) {
        selection.formIntersection(sequence.tracks.flatMap(\.clips).map(\.id))
        let tick = max(0, min(time, indexed.duration - 1))
        guard indexed.duration > 0, !checkingMedia else { player.unload(at: tick); return }
        if player.updateMixOnly(project, sequenceID: sequence.id, proxies: proxies) { return }
        player.load(project, sequenceID: sequence.id, at: tick, proxies: proxies,
                    previewOffline: offline.intersection(used))
    }

    private func capture() {
        generation += 1
        let number = generation
        var state = project
        state.playhead = player.position
        draftTask?.cancel()
        draftPending = false
        if !dirty {
            draftTask = Task { [weak self] in await self?.clearDraft(through: number) }
            return
        }
        // Turning off recovery never marks a dirty edit as saved. Explicit
        // saves, discard, and the unsaved-changes guard still work normally.
        guard state.autoSave != false else { return }
        draftPending = true
        draftTask = Task { [storage, weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
                let result = try await storage.capture(state, number: number)
                guard let self, let result, !Task.isCancelled, generation == number else { return }
                draftRevision = result
                draftPending = false
                draftIssue = nil
            } catch is CancellationError {} catch {
                guard let self, !Task.isCancelled, generation == number else { return }
                draftPending = false
                draftIssue = "Recovery draft was not saved. \(error.localizedDescription)"
                message = draftIssue
            }
        }
    }

    private func clearDraft(through number: UInt64) async {
        do {
            try await storage.clear(through: number)
            guard generation == number else { return }
            draftPending = false
            draftRevision = nil
            draftIssue = nil
        } catch {
            guard generation == number else { return }
            draftPending = false
            draftIssue = "Could not remove the earlier draft. \(error.localizedDescription)"
        }
    }

    // Always use the committed revision and its verified bytes, even if the
    // timeline has newer edits. A retry never changes history or the draft.
    func retryBackup() {
        guard let file = document, file.project.automaticBackup == true,
              !closed, !retryingBackup, busy == nil else { return }
        retryingBackup = true
        Task {
            defer { retryingBackup = false }
            let updated = await storage.retryBackup(file)
            guard !closed, document?.revision == file.revision else { return }
            document = updated
            notice = updated.backupWarning ?? "Local backup updated for \(file.revision.url.lastPathComponent)."
        }
    }

    func shutdown(discard: Bool = false) {
        storeStudioPage()
        viewer.close()
        NLEProxyCache.protect([], owner: tabID)
        SequenceDependencies.shared.close(owner: owner)
        closed = true
        checking?.cancel()
        work?.cancel()
        player.shutdown()
        if discard {
            draftTask?.cancel()
            let number = generation
            Task { [storage] in try? await storage.clear(through: number) }
        }
        Task { await NLEWaveformCache.shared.retain(sources: []) }
    }

    func save(asNew: Bool, onSaved: (() -> Void)? = nil) {
        guard busy == nil else { return }
        player.pause()
        let needsRampCopy = document?.revision.supportsMultiStageRamp == false && project.hasMultiStageRamp
        let needsCreativeCopy = document?.revision.supportsCreative == false && project.needsCreativeFormat
        let needsAudioCopy = document != nil && document?.revision.studioFormat != true && project.sequences.contains(where: \.usesStudioAudio)
        let needs10 = document?.revision.v10 == false && project.needsV10
        let needs101 = document?.revision.v101 == false && project.needsV101
        let needs102 = document?.revision.v102 == false && project.needsV102
        let older = needs102 || needs101 || needs10 || document?.revision.requiresNewFile == true || needsRampCopy || needsCreativeCopy || needsAudioCopy
        let prior = asNew || older ? nil : document?.revision
        let url: URL
        if let prior { url = prior.url }
        else {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = older ? "\(sequence.name) 10.2.vnedit" : "\(sequence.name).vnedit"
            panel.title = older ? "Save as VideoNest 10.2 Copy" : "Save Project As"
            if needs102 {
                panel.message = "These edits need VideoNest 10.2. Save a separate copy to keep your original project."
            } else if needs101 {
                panel.message = "These edits need VideoNest 10.1. Save a separate copy to keep your original project."
            } else if needs10 {
                panel.message = "These edits need VideoNest 10. Save a separate copy to keep your original project."
            } else if needsAudioCopy {
                panel.message = "Studio audio needs VideoNest 9.0. Choose a new file to keep the original readable in earlier versions."
            } else if needsCreativeCopy {
                panel.message = "Masks, chroma key and new transitions require VideoNest 8.1. Save a separate copy to keep your original project."
            } else if needsRampCopy {
                panel.message = "Multi-stage ramps require build 56 or later. Save a new copy to keep the original readable in earlier builds."
            } else if older {
                panel.message = "Choose a new file to keep the original readable in earlier versions."
            }
            guard panel.runModal() == .OK, let target = panel.url else { return }
            url = target.pathExtension.lowercased() == NLEDocument.ext ? target : target.appendingPathExtension(NLEDocument.ext)
        }
        busy = "Saving…"
        savingTo = url
        var snapshot = project
        if prior == nil && (asNew || older) { snapshot.id = UUID() }
        var value = snapshot
        value.playhead = player.position
        let number = generation
        work = Task {
            defer { busy = nil; savingTo = nil }
            do {
                document = try await storage.save(value, url: url, prior: prior)
                if project.id != snapshot.id {
                    history.reidentify(snapshot.id)
                    SequenceDependencies.shared.setOpen(project, owner: owner)
                    storeStudioPage()
                }
                saved = snapshot
                saveIssue = nil
                if number == generation { draftTask?.cancel() }
                await clearDraft(through: number)
                notice = document?.backupWarning ?? "Saved \(url.lastPathComponent)"
                if !closed, generation == number, document?.backupWarning == nil { onSaved?() }
            } catch {
                saveIssue = error.localizedDescription
                message = saveIssue
            }
        }
    }

    func update(_ body: (inout NLEProject, Int) throws -> Void) {
        guard busy == nil else { return }
        var copy = project
        do {
            try body(&copy, sequenceIndex)
            try commit(copy)
        } catch { report(error) }
    }

    func report(_ error: Error) {
        if let issue = error as? NLEProject.Failure {
            switch issue {
            case .collision: message = "That track already has a clip here. Choose a gap or another track."
            case .insufficientOutHandle(let id):
                let track = sequence.tracks.first { row in row.clips.contains { $0.id == id } }
                let location = track.map { " on \($0.name)" } ?? ""
                message = "Ripple Out: not enough source media after the clip’s out point\(location). Extend it less or move the out point earlier."
            case .locked: message = "Unlock the linked tracks before editing."
            default: message = "This change would make the sequence invalid. Check the boundaries and linked tracks."
            }
        } else { message = error.localizedDescription }
    }

    func commit(_ value: NLEProject) throws {
        guard value != project else { return }
        var next = value
        if next.activeSequenceID != project.activeSequenceID,
           let previous = next.sequences.firstIndex(where: { $0.id == sequence.id }) {
            next.sequences[previous].resumePosition = player.position
        }
        // A later deletion must never re-arm first-clip detection.
        if sequence.matchFirstVideo != nil,
           let i = next.sequences.firstIndex(where: { $0.id == sequence.id }),
           next.sequences[i].duration > 0 || !next.sequences[i].marks.isEmpty {
            next.sequences[i].matchFirstVideo = nil
        }
        try NLEDocument.validate(next)
        let inputsChanged = project.sources != next.sources
        let changedSequence = project.activeSequenceID != next.activeSequenceID
        if changedSequence { storeStudioPage() }
        try history.replace(next)
        SequenceDependencies.shared.setOpen(next, owner: owner)
        let t = changedSequence ? (studioMemory.pages[sequence.id]?.position ?? sequence.resumePosition ?? 0) : player.position
        if changedSequence { reviewTrackID = nil; inPoint = 0; outPoint = nil; routing = NLETrackRouting() }
        if inputsChanged { verify(at: t) } else { refresh(at: t) }
        capture()
    }

    func undo(redo: Bool) {
        guard busy == nil else { return }
        let old = project
        var next = history
        if redo { next.redo() } else { next.undo() }
        if old.activeSequenceID != next.project.activeSequenceID { storeStudioPage() }
        history = next
        SequenceDependencies.shared.setOpen(project, owner: owner)
        if old.activeSequenceID != project.activeSequenceID { reviewTrackID = nil; routing = NLETrackRouting() }
        let time = old.activeSequenceID == project.activeSequenceID ? player.position : (studioMemory.pages[sequence.id]?.position ?? sequence.resumePosition ?? 0)
        if old.sources != project.sources { verify(at: time) } else { refresh(at: time) }
        if old != project { capture() }
    }

    func apply(_ edit: NLEEdit) {
        guard busy == nil else { return }
        do {
            let result = try history.preview(edit)
            let count = result.removedMarks.count + result.changedMarks.count
            if count > 0 {
                player.pause()
                let alert = NSAlert()
                alert.messageText = "Change \(count) linked marks?"
                alert.informativeText = (result.removedMarks + result.changedMarks).prefix(12).map(\.text).joined(separator: "\n")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Continue")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            try commit(result.project)
        } catch { report(error) }
    }

    func chooseMedia(replacing old: NLESource? = nil) {
        guard busy == nil else { return }
        player.pause()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = old == nil
        panel.title = old == nil ? "Append Original Media" : "Locate \(old!.url.lastPathComponent)"
        guard panel.runModal() == .OK else { return }
        append(panel.urls, replacing: old, offerCopies: old == nil)
    }

    func append(_ urls: [URL], replacing old: NLESource? = nil, offerCopies: Bool = false,
                confirmIssues: @MainActor @escaping ([StudioMediaCheck.Problem], Int) -> Bool = StudioMediaCheck.confirm(_:remaining:),
                chooseFolder: @MainActor (Int) -> URL? = StudioCopies.folder(for:)) {
        guard busy == nil, !closed else { return }
        let requested = offerCopies && old == nil ? Set(urls.filter(StudioCopies.candidate)) : []
        let needed = requested.subtracting(project.sources.map(\.url))
        var destination: URL?
        if !needed.isEmpty {
            guard PlaybackPolicy().allowRemux else {
                message = "Turn on compatibility playback to prepare Studio copies, or choose MP4 or MOV files."
                return
            }
            player.pause()
            viewer.pause()
            guard let folder = chooseFolder(needed.count), !closed else { return }
            destination = folder
        }
        busy = old == nil ? "Checking media…" : "Verifying replacement…"
        let target = routing
        let baseline = generation
        work = Task {
            defer { busy = nil }
            do {
                var copy = project
                var issues = [StudioMediaCheck.Problem]()
                var accepted = [(URL, [Int64])]()
                var prepared = [URL: NLESource]()
                var published = [URL: MediaIdentity]()
                try await StudioCopies.settle(needed)
                for url in urls {
                    try Task.checkCancellation()
                    if let old {
                        guard let i = copy.sources.firstIndex(where: { $0.id == old.id }) else {
                            throw NLEDocument.Failure.conflict
                        }
                        copy.sources[i] = try await NLEMedia.relink(old, to: url)
                        continue
                    }
                    let source: NLESource
                    let hasSound: Bool
                    do {
                        guard let stamp = NLEImport.identity(url) else { throw NLEImport.Failure.changed }
                        let existing = copy.sources.first(where: { $0.url == url })
                        if let existing {
                            try await NLEMedia.verify(existing)
                            source = existing
                        } else if let destination, needed.contains(url) {
                            if let ready = prepared[url] { source = ready }
                            else {
                                busy = "Preparing Studio copy of \(url.lastPathComponent)…"
                                source = try await StudioCopies.prepare(url, in: destination)
                                prepared[url] = source
                            }
                            if published[source.url] == nil { published[source.url] = try MediaIdentity(source.url) }
                        } else { source = try await NLEImport.scan(url) }
                        let asset = NLEImport.restrictedAsset(source.url)
                        if source.isStill != true && source.audioOnly != true {
                            guard let video = try await asset.loadTracks(withMediaType: .video).first,
                                  try await video.load(.isDecodable) else { throw NLEImport.Failure.invalidMedia }
                        }
                        hasSound = source.isStill != true ? try await !asset.loadTracks(withMediaType: .audio).isEmpty : false
                        if existing == nil && !copy.sources.contains(where: { $0.id == source.id }) { copy.sources.append(source) }
                        accepted.append((url, stamp))
                    } catch {
                        try Task.checkCancellation()
                        issues.append(.init(url: url, reason: error.localizedDescription))
                        continue
                    }
                    var current = copy.sequences[sequenceIndex]
                    let (v, a) = try target.resolve(in: current, video: source.audioOnly != true, audio: hasSound)
                    let start = [v, a].compactMap { $0 }.map { current.tracks[$0].clips.map(\.end).max() ?? 0 }.max() ?? 0
                    let end = source.isStill == true ? min(source.duration, NLETime.scale * 5) : source.duration
                    var part = NLEClip(sourceID: source.id, start: start, sourceIn: 0, sourceOut: end,
                                       linkID: a != nil && v != nil ? UUID() : nil)
                    if let v { current.tracks[v].clips.append(part) }
                    if let a { part.id = UUID(); current.tracks[a].clips.append(part) }
                    copy.sequences[sequenceIndex] = current
                }
                try Task.checkCancellation()
                guard !closed, generation == baseline else { throw NLEDocument.Failure.conflict }
                if !prepared.isEmpty, let destination {
                    notice = "Studio copies saved in \(destination.lastPathComponent). Keep them with the project."
                }
                if !issues.isEmpty, !confirmIssues(issues, accepted.count) { return }
                try await StudioCopies.settle(Set(published.keys))
                for source in prepared.values {
                    guard try MediaIdentity(source.url) == published[source.url],
                          let stamp = NLEImport.identity(source.url) else { throw NLEImport.Failure.changed }
                    try await NLEMedia.verify(source)
                    accepted.append((source.url, stamp))
                }
                for (url, stamp) in accepted where NLEImport.identity(url) != stamp {
                    throw NLEImport.Failure.changed
                }
                try await commitImport(copy, baseline: baseline)
                // commit already checks changed URLs. A missing file restored
                // in place also needs to be rechecked even without any edit.
                if let old, old.url == urls.first { verify(at: player.position) }
            } catch is CancellationError {} catch { report(error) }
        }
    }

    func reviewExport(separate: Bool = false) {
        guard canReviewExport, !exportOptions else { return }
        player.pause()
        viewer.pause()
        guard allowExportWithDrafts() else { return }
        separateDelivery = separate
        exportOptions = true
    }

    // Legacy callers, including the dedicated separate-clips command, must
    // use exactly the same profile, source checks and queue as Deliver.
    func export(separate: Bool = false) {
        reviewExport(separate: separate)
    }
}
