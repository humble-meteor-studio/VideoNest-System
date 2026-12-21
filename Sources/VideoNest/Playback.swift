// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AppKit
import AVFoundation
import Combine
import CoreImage
import Foundation

enum PlaybackError: LocalizedError {
    case noMedia, unavailable, unsupported, unsupportedAudio, compatibilityDisabled

    var errorDescription: String? {
        switch self {
        case .noMedia: "No supported video or audio files were found."
        case .unavailable: "Cannot read the file. Check the drive connection and your permission to read the file."
        case .unsupported: "This Mac could not play the file. Check that the download or copy is complete, or try an MP4 copy with H.264 video and AAC audio."
        case .unsupportedAudio: "This Mac could not play the audio file. Check that the file is complete, or try an AAC or MP3 copy."
        case .compatibilityDisabled: "This file did not play directly. In Settings → Playback, turn on Play additional video formats, then reopen the file to try again."
        }
    }
}

@MainActor
final class Playback: ObservableObject {
    typealias Phase = PlaybackCoordinator.Phase
    typealias ItemSource = PlaybackCoordinator.ItemSource

    private struct UndoOperation {
        let isReview: Bool
        let title: String
        let perform: (Playback) throws -> Void
        var recording: (receipt: MoveReceipt, session: UUID, index: Int)?
        var cleanup: CleanupUndo?
    }

    enum Workspace: Equatable { case player, visual, cleanup, editor, studio }
    @Published var workspace = Workspace.player
    weak var fileActionPanel: NSWindow?
    weak var recordingMoveWindow: NSWindow?

    @Published var showsSceneShelf = false
    @Published var sceneCollection = SceneCollection()
    var sceneInput: (url: URL, seconds: Double)?
    var sceneEnd: Double?
    private var editOrigin = Workspace.player
    @Published var keptProposal: KeptProposal?
    @Published var pendingDrop: HomeDropPlan?
    @Published var projectSetup: ProjectSetupModel?
    @Published private(set) var homePresented = false
    @Published private(set) var openingFromHome = false
    private(set) var homeDuplicateFolder: FolderListing?

    func addToEdit(url: URL, seconds: Double) {
        guard EditMedia.accepts(url), seconds.isFinite else { return }
        showSceneShelf(input: (url, max(0, seconds)))
    }

    func showSceneShelf(input: (url: URL, seconds: Double)? = nil) {
        guard workspace == .player || workspace == .visual,
              !showsDuplicates, !fileOperation, !showsSceneShelf else { return }
        do {
            sceneCollection = try SceneCollection.load(directory: ReviewStore.storageDirectory)
            sceneInput = input
            sceneEnd = nil
            quickReview.stop()
            if !isPaused { togglePlaying() }
            showsSceneShelf = true
        } catch { openError = error.localizedDescription }
    }

    func resumeSceneSource() {
        guard showsSceneShelf, workspace == .player, !fileOperation,
              let file = sceneCollection.lastSource, let seconds = sceneCollection.lastSeconds else { return }
        showsSceneShelf = false
        guard let item = sceneCollection.scenes.last(where: { $0.url == file }), item.available else {
            openError = "The original scene source is missing or has changed."
            return
        }
        if activeFile == file, phase == .ready {
            PlayerTransport(playback: self).seek(to: seconds)
        } else if visibleFiles.contains(file) {
            pendingResume = (file, seconds)
            activate(file)
        } else {
            open([file], expandSingle: true, picked: nil, scene: (item, seconds))
        }
    }

    func openCollectedProject(_ project: NLEProject) {
        guard showsSceneShelf, !fileOperation, !editingVideo else { return }
        let editor = ClipEditor()
        do {
            editor.sequenceEditor = try SequenceEditor(project, store: editor.sequenceStore)
            installEditor(editor)
            showsSceneShelf = false
        } catch {
            showsSceneShelf = false
            openError = error.localizedDescription
        }
    }
    let visualState = VisualReviewState()
    var visualReturnID: UUID?
    var cleanupOrigin = Workspace.player
    var editingVideo: Bool { workspace == .editor || workspace == .studio }

    private(set) var clipEditor: ClipEditor?
    private(set) var studioPlayer: Player?
    var canEditVideo: Bool {
        guard workspace == .player, !fileOperation, !showsDuplicates, hasVideo,
              !browser.loading, let url = activeFile else { return false }
        if cameraActive { return camera?.canExport == true && camera?.visibleFrame != nil }
        return EditMedia.accepts(url) && repairSummary == nil
    }

    func beginEditing() {
        guard canEditVideo, let url = activeFile else { return }
        quickReview.stop()
        if !isPaused { togglePlaying() }
        if !cameraActive {
            let editor = ClipEditor()
            clipEditor = editor
            editor.load(url, at: PlayerTransport(playback: self).currentTime)
        }
        studioPlayer = camera
        workspace = cameraActive ? .studio : .editor
    }

    var canStartProject: Bool {
        (workspace == .player || workspace == .visual) && !fileOperation && !showsDuplicates &&
            !browser.loading && !showsSceneShelf && !showsHealth && !openingFromHome && projectSetup == nil
    }

    func installEditor(_ editor: ClipEditor) {
        cancelOpen()
        quickReview.stop()
        if !isPaused { togglePlaying() }
        editOrigin = workspace
        editor.returnsHome = workspace == .player && isHome
        clipEditor = editor
        workspace = .editor
    }

    func beginProject(_ file: URL) {
        guard workspace == .player, canStartProject else { return }
        let editor = ClipEditor()
        installEditor(editor)
        editor.loadProject(file)
    }

    func beginProjectLaunch(_ launch: ProjectLaunch) {
        guard canStartProject else { return }
        let editor = ClipEditor()
        installEditor(editor)
        // A replacement may have the same URL while a folder event is pending.
        // Check the identity that earned Keep before importing any media.
        if case .kept = launch {
            editor.startProject(launch, expectedIDs: reviews.cachedIdentities)
        } else {
            editor.startProject(launch)
        }
    }

    func endEditing(_ copy: URL?) {
        guard editingVideo else { return }
        workspace = copy == nil ? editOrigin : .player
        editOrigin = .player
        clipEditor?.shutdown()
        clipEditor = nil
        studioPlayer = nil
        if let copy { open([copy]) }
    }

    func enterWorkspace(_ mode: Workspace) {
        guard !fileOperation, !showsDuplicates, !editingVideo else { return }
        if mode == .cleanup { cleanupOrigin = workspace }
        quickReview.stop()
        if !isPaused { togglePlaying() }
        workspace = mode
        if mode == .visual && (!reviewing || browser.preview != nil) { startReview(reviewFilter) }
    }

    func inspectVisual(_ url: URL, seconds: Double?) {
        guard !fileOperation, visibleFiles.contains(url) else { return }
        visualReturnID = queueID
        workspace = .player
        if activeFile == url, phase == .ready {
            if let seconds { PlayerTransport(playback: self).seek(to: seconds) }
        } else {
            pendingResume = (url, seconds ?? 0)
            activate(url)
        }
    }

    func beginReviewCleanup() -> Bool {
        guard !fileOperation, !preparingReviews, !browser.loading, filterProgress == nil else { return false }
        beginOperation()
        return true
    }

    func finishReviewCleanup(removing files: Set<URL>) {
        finishCleanup(removing: files)
        if sessionFolder != nil || queue != nil { retryCameraScan() }
    }

    let quickReview = QuickReview()
    let health = HealthScan()
    @Published var showsHealth = false
    let duplicates = DuplicateReview()
    @Published var showsDuplicates = false {
        didSet { if !showsDuplicates { homeDuplicateFolder = nil } }
    }
    let engine = PlaybackCoordinator()
    private var engineChanges: AnyCancellable?
    var player: AVPlayer { engine.player }
    var audioTracks: AudioTrackSelection { engine.audioTracks }
    var subtitles: SubtitlePlayback { engine.subtitles }
    private var cameraChanges: AnyCancellable?
    private var trashProbe: Task<Void, Never>?
    @Published private var verifiedTrash: String?
    private func checkRecordingTrash(_ take: Take?) {
        trashProbe?.cancel()
        verifiedTrash = nil
        guard let take, take.reviewable else { return }
        trashProbe = Task { [weak self, recordingMoves] in
            let accessible = await recordingMoves.canTrash(take)
            guard !Task.isCancelled, self?.queue?.currentTake == take else { return }
            self?.verifiedTrash = accessible ? take.version : nil
        }
    }
    private var cameraPlayer: Player?
    @Published private var cameraFailure: String?
    var camera: Player? { cameraActive && cameraFailure == nil ? cameraPlayer : nil }
    var cameraActive: Bool { activeFile.map(MediaQueue.isCamera) == true }
    var isPaused: Bool {
        if cameraActive { return camera?.playing != true }
        if let hevc = engine.hevc { return !hevc.isPlaying }
        return player.timeControlStatus == .paused
    }
    var phase: Phase {
        guard cameraActive else { return engine.phase }
        if let cameraFailure { return .failed(cameraFailure) }
        guard let camera else { return .loading }
        if !camera.loading && camera.image != nil { return .ready }
        if let message = camera.message { return .failed(message) }
        return .loading
    }
    private func closePlayback() {
        checkRecordingTrash(nil)
        cameraPlayer?.closeIntegrated()
        cameraFailure = nil
        engine.close()
    }
    private func playRecording(_ take: Take?, resume: Double?) {
        engine.close()
        checkRecordingTrash(take)
        cameraFailure = nil
        guard let take, take.playable else {
            cameraPlayer?.closeIntegrated()
            cameraFailure = take?.issue ?? "This recording needs both matching ONE R originals."
            return
        }
        do {
            if cameraPlayer == nil {
                guard let shader = Bundle.main.url(forResource: "Sphere", withExtension: "metal")
                else { throw PreviewError("Cannot locate the 360° renderer. Reinstall VideoNest.") }
                let renderer = try Renderer(shader: shader, prepareInBackground: true)
                let views = ViewStore(directory: ReviewStore.storageDirectory, imported: { try ReviewStore.importedView(for: $0) })
                let player = Player(gpu: renderer, viewStore: views)
                player.onPlaySamples = { [weak self] style in
                    guard let self, self.cameraActive, !self.homePresented else { return }
                    self.quickReview.startTour(self, style: style)
                }
                player.onRecordingChanged = { [weak self] in self?.retryCameraScan() }
                player.onMuteChange = { [weak self] value in
                    guard let self else { return }
                    self.quickReview.updateMutePreference(value)
                    self.player.isMuted = value
                }
                cameraPlayer = player
                // The canvas and transport observe the camera directly. Rebuilding the
                // entire sidebar for every frame is especially costly in large archives.
                cameraChanges = player.objectWillChange.receive(on: RunLoop.main)
                    .map { [weak self] _ in
                        [self?.phase == .ready, self?.camera?.canRate == true,
                         self?.camera?.message != nil, self?.camera?.current != nil]
                    }
                    .removeDuplicates()
                    .sink { [weak self] _ in
                        guard let self, self.cameraActive else { return }
                        self.objectWillChange.send()
                    }
            }
            let frame = min(Double(max(0, take.count - 1)), max(0, (resume ?? 0) * frameRate))
            cameraPlayer?.volume = player.volume
            cameraPlayer?.muted = quickReview.mutePreference ?? player.isMuted
            let autoplay = resume == nil && !homePresented && workspace == .player &&
                !(reviewing && reviewSamples) && !quickReview.isRunning
                && !UserDefaults.standard.bool(forKey: PlayerPreferences.startPaused)
            cameraPlayer?.openIntegrated(take, at: Int(frame.rounded()), autoplay: autoplay)
        } catch { cameraFailure = error.localizedDescription }
    }
    var preparing: Bool { engine.preparing }
    var mediaInfo: MediaInfo? { engine.mediaInfo }
    var itemSource: ItemSource? { engine.itemSource }

    @Published private(set) var queue: MediaQueue? {
        didSet {
            if oldValue?.revision != queue?.revision {
                reviews.bind(queue?.takes ?? [:])
                refreshVisibleFiles()
            }
        }
    }
    @Published var fileQuery = "" {
        didSet {
            guard oldValue != fileQuery else { return }
            quickReview.cancel()
            refreshVisibleFiles()
            if noMoreMatches, let first = visibleFiles.first {
                noMoreMatches = false
                activate(first)
            }
        }
    }
    @Published private(set) var noMoreMatches = false
    @Published private(set) var undoMessage: String?
    @Published var showsLibrary = false
    @Published var showsExportQueue = false
    @Published private(set) var filter = SmartFilter()
    @Published private(set) var filterProgress: Double?
    private var filterTask: Task<Void, Never>?
    private var allowed: Set<URL>?
    let reviews = ReviewStore()
    @Published private(set) var reviewing = false
    @Published private(set) var reviewFilter: ReviewStatus?
    @Published private(set) var reviewed = 0
    @Published private(set) var preparingReviews = false
    @Published var displayReady = true
    // A generation names one load and one receiving surface, even on a retry
    // of the same URL. No reference from a previous surface can unlock it.
    @Published private(set) var reviewGeneration = UUID()
    private(set) var externalReview = false
    private var receivedGeneration: UUID?
    private var explicitFailureChoice: UUID?
    var requiresDisplayReceipt = false
    private weak var receivedItem: AVPlayerItem?
    var needsDisplayReceipt: Bool {
        requiresDisplayReceipt && (receivedGeneration != reviewGeneration || receivedItem !== player.currentItem)
    }
    private var reviewSurfaceReady: Bool {
        !requiresDisplayReceipt || ((cameraActive && !externalReview || !needsDisplayReceipt) &&
            VideoDisplays.shared.reviewWindow(external: externalReview) != nil)
    }
    func setExternalReview(_ external: Bool) {
        if !external { camera?.resumeLocalReview() }
        externalReview = external
        reviewGeneration = UUID()
    }
    func acknowledgePicture(_ file: URL, generation: UUID, external: Bool, window: NSWindow) {
        guard needsDisplayReceipt, generation == reviewGeneration, external == externalReview,
              activeFile == file, phase == .ready, window === VideoDisplays.shared.reviewWindow(external: external) else { return }
        receivedItem = player.currentItem
        receivedGeneration = generation
        objectWillChange.send()
    }
    func allowFileAction(_ file: URL, generation: UUID) {
        guard generation == reviewGeneration, activeFile == file,
              selectedIdentity != nil, (try? MediaSelection(file)) == selectedIdentity else { return }
        if case .failed = phase {} else if phase != .cancelled { return }
        explicitFailureChoice = generation
        objectWillChange.send()
    }
    var failureChoiceRequired: Bool {
        guard requiresDisplayReceipt, explicitFailureChoice != reviewGeneration else { return false }
        if case .failed = phase { return true }
        return phase == .cancelled
    }

    @Published private(set) var reviewHint: String?
    private var hintTask: Task<Void, Never>?
    private var checkpointTask: Task<Void, Never>?
    private var heldDecision: URL? {
        didSet { if heldDecision == nil { revisitOrigin = nil } }
    }
    private struct ReviewOrigin {
        let file: URL
        let id: String
        let seconds: Double
        let frame: Int?
    }
    private var revisitOrigin: ReviewOrigin?
    private var progress = ReviewProgress()
    private var reviewTask: Task<Void, Never>?
    private var pendingResume: (file: URL, seconds: Double)?
    private var sessionFolder: URL?
    private var countedRevision: UUID?
    private var visible = VisibleMedia(files: [], query: "")
    var visibleFiles: [URL] { visible.files }
    var visibleVideoCount: Int { visible.videoCount }
    var totalVideoCount: Int { visible.totalVideoCount }
    var visiblePosition: Int? { queue.flatMap { visible.position(of: $0.index) } }
    var willSwitchPicture: ((URL) -> Void)?
    var didSwitchPicture: (() -> Void)?
    @Published var showingPreviousPicture = false
    var activeFile: URL? { noMoreMatches ? nil : queue?.current }

    func refreshVisibleFiles() {
        let total = countedRevision == queue?.revision ? visible.totalVideoCount : nil
        visible = VisibleMedia(files: queue?.files ?? [], query: searchTerm, takes: queue?.takes ?? [:], reviewing: reviewing, knownTotal: total,
                               includes: !reviewing && reviewFilter == nil && allowed == nil ? nil : { self.matchesFilters($0) })
        if countedRevision != queue?.revision { recountReviews() }
        countedRevision = queue?.revision
    }

    func matchesFilters(_ url: URL) -> Bool {
        if let allowed, !allowed.contains(url) { return false }
        if reviewing {
            if queue?.canReview(url) != true { return false }
            if showingSkipped {
                guard let id = reviews.cachedID(for: url) else { return false }
                return progress.skipped.contains(id)
            }
        }
        guard let reviewFilter else { return true }
        return !MediaQueue.isAudio(url) && reviews.status(for: url) == reviewFilter
    }

    func clearSearch() {
        refreshVisibleFiles()
        if noMoreMatches, let first = visibleFiles.first, fileQuery.isEmpty { activate(first) }
        fileQuery = ""
        if queue == nil { noMoreMatches = false }
    }

    @Published private(set) var fileSort: MediaQueue.SortOrder = .name
    @Published private(set) var canUndoTrash = false
    @Published var showsInspector = false
    var undoFailed = false
    @Published var openError: String? { didSet { if openError == nil { undoFailed = false } } }

    var hasVideo: Bool {
        guard phase == .ready, let file = queue?.current else { return false }
        return !MediaQueue.isAudio(file)
    }

    @Published private(set) var fileOperation = false
    private let recordingMoves = RecordingMoves(directory: ReviewStore.storageDirectory,
        legacy: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == nil
            ? URL.applicationSupportDirectory.appending(path: "app.humblemeteor.videonest.preview360") : nil)
    private var canMoveSelection: Bool {
        guard !showingPreviousPicture else { return false }
        guard !fileOperation, !homePresented, !failureChoiceRequired else { return false }
        guard browser.preview == nil, !browser.loading, filterProgress == nil,
              visiblePosition != nil, activeFile != nil, openError == nil else { return false }
        if cameraActive {
            guard reviewSurfaceReady, let take = queue?.currentTake, take.reviewable, let camera, camera.current == take,
                  camera.canRate, !preparingReviews else { return false }
        }
        if reviewing { return canSkipReview }
        return cameraActive || mediaReadyForFileAction
    }
    var canTrash: Bool { canMoveSelection && (!cameraActive || (verifiedTrash != nil && verifiedTrash == queue?.currentTake?.version)) }
    var canArchive: Bool { canMoveSelection && activeFile.map { !MediaQueue.isAudio($0) } == true }

    private(set) var queueID = UUID()
    private(set) var selectedIdentity: MediaSelection?
    private var undoHistory: [UndoOperation] = []
    private var cleanupTask: Task<Void, Never>?
    private var messageTask: Task<Void, Never>?
    private var sortTask: Task<Void, Never>?
    var duplicateUndoID: UUID? { undoHistory.last?.cleanup?.id }

    var undoTitle: String {
        guard let last = undoHistory.last else { return "Undo" }
        if let batch = last.cleanup { return "\(last.title) · \(batch.moves.count)" }
        return last.title
    }
    private var openTask: Task<Void, Never>?
    init() {
        engineChanges = engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        engine.nextWatchFile = { [weak self] in
            guard let self, self.ordinaryWatch else { return nil }
            return self.neighbor(1)
        }
        engine.shouldAutoplay = { [weak self] in
            guard let self else { return false }
            return self.workspace == .player && !self.homePresented && !self.showsDuplicates && !self.quickReview.isRunning
        }
        engine.onError = { [weak self] in self?.openError = $0 }
        reviews.onRollback = { [weak self] in
            guard let self else { return }
            self.resetReviewUndo()
            self.recountReviews()
            if self.reviewFilter != nil { self.setReviewFilter(self.reviewFilter) }
        }
        reviews.onError = { [weak self] in self?.openError = $0 }
    }

    func inspectCurrent() async { await engine.inspectCurrent() }

    private var retryTask: Task<Void, Never>?
    @Published private(set) var scanningRecordings = false
    private var queueWatch: FolderWatch?
    private var previewWatch: FolderWatch?
    // Opening one file expands to siblings of the same kind. A folder includes both.
    private var siblingAudioOnly: Bool?
    @Published private(set) var browser = FolderBrowser() {
        didSet {
            guard browser.revision != oldValue.revision else { return }
            watchBrowser()
        }
    }

    private func watchBrowser() {
        previewWatch = nil
        if let listing = browser.preview {
            let root = listing.root
            let options = listing.options
            previewWatch = FolderWatch(root: root, recursive: options.recursive) { [weak self] in
                await self?.refreshFolder(root, options: options, preview: true)
            }
        } else {
            watchQueue()
        }
    }

    private func watchQueue() {
        queueWatch = nil
        guard let root = sessionFolder else { return }
        var options = activeOptions
        options.showFolders = FolderOptions.current.showFolders
        if !options.recursive { options.showArchive = FolderOptions.current.showArchive }
        let scope = options
        queueWatch = FolderWatch(root: root, recursive: scope.recursive) { [weak self] in
            // The first watcher event fills a fast-start queue. Reuse its
            // serialized refresh instead of issuing a second independent scan.
            guard let self else { return }
            let session = self.queueID
            await self.refreshFolder(root, options: scope, preview: false)
            if !Task.isCancelled, self.queueID == session { self.scanningRecordings = false }
        }
    }

    // Reads are serialized by each watch. A navigation, sort or local move cancels
    // that watch, so an older snapshot cannot undo a newer selection or file move.
    private func refreshFolder(_ root: URL, options: FolderOptions, preview: Bool) async {
        let session = queueID
        while !Task.isCancelled {
            if fileOperation || (!preview && (filterProgress != nil || preparingReviews)) {
                try? await Task.sleep(for: .milliseconds(150))
                continue
            }
            let snapshot = (preview ? browser.preview?.media : queue)?.revision
            let order = fileSort
            let audioOnly = preview ? browser.preview?.audioOnly : siblingAudioOnly
            let selected = preview ? nil : activeFile
            let identity = selected == nil ? nil : selectedIdentity
            let previous = preview ? browser.preview?.media?.files ?? [] : queue?.files ?? []
            let criteria = filter
            let trackIDs = !preview && reviewing
            let filteredIDs = trackIDs && !criteria.isEmpty ? reviews.cachedIdentities : nil
            let checkMetadata = !preview && criteria.needsMetadata
            let previousMatches = allowed
            let oldTakes = (preview ? browser.preview?.media : queue)?.takes ?? [:]
            let work = Task.detached(priority: .utility) {
                let listing = try await FolderListing.load(root, options: options, order: order, audioOnly: audioOnly, reusing: oldTakes)
                let files = listing.media?.files ?? []
                let newTakes = listing.media?.takes ?? [:]
                let changedTakes = Set(newTakes.keys.filter { newTakes[$0] != oldTakes[$0] })
                let changed = files != previous || !changedTakes.isEmpty || oldTakes.count != newTakes.count
                // Directory notifications do not include a changed path. Revalidate
                // identity off the main actor even when the filenames are identical.
                var currentReplaced = false
                if let selected, let identity, newTakes[selected] == nil, files.contains(selected),
                   let now = try? MediaSelection(selected) { currentReplaced = now != identity }
                let ids = trackIDs ? ReviewStore.scanIdentities(files, takes: listing.media?.takes ?? [:]) : nil
                var renamed: URL?
                var additions = Set<URL>()
                if changed, !preview {
                    let old = Set(previous)
                    let added = files.filter { !old.contains($0) || changedTakes.contains($0) }
                    if let selected, let identity, !files.contains(selected) || (try? MediaSelection(selected)) != identity {
                        // Only follow an unambiguous rename of the same file within its directory.
                        for file in added {
                            try Task.checkCancellation()
                            if (try? MediaIdentity(file)) == identity.file, (try? MediaSelection(file)) == identity {
                                if renamed != nil { renamed = nil; break }
                                renamed = file
                            }
                        }
                    }
                    if !criteria.isEmpty && !trackIDs && !checkMetadata {
                        additions = await criteria.select(from: added, takes: listing.media?.takes ?? [:]) { _ in } ?? []
                    }
                }
                // A new file can replace a filtered video without changing the listing.
                // Recheck only new identities, off the main actor.
                if checkMetadata {
                    // Same-path replacement and in-place changes may not change a review ID.
                    // ArchiveIndex reuses only metadata with a matching fresh stat.
                    additions = await criteria.select(from: files, takes: newTakes) { _ in } ?? []
                } else if let filteredIDs, let ids {
                    let candidates = files.filter { ids[$0] != filteredIDs[$0] || changedTakes.contains($0) }
                    if !candidates.isEmpty {
                        additions = await criteria.select(from: candidates, takes: listing.media?.takes ?? [:]) { _ in } ?? []
                    }
                }
                return (listing, changed, renamed, additions, ids, changedTakes, currentReplaced)
            }
            let result = await withTaskCancellationHandler {
                try? await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled, !fileOperation, queueID == session,
                  root == (preview ? browser.preview?.root : sessionFolder),
                  let (listing, changed, renamed, additions, ids, changedTakes, currentReplaced) = result else { return }
            if snapshot != (preview ? browser.preview?.media : queue)?.revision { continue }
            if order != fileSort { continue }
            health.revalidate()
            if !preview && (trackIDs != reviewing || selected != activeFile || criteria != filter || filterProgress != nil || preparingReviews) {
                continue
            }
            if preview || (browser.preview == nil && browser.root == root) {
                if let focusedFolder, !listing.folders.contains(focusedFolder) { self.focusedFolder = nil }
                if browser.folders != listing.folders || browser.skipped != listing.skipped || (preview && changed) {
                    browser.updateContents(listing)
                }
            }
            if !preview {
                let updates = ids.map { reviews.updateIdentities($0) } ?? []
                let replaced = renamed == nil && (currentReplaced || selected.map { updates.contains($0) && ids?[$0] != nil } == true)
                if changed || replaced || !updates.isEmpty || (checkMetadata && additions != previousMatches) {
                    if checkMetadata { allowed = [] }
                    if allowed != nil { allowed?.subtract(updates); allowed?.subtract(changedTakes) }
                    reconcileQueue(listing, renamed: renamed, additions: additions, replaced: replaced)
                }
            }
            return
        }
    }

    private func reconcileQueue(_ listing: FolderListing, renamed: URL?, additions: Set<URL>, replaced: Bool) {
        guard let previous = queue else { return }
        let current = activeFile
        sortTask?.cancel()
        sortTask = nil
        guard var updated = listing.media else {
            quickReview.cancel()
            closePlayback()
            selectedIdentity = nil
            queue = nil
            noMoreMatches = false
            queueWatch = nil
            if browser.preview == nil {
                browser.updateContents(listing, detachedQuery: fileQuery)
                watchBrowser()
            }
            return
        }
        let retained = (renamed ?? current).flatMap { updated.files.firstIndex(of: $0) }
        let index = retained ?? min(previous.index, updated.files.count - 1)
        _ = updated.move(index - updated.index)
        if let allowed { self.allowed = allowed.intersection(updated.files).union(additions) }
        queue = updated
        if reviewPassEnded { return }
        if let current, MediaQueue.isCamera(current), retained != nil,
           let old = previous.currentTake, let take = updated.currentTake, old != take {
            if old.playable, take.playable, old.fingerprint == take.fingerprint, !old.fingerprint.isEmpty,
               old.master == take.master, cameraPlayer?.current == old, !replaced,
               phase == .ready || phase == .loading {
                // A failed reader has already released its movie. Only a live
                // session can accept an in-place proxy or metadata refresh.
                checkRecordingTrash(take)
                cameraPlayer?.refreshIntegrated(take)
            } else if visiblePosition != nil {
                pendingResume = (updated.current, 0)
                activate(updated.current)
            } else if let next = neighbor(1) ?? neighbor(-1) {
                pendingResume = (next, 0)
                activate(next)
            } else { endSelection() }
        } else if replaced, let current, visiblePosition != nil {
            pendingResume = (current, 0)
            activate(current)
            hint(reviewing ? "The original was replaced. Check this video before rating." : "The file was replaced. Playback paused at the start.")
        } else if let renamed {
            browser.updateSelection(in: sessionFolder, file: renamed)
            engine.followRename(to: renamed)
        } else if retained == nil || replaced {
            // External deletion should never unexpectedly start another video.
            let next = visiblePosition != nil ? updated.current : neighbor(1) ?? neighbor(-1)
            if let next {
                pendingResume = (next, 0)
                activate(next)
            } else { endSelection() }
        }
    }

    private var activeOptions = FolderOptions()
    var sidebarOffset: CGFloat = 0
    var focusedFolder: URL?
    var markedFolder: URL? {
        if let focusedFolder, browser.folders.contains(focusedFolder) { return focusedFolder }
        return browser.highlighted
    }
    var canShowPlayingFolder: Bool { (activeFile != nil || reviewing) && sessionFolder != nil }
    func showPlayingFolder() { browse(sessionFolder, direction: .playing) }
    var hasSidebar: Bool { queue != nil || browser.root != nil }
    var sidebarQuery: String {
        get { browser.preview == nil ? fileQuery : browser.query }
        set {
            if browser.preview != nil { browser.query = newValue }
            else if newValue.isEmpty { clearSearch() }
            else { fileQuery = newValue }
        }
    }

    private func rememberFolder() {
        guard UserDefaults.standard.object(forKey: "sidebarRemember") as? Bool ?? true else {
            browser.forgetPositions()
            return
        }
        let selected = browser.preview == nil ? activeFile : browser.restored.file
        browser.remember(.init(offset: sidebarOffset, file: selected))
    }

    func forgetFolderPositions() { browser.forgetPositions() }

    // Browsing never changes the active player or the queue behind the arrow keys.
    func browse(_ folder: URL?, direction: FolderBrowser.Direction = .visit) {
        guard !fileOperation else { return }
        guard let folder, folder.isFileURL else { return }
        let options = direction == .playing ? activeOptions : FolderOptions.current
        let order = fileSort
        retryTask?.cancel()
        cancelOpen()
        browser.loading = true
        openTask = Task {
            defer { if !Task.isCancelled { browser.loading = false } }
            do {
                let work = Task.detached(priority: .userInitiated) {
                    try await FolderListing.load(folder.standardizedFileURL, options: options, order: order)
                }
                let listing = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                try Task.checkCancellation()
                rememberFolder()
                let sameScope = options.recursive == activeOptions.recursive &&
                    options.includesArchiveFiles == activeOptions.includesArchiveFiles &&
                    (!options.recursive || options.archive == activeOptions.archive)
                let linked = queue != nil && listing.root == sessionFolder &&
                    (direction == .playing || sameScope)
                browser.display(listing, direction: direction, linked: linked)
                sidebarOffset = browser.restored.offset
                guard direction != .refresh, direction != .playing, !linked,
                      UserDefaults.standard.bool(forKey: "sidebarAutoplay"),
                      let media = listing.media else { return }
                let saved = browser.restored.file.flatMap { media.files.contains($0) ? $0 : nil }
                chooseSidebarFile(saved ?? media.current)
            } catch {
                if !Task.isCancelled { openError = error.localizedDescription }
            }
        }
    }

    func chooseSidebarFile(_ url: URL) {
        guard let listing = browser.preview else { select(url); return }
        guard var media = listing.media, let index = media.files.firstIndex(of: url),
              media.move(index - media.index) else { return }
        open([listing.root], expandSingle: true, picked: (listing, media))
    }


    func open(_ urls: [URL], expandSingle: Bool = true) {
        open(urls, expandSingle: expandSingle, picked: nil)
    }

    private enum ReviewRequest {
        case start(ReviewStatus?, Bool)
        case resume(ReviewSession)
    }

    private func open(_ urls: [URL], expandSingle: Bool, picked: (FolderListing, MediaQueue)?,
                      request: ReviewRequest? = nil, scene: (SceneCollection.Item, Double)? = nil) {
        guard !fileOperation, !editingVideo, projectSetup == nil else { return }
        let fromHome = isHome
        health.revalidate()
        quickReview.cancel()
        retryTask?.cancel()
        cancelOpen()
        if fromHome { openingFromHome = true }
        browser.loading = false
        openTask = Task {
            defer { if fromHome && !Task.isCancelled { openingFromHome = false } }
            do {
                try Task.checkCancellation()
                let root = expandSingle && urls.count == 1 ? urls[0].standardizedFileURL : nil
                let folder = root.flatMap { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
                var session: ReviewSession?
                var scope = FolderOptions.current
                var initialStatus: ReviewStatus?
                switch request {
                case let .start(status, recursive):
                    scope.recursive = recursive
                    initialStatus = status
                case let .resume(saved): session = saved
                case nil:
                    if picked == nil, UserDefaults.standard.bool(forKey: "resumeFolder"),
                       root?.hasDirectoryPath == true, let folder {
                        if let saved = reviews.session(for: folder), saved.scope == nil || saved.reviewEnabled == true {
                            session = saved
                        }
                    }
                }
                checkpointTask?.cancel()
                saveSession()
                if let saved = session, saved.reviewEnabled == true {
                    scope.recursive = saved.recursive ?? scope.recursive
                    scope.showArchive = saved.includeArchive ?? scope.showArchive
                }
                let options = scope
                let pendingReview = reviewing && queue == nil && !homePresented
                let fastStart = session == nil && request == nil && !pendingReview
                let order = session.flatMap { MediaQueue.SortOrder(rawValue: $0.sort) } ?? fileSort
                let listing: FolderListing?
                let selection: MediaQueue
                if let picked {
                    (listing, selection) = picked
                } else {
                    let work = Task.detached(priority: .userInitiated) { () async throws -> (FolderListing?, MediaQueue?) in
                        if let folder, let root {
                            if root.hasDirectoryPath {
                                let contents = try await FolderListing.load(folder, options: options, order: order, fastStart: fastStart)
                                return (contents, contents.media)
                            }
                            // Preserve single-file opening even without access to the parent directory.
                            if let contents = try? await FolderListing.load(folder, options: options, order: order, preferred: root, fastStart: fastStart),
                               let media = contents.media {
                                if let selected = media.selecting(root) { return (contents, selected) }
                            }
                        }
                        try Task.checkCancellation()
                        return (nil, try await MediaQueue.open(urls, order: order, expandSingle: expandSingle))
                    }
                    let result = try await withTaskCancellationHandler {
                        try await work.value
                    } onCancel: { work.cancel() }
                    try Task.checkCancellation()
                    listing = result.0
                    guard let media = result.1 else {
                        if request != nil && fromHome {
                            openError = "No reviewable videos in this folder."
                            return
                        }
                        if request != nil { hint("No videos in this folder.") }
                        if let listing {
                            homePresented = false
                            rememberFolder()
                            browser.display(listing, direction: .visit, linked: false)
                            sidebarOffset = browser.restored.offset
                        }
                        return
                    }
                    selection = media
                }
                if let (item, _) = scene, !item.available || selection.current != item.url {
                    openError = "The original scene source is missing or has changed."
                    return
                }
                reviewTask?.cancel()
                preparingReviews = false
                let wantsReview = request != nil || (session?.reviewEnabled ?? pendingReview)
                let hasVideo = selection.files.contains { selection.canReview($0) }
                if wantsReview && !hasVideo && request != nil {
                    if fromHome { openError = "No reviewable videos in this folder." }
                    else { hint("No videos in this folder.") }
                    return
                }
                if wantsReview || session != nil {
                    let files = selection.files
                    let scan = Task.detached(priority: .userInitiated) { ReviewStore.scanIdentities(files, takes: selection.takes) }
                    let ids = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
                    try Task.checkCancellation()
                    reviews.updateIdentities(ids)
                }
                if homePresented { homePresented = false }
                reviewing = wantsReview && hasVideo
                progress = ReviewProgress()
                heldDecision = nil
                session = session?.updatingCameraIDs(using: selection.takes)
                if reviewing, let session { progress.restore(session) }
                cancelFilter()
                filter = SmartFilter()
                allowed = nil
                if picked == nil && (request == nil || fromHome) { browser = FolderBrowser() }
                let query = !fromHome && request != nil && browser.preview == nil ? fileQuery : browser.query
                activeOptions = listing?.options ?? options
                sessionFolder = folder
                siblingAudioOnly = listing?.audioOnly ?? root.flatMap { $0.hasDirectoryPath ? nil : MediaQueue.isAudio($0) }
                scanningRecordings = listing?.deferredRecordings == true
                browser.link(to: folder, folders: listing?.folders ?? [], skipped: listing?.skipped ?? 0)
                pendingResume = scene.map { ($0.0.url, $0.1) }
                sortTask?.cancel()
                queueID = UUID()
                noMoreMatches = false
                reviewFilter = reviewing ? session?.reviewFilter ?? initialStatus : nil
                fileQuery = session?.search ?? query
                if session != nil { fileSort = order }
                queue = selection
                if order != fileSort { scheduleSort() }
                if let session {
                    UserDefaults.standard.set(session.sidebarVisible, forKey: "sidebarPinned")
                    if let data = session.smartFilters, let saved = try? JSONDecoder().decode(SmartFilter.self, from: data), !saved.isEmpty {
                        closePlayback()
                        noMoreMatches = true
                        applyFilter(saved, resume: session)
                    } else { restoreSelection(session, files: selection.files) }
                } else if reviewing && visiblePosition == nil {
                    if let first = visibleFiles.first { activate(first) } else { endSelection() }
                } else { loadCurrent() }
            } catch {
                guard !Task.isCancelled else { return }
                openError = error.localizedDescription
            }
        }
    }

    private func restoreSelection(_ saved: ReviewSession, files: [URL]) {
        if saved.finished == true && reviewing { endSelection(); return }
        let restored = reviews.restoredFile(saved, in: files)
        let selected = restored.flatMap { visibleFiles.contains($0) ? $0 : nil }
        // A saved correction can be outside the rating filter. The first visible
        // row may be skipped or already visited, including in older sessions.
        let fallbackIndex = restored.flatMap { progress.indices[$0] } ?? -1
        guard let file = selected ?? (reviewing ? visible.next(after: fallbackIndex, matching: remainingInPass) : visibleFiles.first) else {
            endSelection()
            return
        }
        pendingResume = (file, file == restored ? (saved.cameraFrame.map { Double($0) / frameRate } ?? saved.position) : 0)
        activate(file)
    }

    private func neighbor(_ direction: Int) -> URL? {
        queue.flatMap { visible.neighbor(of: $0.index, direction: direction) }
    }

    func move(_ offset: Int) {
        quickReview.cancel()
        if let file = neighbor(offset) { select(file) }
    }

    var searchTerm: String { fileQuery.trimmingCharacters(in: .whitespacesAndNewlines) }

    func canMove(_ direction: Int) -> Bool { neighbor(direction) != nil }

    func setFileSort(_ order: MediaQueue.SortOrder) {
        guard !fileOperation else { return }
        guard fileSort != order, hasSidebar else { return }
        fileSort = order
        watchQueue()
        scheduleSort()
        if browser.preview != nil { browse(browser.root, direction: .refresh) }
    }

    private func scheduleSort() {
        sortTask?.cancel()
        guard let snapshot = queue else { return }
        let order = fileSort
        let work = Task.detached(priority: .userInitiated) {
            var sorted = snapshot
            sorted.sort(by: order)
            return sorted
        }
        sortTask = Task { [weak self] in
            var sorted = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, let current = self.queue, current.revision == snapshot.revision,
                  let index = sorted.files.firstIndex(of: current.current) else { return }
            _ = sorted.move(index - sorted.index)
            self.queue = sorted
            self.sortTask = nil
        }
    }

    func select(_ url: URL) {
        guard !fileOperation else { return }
        if homePresented, visibleFiles.contains(url) { dismissHome() }
        quickReview.cancel()
        guard activeFile != url, visibleFiles.contains(url) else { return }
        activate(url)
    }

    private func activate(_ url: URL) {
        guard !fileOperation else { return }
        guard var selection = queue, let index = (reviewing ? progress.indices[url] : nil) ?? selection.files.firstIndex(of: url),
              selection.move(index - selection.index) else { return }
        progress.ended = false
        noMoreMatches = false
        willSwitchPicture?(url)
        queue = selection
        loadCurrent(navigation: true)
        didSwitchPicture?()
    }

    func cancelPreparation() {
        quickReview.cancel()
        engine.cancelPreparation()
    }

    func retryCameraScan() {
        guard !fileOperation else { return }
        if let listing = browser.preview { browse(listing.root, direction: .refresh) }
        else if let folder = sessionFolder {
            retryTask?.cancel()
            retryTask = Task { await refreshFolder(folder, options: activeOptions, preview: false) }
        } else if let snapshot = queue {
            // A multi-selection has no folder watcher. Recheck the exact set
            // and keep its order, including when a lens file was replaced.
            retryTask?.cancel()
            let session = queueID
            retryTask = Task {
                do {
                    let available = await Task.detached {
                        snapshot.files.filter { CacheStamp($0) != nil }
                    }.value
                    let fresh = try await MediaQueue.grouped(available, order: nil, reusing: snapshot.takes)
                    guard !Task.isCancelled, session == queueID, queue?.revision == snapshot.revision,
                          !fileOperation else { return }
                    guard let fresh else {
                        if available.isEmpty { closePlayback(); queue = nil; selectedIdentity = nil }
                        return
                    }
                    if reviewing {
                        await reviews.prepare(fresh.files, takes: fresh.takes)
                        guard !Task.isCancelled, session == queueID, queue?.revision == snapshot.revision else { return }
                    }
                    let listing = FolderListing(root: snapshot.current.deletingLastPathComponent(), folders: [],
                                                media: fresh, options: activeOptions, audioOnly: nil, skipped: 0)
                    let changes = self.filter
                    let matching = await changes.select(from: fresh.files, takes: fresh.takes) { _ in }
                    guard !Task.isCancelled, session == queueID, queue?.revision == snapshot.revision,
                          changes == filter, !fileOperation else { return }
                    allowed = matching
                    reconcileQueue(listing, renamed: nil, additions: [], replaced: false)
                } catch { if !Task.isCancelled { openError = error.localizedDescription } }
            }
        }
    }
    func retryPreparation() { loadCurrent() }
    func togglePlaying() {
        // Camera transport ends a tour itself. Cancelling first would pause the
        // tour and make the same key press immediately resume normal playback.
        if cameraActive { camera?.toggle() }
        quickReview.cancel()
        if !cameraActive { engine.togglePlaying() }
    }
    func skip(_ seconds: Double) {
        if cameraActive { camera?.skip(seconds: seconds) }
        quickReview.cancel()
        if !cameraActive { engine.skip(seconds) }
    }
    func canStepFrame(_ offset: Int) -> Bool {
        guard cameraActive else { return engine.canStepFrame(offset) }
        guard isPaused, phase == .ready, let camera, let take = queue?.currentTake else { return false }
        return (0..<take.count).contains(camera.position + offset)
    }
    func stepFrame(_ offset: Int, whileHeld: (() -> Bool)? = nil) {
        quickReview.cancel()
        if cameraActive {
            if canStepFrame(offset), whileHeld?() != false { camera?.step(offset) }
        } else { engine.stepFrame(offset, whileHeld: whileHeld) }
    }
    func captureFrame() async -> CIImage? { await engine.captureFrame() }

    var ordinaryWatch: Bool {
        workspace == .player && !reviewing && !homePresented && !showsDuplicates && !editingVideo &&
            !cameraActive && !fileOperation && !quickReview.isRunning && browser.preview == nil
    }

    private func loadCurrent(navigation: Bool = false) {
        reviewGeneration = UUID()
        quickReview.cancel()
        guard let url = activeFile else { closePlayback(); return }
        browser.updateSelection(in: sessionFolder, file: url)
        heldDecision = nil
        selectedIdentity = try? MediaSelection(url)
        let resume = pendingResume?.file == url ? pendingResume?.seconds : (workspace == .player && !homePresented ? nil : 0)
        pendingResume = nil
        if cameraActive {
            playRecording(queue?.currentTake, resume: resume)
        } else {
            // Start the selected file's asynchronous probe before releasing the
            // lenses. Item installation returns to this actor after close.
            cameraFailure = nil
            engine.open(url, resume: resume, watchNavigation: navigation && ordinaryWatch)
            if let cameraPlayer, cameraPlayer.current != nil { cameraPlayer.closeIntegrated() }
        }
        if workspace == .player && reviewing && reviewSamples && resume == nil { quickReview.startSamples(self) }
        checkpointReview()
    }

    func archiveCurrent() {
        guard canArchive else { return }
        let defaults = UserDefaults.standard
        let folder = defaults.string(forKey: PlayerPreferences.archiveFolder) ?? PlayerPreferences.defaultArchiveFolder
        if cameraActive { requestRecordingMove(trash: false, folder: folder); return }
        moveCurrent { file, expected in
            try MediaArchive.move(file, toFolderNamed: folder,
                                  includeSubtitles: defaults.bool(forKey: "archiveSubtitles"), expected: expected)
        }
    }

    func trashCurrent() {
        if cameraActive {
            guard canTrash else { hint("Trash is unavailable. Use Archive or Remove Later."); return }
            requestRecordingMove(trash: true, folder: "")
            return
        }
        moveCurrent { try MediaMove.trash($0, expected: $1) }
    }

    private func moveCurrent(using perform: (URL, MediaSelection) throws -> MediaMove) {
        guard canTrash, let selection = queue, !MediaQueue.isCamera(selection.current) else { return }
        do {
            guard let selectedIdentity else { throw MediaMove.MoveError.changed }
            let move = try perform(selection.current, selectedIdentity)
            let destination = move.isTrash ? "Trash" : move.folder.lastPathComponent
            registerUndo(title: (move.isTrash ? "Undo Move to Trash" : "Undo Archive") + " · " + move.source.lastPathComponent,
                         message: "\(move.source.lastPathComponent) → \(destination)") {
                [id = queueID, index = selection.index] playback in
                try move.restore()
                if id == playback.queueID { playback.restore(move.source, at: index) }
            }
        } catch MediaMove.MoveError.missingTrashURL {
            openError = MediaMove.MoveError.missingTrashURL.localizedDescription
        } catch {
            openError = "Could not move the file. " + error.localizedDescription
            return
        }
        removeMovedItem(selection)
    }

    var willRemoveCurrentItem: (() -> Void)?

    private func removeMovedItem(_ original: MediaQueue) {
        willRemoveCurrentItem?()
        var selection = original
        retryTask?.cancel()
        cancelOpen()
        browser.loading = false
        let next = neighbor(1) ?? neighbor(-1)
        let hasFiles = selection.removeCurrent()
        if let next, hasFiles, let index = selection.files.firstIndex(of: next) {
            _ = selection.move(index - selection.index)
            queue = selection
            loadCurrent()
        } else {
            quickReview.cancel()
            closePlayback()
            queue = hasFiles ? selection : nil
            noMoreMatches = hasFiles || !searchTerm.isEmpty
            if reviewing { progress.ended = true }
        }
        if queue == nil { queueWatch = nil } else { watchQueue() }
        if sortTask != nil { scheduleSort() }
        if queue == nil || browser.preview != nil || FolderOptions.current.showArchive {
            browse(browser.root, direction: .refresh)
        }
    }

    private func restore(_ url: URL, at index: Int, take: Take? = nil) {
        watchQueue()
        if let take {
            var takes = queue?.takes ?? [:]
            takes[url] = take
            reviews.bind(takes)
        }
        let matches = (take?.members.contains { MediaQueue.matches($0, query: searchTerm) } ??
            MediaQueue.matches(url, query: searchTerm)) &&
            (take != nil ? (!reviewing || reviewFilter == nil || reviews.status(for: url) == reviewFilter) : matchesFilters(url))
        if var selection = queue {
            selection.restore(url, at: index, select: matches, take: take)
            queue = selection
        } else {
            queue = MediaQueue(files: [url], index: 0, takes: take.map { [url: $0] } ?? [:])
        }
        if browser.preview != nil || FolderOptions.current.showArchive { browse(browser.root, direction: .refresh) }
        if matches {
            progress.ended = false
            noMoreMatches = false
            loadCurrent()
        }
        scheduleSort()
        if allowed != nil { applyFilter(currentFilter) }
    }

    func registerUndo(isReview: Bool = false, title: String, message: String, perform: @escaping (Playback) throws -> Void) {
        undoHistory.append(UndoOperation(isReview: isReview, title: title, perform: perform))
        canUndoTrash = true
        messageTask?.cancel()
        undoMessage = message
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.undoMessage = nil }
        }
    }

    func discardUndo() {
        guard !undoHistory.isEmpty else { return }
        undoHistory.removeLast()
        undoMessage = nil
        canUndoTrash = !undoHistory.isEmpty
    }

    func undoTrash() {
        guard !fileOperation else { return }
        guard let operation = undoHistory.last else { return }
        if let cleanup = operation.cleanup {
            undoCleanup(cleanup)
            return
        }
        if let move = operation.recording {
            beginOperation()
            Task {
                do {
                    let restored = try await recordingMoves.undo(move.receipt)
                    discardUndo()
                    fileOperation = false
                    if move.session == queueID, let url = restored.master {
                        restore(url, at: move.index, take: restored)
                    }
                } catch {
                    undoFailed = true
                    openError = "Could not restore the recording. " + error.localizedDescription
                }
                finishOperation()
            }
            return
        }
        do {
            cancelFilter()
            try operation.perform(self)
            undoHistory.removeLast()
            canUndoTrash = !undoHistory.isEmpty
            undoMessage = nil
        } catch {
            undoFailed = true
            openError = operation.isReview ? "Could not undo the review. " + (reviews.storageError ?? error.localizedDescription)
                : "Could not restore the file. " + error.localizedDescription
        }
    }

    func close() {
        guard !fileOperation else { return }
        homePresented = false
        saveSession()
        checkpointTask?.cancel()
        hintTask?.cancel()
        reviewHint = nil
        reviewing = false
        reviewFilter = nil
        progress = ReviewProgress()
        heldDecision = nil
        cancelFilter()
        allowed = nil
        filter = SmartFilter()
        sessionFolder = nil
        browser = FolderBrowser()
        sidebarOffset = 0
        reviewTask?.cancel()
        preparingReviews = false
        pendingResume = nil
        queueID = UUID()
        noMoreMatches = false
        sortTask?.cancel()
        retryTask?.cancel()
        cancelOpen()
        quickReview.cancel()
        scanningRecordings = false
        closePlayback()
        queue = nil
        openError = nil
    }

    func shutdown() async {
        close()
        await health.stop()
        await duplicates.shutdown()
        reviews.flush()
        await engine.shutdown()
    }
}

extension Playback {
    private func inReviewScope(_ file: URL) -> Bool {
        allowed?.contains(file) != false && queue?.matches(file, query: searchTerm) == true
    }

    private func remainingInPass(_ file: URL) -> Bool {
        guard let id = reviews.cachedID(for: file), !progress.visited.contains(id) else { return false }
        return showingSkipped == progress.skipped.contains(id)
    }

    private var reviewPosition: Double {
        guard phase == .ready else { return 0 }
        let seconds = camera.map { Double($0.frame) / frameRate } ?? engine.hevc?.currentTime ?? player.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    private var returnToPass: ReviewOrigin? {
        guard reviewing, heldDecision == activeFile, visiblePosition == nil,
              let origin = revisitOrigin, reviews.cachedID(for: origin.file) == origin.id,
              visibleFiles.contains(origin.file), remainingInPass(origin.file) else { return nil }
        return origin
    }

    var progressTarget: URL? {
        guard reviewing, !fileOperation, !preparingReviews, !browser.loading, browser.preview == nil,
              filterProgress == nil, let id = progress.lastRatedID, let queue else { return nil }
        // Only bypass the rating pass. Keep the session, search and file scope intact.
        var target: URL?
        for file in queue.files where reviews.cachedID(for: file) == id {
            guard target == nil else { return nil }
            target = file
        }
        guard let target, queue.canReview(target), inReviewScope(target),
              reviewFilter != nil || showingSkipped || visibleFiles.contains(target) else { return nil }
        return target
    }

    func previousRatedVideo() {
        guard let file = progressTarget, let id = progress.lastRatedID else { return }
        guard reviews.liveID(for: file) == id else {
            hint("The file changed. Check the selection again.")
            return
        }
        if visibleFiles.contains(file) { select(file); return }
        if homePresented { dismissHome() }
        quickReview.cancel()
        if activeFile != file || reviewPassEnded {
            var origin: ReviewOrigin?
            if let current = activeFile, visiblePosition != nil, let id = reviews.cachedID(for: current) {
                origin = ReviewOrigin(file: current, id: id, seconds: reviewPosition, frame: camera?.frame)
            }
            pendingResume = (file, 0)
            activate(file)
            revisitOrigin = origin
        }
        guard activeFile == file else { return }
        heldDecision = file
        hint("Previous rated video · Outside the current filter")
    }

    var reviewSamples: Bool { progress.samples }
    var reviewPassEnded: Bool { reviewing && progress.ended }
    var reviewFolderName: String { sessionFolder?.lastPathComponent ?? "Selected files" }
    var reviewRecursive: Bool { activeOptions.recursive }
    var showingSkipped: Bool { progress.showingSkipped }
    var skippedCount: Int { progress.skipped.count }
    var newVideoCount: Int { progress.newCount }
    func reviewCount(_ status: ReviewStatus) -> Int { progress.totals[status] ?? 0 }
    var reviewEndTitle: String {
        if !searchTerm.isEmpty || !filter.isEmpty { return visibleFiles.isEmpty ? "No videos match these filters" : "Filtered pass finished" }
        if showingSkipped { return "Skipped pass finished" }
        if reviewFilter == .again { return "Review Again pass finished" }
        if reviewFilter == .removeLater { return "Removal check finished" }
        if reviewFilter == .keep { return "Keep pass finished" }
        if totalVideoCount == 0 { return "No videos in this folder" }
        return reviewed == totalVideoCount ? "First pass complete" : "Pass finished"
    }

    private var resumeCandidate: ReviewSession? {
        guard UserDefaults.standard.bool(forKey: "resumeFolder"),
              let root = browser.root, let saved = reviews.session(for: root),
              saved.scope != nil || saved.reviewEnabled == true else { return nil }
        return saved
    }
    var canResumeReview: Bool { resumeCandidate != nil }
    var resumeReviewTitle: String {
        guard let saved = resumeCandidate else { return "Resume Last Session" }
        if saved.finished == true { return "Review Summary" }
        if let n = saved.remaining { return "Resume Review · " + n.formatted() + " left" }
        return "Resume Last Session"
    }

    private func checkpointReview() {
        checkpointTask?.cancel()
        guard reviewing, UserDefaults.standard.bool(forKey: "resumeFolder") else { return }
        checkpointTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            self?.saveSession()
        }
    }

    func saveSession(ending: Bool = false) {
        guard UserDefaults.standard.bool(forKey: "resumeFolder"), let folder = sessionFolder,
              !preparingReviews, let file = activeFile ?? queue?.current else { return }
        if !reviewing {
            guard phase == .ready, reviews.session(for: folder)?.scope == nil else { return }
        }
        let origin = returnToPass
        var saved = ReviewSession(file: origin?.file ?? file, position: origin?.seconds ?? reviewPosition, sort: fileSort.rawValue,
                                  search: fileQuery, reviewFilter: reviewFilter, smartFilters: try? JSONEncoder().encode(currentFilter),
                                  sidebarVisible: UserDefaults.standard.bool(forKey: "sidebarPinned"), reviewEnabled: reviewing && !ending)
        saved.cameraFrame = origin == nil ? camera?.frame : origin?.frame
        if reviewing {
            saved.reviewFolder = folder
            saved.reviewDate = Date()
            saved.ratedVideos = reviewed
            saved.totalVideos = totalVideoCount
            saved.scope = showingSkipped ? "skipped" : reviewFilter?.rawValue ?? "all"
            saved.recursive = activeOptions.recursive
            saved.includeArchive = activeOptions.showArchive
            saved.finished = reviewPassEnded
            saved.samples = reviewSamples
            saved.skippedIDs = progress.skipped
            saved.passIDs = progress.visited
            saved.remaining = reviewPassEnded ? 0 : visibleFiles.count { remainingInPass($0) }
            if heldDecision == activeFile && visiblePosition == nil && saved.remaining == 0 { saved.finished = true }
            saved.lastRatedID = progress.lastRatedID
            saved.knownIDs = reviews.currentIDs
        }
        reviews.save(saved, for: folder)
    }

    func resumeReview() {
        guard let root = browser.root, var saved = resumeCandidate else { return }
        saved.reviewEnabled = true
        open([root], expandSingle: true, picked: nil, request: .resume(saved))
    }

    func startReview(_ status: ReviewStatus? = nil, recursive: Bool? = nil) {
        guard !fileOperation else { return }
        if let root = browser.root, browser.preview != nil || (recursive != nil && recursive != activeOptions.recursive) {
            open([root], expandSingle: true, picked: nil, request: .start(status, recursive ?? FolderOptions.current.recursive))
            return
        }
        if reviewing, !preparingReviews {
            setReviewFilter(status)
            return
        }
        reviewTask?.cancel()
        progress = ReviewProgress()
        reviewing = true
        reviewFilter = status
        guard let files = queue?.files else { return }
        guard totalVideoCount > 0 else {
            reviewing = false
            reviewFilter = nil
            hint("No videos in this folder.")
            return
        }
        preparingReviews = true
        reviewTask = Task { [weak self] in
            await self?.reviews.prepare(files, takes: self?.queue?.takes)
            guard !Task.isCancelled, let self else { return }
            self.preparingReviews = false
            self.recountReviews()
            self.setReviewFilter(status)
        }
    }

    func setReviewMode(_ enabled: Bool) {
        if enabled { startReview() } else { endReview() }
    }

    func endReview() {
        checkpointTask?.cancel()
        saveSession(ending: true)
        reviewTask?.cancel()
        quickReview.cancel()
        preparingReviews = false
        reviewing = false
        heldDecision = nil
        progress = ReviewProgress()
        reviewFilter = nil
        reviewed = 0
        refreshVisibleFiles()
        if noMoreMatches, let first = visibleFiles.first {
            pendingResume = (first, 0)
            activate(first)
        }
    }

    func setReviewSamples(_ enabled: Bool) {
        guard reviewing, reviewSamples != enabled else { return }
        objectWillChange.send()
        progress.samples = enabled
        quickReview.cancel()
        if enabled && !homePresented && workspace == .player && !reviewPassEnded && browser.preview == nil {
            quickReview.startSamples(self)
        }
        checkpointReview()
    }

    private func recountReviews() {
        guard reviewing else { reviewed = 0; return }
        progress.rebuild(queue?.files ?? [], store: reviews, takes: queue?.takes ?? [:])
        reviewed = totalVideoCount - reviewCount(.unreviewed)
    }

    func setReviewFilter(_ value: ReviewStatus?) {
        beginPass(value, skippedOnly: false)
    }

    func showSkipped() { beginPass(nil, skippedOnly: true) }

    private func beginPass(_ value: ReviewStatus?, skippedOnly: Bool) {
        quickReview.cancel()
        heldDecision = nil
        progress.beginPass(skippedOnly: skippedOnly)
        reviewFilter = value
        refreshVisibleFiles()
        guard queue != nil else { return }
        if visiblePosition == nil || noMoreMatches {
            if let first = visibleFiles.first { activate(first) }
            else { endSelection() }
        } else if workspace == .player && !homePresented && reviewSamples && browser.preview == nil {
            quickReview.startSamples(self)
        }
        checkpointReview()
    }

    private func endSelection() {
        quickReview.cancel()
        closePlayback()
        noMoreMatches = true
        if reviewing { progress.ended = true; checkpointReview() }
    }

    var canSkipReview: Bool {
        guard reviewing, !homePresented, !fileOperation, !preparingReviews, !browser.loading, browser.preview == nil,
              !reviewPassEnded, filterProgress == nil, openError == nil, let file = activeFile,
              !MediaQueue.isAudio(file), inReviewScope(file) else { return false }
        if cameraActive { return (phase == .ready && reviewSurfaceReady) || cameraFailure != nil || camera?.message != nil }
        return mediaReadyForFileAction
    }

    private var mediaReadyForFileAction: Bool {
        guard !showingPreviousPicture else { return false }
        if case .failed = phase { return !failureChoiceRequired }
        if phase == .cancelled { return !failureChoiceRequired }
        guard phase == .ready, let file = activeFile, MediaQueue.isAudio(file) || reviewSurfaceReady else { return false }
        if let direct = engine.hevc { return direct.image != nil }
        return (MediaQueue.isAudio(file) || displayReady) && player.currentItem?.status == .readyToPlay
    }
    var canRate: Bool {
        !showingPreviousPicture && canSkipReview && phase == .ready && reviews.storageError == nil &&
        (!cameraActive || (camera?.canRate == true && camera?.current == queue?.currentTake)) &&
        (visiblePosition != nil || activeFile == heldDecision)
    }

    func outputChanged(_ message: String) {
        quickReview.stop()
        camera?.pauseForOutputChange()
        engine.pauseForOutputChange()
        hint(message)
    }

    private func hint(_ text: String) {
        hintTask?.cancel()
        reviewHint = text
        hintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.reviewHint = nil
        }
    }

    private func checkedReviewTarget(skip: Bool = false) -> (URL, String, MediaSelection)? {
        guard skip ? canSkipReview : canRate, let file = activeFile else {
            if browser.preview != nil { hint("Return to the review folder to rate a video.") }
            else if reviews.storageError != nil { hint("Reviews are read-only.") }
            else if reviewPassEnded { hint("Select a group to continue reviewing.") }
            else if let file = activeFile, !inReviewScope(file) { hint("Select a matching video or clear the filters.") }
            else if phase != .ready || !displayReady || preparingReviews { hint("Wait for the video to be ready.") }
            else { hint("Select a video in this review.") }
            return nil
        }
        guard let selectedIdentity, (try? MediaSelection(file)) == selectedIdentity,
              let id = reviews.cachedID(for: file), reviews.liveID(for: file) == id else {
            hint("The file changed. Select it again before rating.")
            return nil
        }
        reviewHint = nil
        return (file, id, selectedIdentity)
    }

    private func advanceReview(after file: URL) {
        guard let queue else { return }
        let next = returnToPass?.file ?? visible.next(after: queue.index) { candidate in
            candidate != file && remainingInPass(candidate)
        }
        if let next { activate(next) }
        else { endSelection() }
    }

    func skipReview() {
        guard let (file, id, _) = checkedReviewTarget(skip: true) else { return }
        quickReview.cancel()
        progress.skipped.insert(id)
        progress.visited.insert(id)
        hint("Skipped · " + file.lastPathComponent)
        advanceReview(after: file)
        checkpointReview()
    }

    func rate(_ status: ReviewStatus) {
        guard let (file, id, identity) = checkedReviewTarget() else { return }
        _ = recordRating(status, file: file, id: id, identity: identity, visual: false)
    }

    func visualRate(_ status: ReviewStatus?, file: URL, expectedID id: String) -> Bool {
        guard reviewing, !preparingReviews, !fileOperation, !browser.loading, filterProgress == nil,
              browser.preview == nil, visibleFiles.contains(file), reviews.cachedID(for: file) == id,
              let identity = try? MediaSelection(file), reviews.liveID(for: file) == id else {
            hint("The file changed. Check the selection again.")
            return false
        }
        guard let status else {
            progress.skipped.insert(id)
            progress.visited.insert(id)
            checkpointReview()
            return true
        }
        return recordRating(status, file: file, id: id, identity: identity, visual: true)
    }

    private func recordRating(_ status: ReviewStatus, file: URL, id: String, identity: MediaSelection, visual: Bool) -> Bool {
        let old = reviews.status(for: file)
        let wasSkipped = progress.skipped.contains(id)
        if old == status && status == .unreviewed { return true }
        quickReview.stop()
        if old != status {
            guard reviews.setStatus(status, for: file, expectedID: id) else { return false }
            registerUndo(isReview: true, title: "Undo " + status.rawValue + " · " + file.lastPathComponent,
                         message: file.lastPathComponent + " · " + status.rawValue) { [session = queueID] playback in
                guard let target = playback.reviews.resolve(id, preferred: file, in: playback.queue?.files ?? []),
                      (try? MediaSelection(target)) == identity else { throw MediaMove.MoveError.changed }
                guard playback.reviews.setStatus(old, for: target, expectedID: id) else { throw CocoaError(.fileWriteUnknown) }
                if wasSkipped { playback.progress.skipped.insert(id) }
                playback.progress.visited.remove(id)
                playback.recountReviews()
                playback.refreshVisibleFiles()
                if !visual, session == playback.queueID, playback.visibleFiles.contains(target) {
                    playback.pendingResume = (target, 0)
                    playback.activate(target)
                }
                playback.checkpointReview()
            }
        }
        let count = progress.record(id, from: old, to: status)
        reviewed = totalVideoCount - reviewCount(.unreviewed)
        if count > 1 { refreshVisibleFiles() }
        else if let index = visual ? progress.indices[file] : queue?.index {
            visible.updateVideo(file, index: index, included: matchesFilters(file) && queue?.matches(file, query: searchTerm) == true)
        } else { refreshVisibleFiles() }
        if status == .unreviewed {
            progress.visited.remove(id)
            heldDecision = file
        } else {
            progress.visited.insert(id)
            if !visual {
                if UserDefaults.standard.bool(forKey: "reviewAdvance") { advanceReview(after: file) }
                else { heldDecision = file }
            }
        }
        checkpointReview()
        return true
    }

    func clearRatings() {
        guard reviews.clearRatings() else { return }
        resetReviewUndo()
        recountReviews()
        setReviewFilter(nil)
    }

    private func resetReviewUndo() {
        if undoHistory.last?.isReview == true { undoMessage = nil }
        undoHistory.removeAll { $0.isReview }
        canUndoTrash = !undoHistory.isEmpty
    }
}

extension Playback {
    var currentFilter: SmartFilter {
        var current = filter
        current.rating = reviewFilter
        return current
    }

    func cancelFilter() {
        filterTask?.cancel()
        filterTask = nil
        filterProgress = nil
    }

    func clearAllFilters() {
        cancelFilter()
        allowed = nil
        filter = SmartFilter()
        reviewFilter = nil
        clearSearch()
        setReviewFilter(nil)
    }

    func applyFilter(_ value: SmartFilter, resume: ReviewSession? = nil) {
        quickReview.cancel()
        cancelFilter()
        guard let files = queue?.files else { return }
        if value.isEmpty && resume == nil { clearAllFilters(); return }
        let takes = queue?.takes ?? [:]
        filterProgress = 0
        filterTask = Task { [weak self] in
            var criteria = value
            criteria.rating = nil
            let result = await criteria.select(from: files, takes: takes) { [weak self] fraction in
                if !Task.isCancelled { self?.filterProgress = fraction }
            }
            guard !Task.isCancelled, let self else { return }
            if value.rating != nil && (!self.reviewing || self.preparingReviews) {
                self.reviewTask?.cancel()
                await self.reviews.prepare(files, takes: takes)
                guard !Task.isCancelled else { return }
                self.preparingReviews = false
                self.reviewing = true
                self.recountReviews()
            }
            self.filter = criteria
            self.allowed = result
            self.filterProgress = nil
            self.filterTask = nil
            self.reviewFilter = value.rating
            self.refreshVisibleFiles()
            if let resume {
                self.restoreSelection(resume, files: files)
            } else { self.setReviewFilter(value.rating) }
        }
    }
}

extension Playback {
    private func beginOperation() {
        fileOperation = true
        quickReview.cancel()
        cancelFilter()
        retryTask?.cancel()
        cancelOpen()
        sortTask?.cancel()
        queueWatch = nil
        previewWatch = nil
        browser.loading = false
    }

    private func finishOperation() {
        fileOperation = false
        watchQueue()
        if browser.preview != nil { watchBrowser() }
    }

    private func requestRecordingMove(trash: Bool, folder: String) {
        guard canMoveSelection, let take = queue?.currentTake else { return }
        quickReview.stop()
        camera?.pause()
        if recordingMoves.pending != nil {
            checkPendingMove()
            return
        }
        prepareRecordingMove(take, trash: trash, folder: folder)
    }

    var hasPendingMove: Bool { recordingMoves.pending != nil }
    func checkPendingMove() {
        guard !fileOperation else { return }
        if let note = recordingMoves.pending {
            let alert = NSAlert()
            alert.messageText = "Check the interrupted move"
            alert.informativeText = "Check every path below before continuing. Nothing will be moved automatically.\n\n" + note
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "I Verified the Files")
            presentRecordingAlert(alert) { playback in
                playback.recordingMoves.acknowledge(note)
            }
        }
    }

    private func prepareRecordingMove(_ take: Take, trash: Bool, folder: String) {
        do {
            let request = try recordingMoves.prepare(take, trash: trash, archiveName: folder)
            let alert = NSAlert()
            alert.messageText = trash ? "Move recording to Trash?" : "Archive recording?"
            alert.informativeText = request.message
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: trash ? "Move to Trash" : "Archive")
            let session = queueID
            presentRecordingAlert(alert) { playback in
                guard playback.queueID == session else {
                    playback.openError = MediaMove.MoveError.changed.localizedDescription
                    return
                }
                playback.confirmRecordingMove(request)
            }
        } catch { openError = error.localizedDescription }
    }

    func confirmRecordingMove(_ request: RecordingMoves.Request) {
        guard canMoveSelection, let selection = queue, selection.currentTake == request.take else {
            openError = "This recording changed. Check the selection and try again."
            return
        }
        let resume = camera?.frame ?? 0
        beginOperation()
        cameraPlayer?.closeIntegrated()
        Task {
            do {
                let receipt = try await recordingMoves.perform(request)
                let title = request.trash ? "Undo Move to Trash" : "Undo Archive"
                registerUndo(title: title + " · " + selection.current.lastPathComponent,
                    message: "Moved 360° recording · " + String(request.take.members.count) + " files") { _ in }
                undoHistory[undoHistory.count - 1].recording = (receipt, queueID, selection.index)
                fileOperation = false
                removeMovedItem(selection)
            } catch {
                if TakeScan.stillCurrent(request.take) {
                    playRecording(request.take, resume: Double(resume) / frameRate)
                } else {
                    cameraFailure = "Recording changed. Check the original files and reopen the folder."
                }
                openError = error.localizedDescription
            }
            finishOperation()
        }
    }

    func importPreview(in window: NSWindow) {
        guard window.attachedSheet == nil, !fileOperation, !preparingReviews else { return }
        do {
            let session = queueID
            let selection = queue?.takes ?? [:]
            let plan = try reviews.previewImport(takes: selection)
            let alert = NSAlert()
            alert.messageText = "Import from VideoNest Preview?"
            alert.informativeText = plan.message
            alert.addButton(withTitle: plan.hasChanges ? "Cancel" : "OK")
            if plan.hasChanges { alert.addButton(withTitle: "Import") }
            // Keep Help available and scope the destination to this sheet.
            let marker = GuideSectionView()
            marker.anchor = "review-bring-in-older-videonest-preview-decisions"
            alert.window.contentView?.addSubview(marker)
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self, response == .alertSecondButtonReturn, plan.hasChanges else { return }
                // A new Open request may have replaced even an ordinary (no takes) queue.
                guard !self.fileOperation, !self.preparingReviews, self.queueID == session,
                      selection == (self.queue?.takes ?? [:]) else {
                    self.openError = MediaMove.MoveError.changed.localizedDescription
                    return
                }
                self.applyPreviewImport(plan)
            }
        } catch { openError = error.localizedDescription }
    }

    private func applyPreviewImport(_ plan: ReviewImport) {
        do {
            try reviews.applyImport(plan)
            refreshVisibleFiles()
            recountReviews()
            if reviewing, visiblePosition == nil {
                if let first = visibleFiles.first { activate(first) } else { endSelection() }
            } else if cameraActive, let file = activeFile {
                pendingResume = (file, Double(camera?.frame ?? 0) / frameRate)
                loadCurrent()
            }
            hint("Preview data imported")
        } catch { openError = error.localizedDescription }
    }
}

extension Playback {
    private struct CleanupUndo {
        let id = UUID()
        var moves: [MediaMove]
        let session: UUID
        let positions: [URL: Int]
    }

    func cleanDuplicates(_ plan: [DuplicateCleanup.Item], archiveFolder: String?,
                         progress: @escaping @MainActor (String) -> Void,
                         completion: @escaping @MainActor ([DuplicateCleanup.Result]) -> Void) {
        guard !fileOperation, !preparingReviews, !browser.loading, filterProgress == nil else {
            completion(plan.map { .init($0.file.url, "Another operation is in progress.", notProcessed: true) })
            return
        }
        beginOperation()
        cleanupTask = Task {
            let report = await DuplicateCleanup.perform(plan, archiveFolder: archiveFolder,
                isKept: { self.reviews.isKept($0) }, progress: progress)
            let moved = Set(report.results.filter(\.moved).map(\.url))
            if !report.moves.isEmpty {
                var positions = [URL: Int]()
                for (index, file) in (queue?.files ?? []).enumerated() where moved.contains(file) {
                    positions[file] = index
                }
                let title = archiveFolder == nil ? "Undo Move to Trash" : "Undo Archive"
                let count = report.moves.count
                registerUndo(title: title, message: "Moved \(count) \(count == 1 ? "video" : "videos")") { _ in }
                undoHistory[undoHistory.count - 1].cleanup = CleanupUndo(
                    moves: report.moves, session: queueID, positions: positions)
            }
            cleanupTask = nil
            finishCleanup(removing: moved)
            completion(report.results)
        }
    }

    func cancelDuplicateCleanup() { cleanupTask?.cancel() }

    private func undoCleanup(_ batch: CleanupUndo) {
        beginOperation()
        Task {
            let outcome = await DuplicateCleanup.restore(batch.moves)
            if outcome.remaining.isEmpty {
                discardUndo()
            } else {
                // Leave only failures on top of the stack. A retry must never
                // touch a new file at an already restored path.
                undoHistory[undoHistory.count - 1].cleanup?.moves = outcome.remaining
                undoMessage = nil
                undoFailed = true
                openError = "Could not restore \(outcome.remaining.count). Check the paths in Finder, then try Undo again.\n\n"
                    + outcome.errors.prefix(4).joined(separator: "\n")
            }
            var restored = [URL: Int]()
            if batch.session == queueID {
                // A failed row before a successful one still occupies no space
                // in an explicit queue. Account for gaps until the next retry.
                let returning = Set(outcome.restored.map(\.source))
                let present = Set(queue?.files ?? [])
                var missing = 0
                for (file, index) in batch.positions.sorted(by: { $0.value < $1.value }) {
                    if returning.contains(file) { restored[file] = index - missing }
                    else if !present.contains(file) { missing += 1 }
                }
            }
            duplicates.didRestore(outcome.restored, batch: batch.id)
            finishCleanup(removing: Set(outcome.restored.map(\.destination)), restoring: restored)
        }
    }

    // Explicit selections have no watcher. Update them too, without adding
    // recursive scan results that were never in this playback session.
    private func finishCleanup(removing removed: Set<URL>, restoring positions: [URL: Int] = [:]) {
        finishOperation()
        if sortTask != nil { scheduleSort() }
        guard !removed.isEmpty || !positions.isEmpty else { return }
        health.revalidate()
        let previous = queue
        let current = activeFile
        let remaining = (previous?.files ?? []).filter { !removed.contains($0) }
        var files = remaining
        if !positions.isEmpty {
            let retained = Set(remaining)
            var pending = remaining[...]
            files = []
            for (url, index) in positions.sorted(by: { $0.value < $1.value }) where !retained.contains(url) {
                let prefix = pending.prefix(max(0, index - files.count))
                files += prefix
                pending = pending.dropFirst(prefix.count)
                files.append(url)
            }
            files += pending
        }
        guard files != (previous?.files ?? []) else { return }
        if let current, removed.contains(current) { willRemoveCurrentItem?() }
        guard !files.isEmpty else {
            closePlayback()
            selectedIdentity = nil
            queue = nil
            noMoreMatches = !searchTerm.isEmpty
            if reviewing { progress.ended = true }
            if browser.preview == nil { browse(browser.root, direction: .refresh) }
            return
        }
        let retainedIndex = current.flatMap { files.firstIndex(of: $0) }
        let before = previous.map { $0.files.prefix($0.index).count { !removed.contains($0) } } ?? 0
        let index = retainedIndex ?? min(before, files.count - 1)
        queue = MediaQueue(files: files, index: index, takes: previous?.takes ?? [:])
        if retainedIndex == nil && (current != nil || !positions.isEmpty) {
            if let next = visiblePosition != nil ? queue?.current : neighbor(1) ?? neighbor(-1) {
                pendingResume = (next, 0)
                activate(next)
            } else { endSelection() }
        }
        if !positions.isEmpty {
            if sessionFolder != nil { scheduleSort() }
            if allowed != nil { applyFilter(currentFilter) }
        }
    }
}

extension Playback {
    var fileActionTarget: VideoFileTarget? {
        guard canMoveSelection, !cameraActive, !preparingReviews, !showsDuplicates,
              let file = activeFile, MediaQueue.videoExtensions.contains(file.pathExtension.lowercased()),
              let selectedIdentity, (try? MediaSelection(file)) == selectedIdentity else { return nil }
        return VideoFileTarget(url: file, selection: selectedIdentity, session: queueID)
    }

    func performFileAction(_ action: VideoFileAction, on target: VideoFileTarget) {
        do {
            guard fileActionTarget == target, let original = queue else { throw MediaMove.MoveError.changed }
            let destination = try action.destination(for: target.url)
            if action.renames && destination == target.url { return }
            let move = try MediaMove.relocate(target, to: destination, renaming: action.renames)
            let title = action.renames ? "Undo Rename" : "Undo Move"
            let location = action.renames ? destination.lastPathComponent : move.folder.lastPathComponent
            registerUndo(title: title + " · " + move.source.lastPathComponent,
                         message: "\(move.source.lastPathComponent) → \(location)") {
                [index = original.index, session = target.session] playback in
                try move.restore()
                playback.health.revalidate()
                guard session == playback.queueID else { return }
                // A recursive watcher can already have rediscovered the moved
                // video in its destination folder. Replace that row in place.
                if playback.queue?.files.contains(move.destination) == true {
                    playback.followFileAction(from: move.destination, to: move.source)
                } else {
                    playback.restore(move.source, at: index)
                }
            }
            health.revalidate()
            if action.renames {
                followFileAction(from: move.source, to: move.destination)
            } else {
                removeMovedItem(original)
            }
        } catch {
            openError = (action.renames ? "Could not rename the video. " : "Could not move the video. ") + error.localizedDescription
        }
    }

    private func followFileAction(from old: URL, to new: URL) {
        guard let snapshot = queue, let index = snapshot.files.firstIndex(of: old) else { return }
        let wasPlaying = activeFile == old
        var files = snapshot.files
        files[index] = new
        // A replaced source may have been indexed before Undo. A row is
        // identified by its path, so keep exactly one row for the restored path.
        if let duplicate = files.indices.first(where: { $0 != index && files[$0] == new }) {
            files.remove(at: duplicate)
        }
        let current = wasPlaying ? new : snapshot.current
        guard let position = files.firstIndex(of: current) else { return }
        if allowed?.remove(old) != nil { allowed?.insert(new) }
        if reviewing || reviews.cachedID(for: old) != nil {
            var ids = reviews.cachedIdentities
            ids[old] = nil
            ids[new] = reviews.liveID(for: new)
            reviews.updateIdentities(ids)
        }
        if heldDecision == old { heldDecision = new }
        queue = MediaQueue(files: files, index: position, takes: snapshot.takes)
        if wasPlaying {
            selectedIdentity = try? MediaSelection(new)
            browser.updateSelection(in: sessionFolder, file: new)
            engine.followRename(to: new)
        }
        watchQueue()
        if sessionFolder != nil || sortTask != nil { scheduleSort() }
        checkpointReview()
    }
}

// Home is a presentation of Player. Showing it doesn't close the current media,
// replace the queue, or change which review the user has in progress.
extension Playback {
    enum HomeIntent { case review, resume, quickEdit, duplicates }

    var isHome: Bool {
        homePresented || (phase == .empty && browser.root == nil && queue == nil)
    }

    var canPresentHome: Bool {
        workspace == .player && !isHome && !fileOperation && !showsDuplicates && !showsHealth &&
            !showsLibrary && !showsExportQueue && !showsSceneShelf && !browser.loading &&
            !preparingReviews && filterProgress == nil && openError == nil &&
            phase != .loading && phase != .converting
    }

    func presentHome() {
        guard canPresentHome else { return }
        cancelOpen()
        quickReview.stop()
        if !isPaused { togglePlaying() }
        checkpointTask?.cancel()
        saveSession()
        homePresented = true
    }

    func dismissHome() {
        guard homePresented, workspace == .player, !showsDuplicates, !fileOperation else { return }
        cancelHomeOpen()
        homePresented = false
    }

    private func cancelOpen() {
        openTask?.cancel()
        openTask = nil
        if openingFromHome { openingFromHome = false }
    }

    func cancelHomeOpen() {
        if openingFromHome { cancelOpen() }
    }

    var homeReview: (folder: URL, file: URL, reviewed: Int, total: Int, finished: Bool, identity: String?)? {
        if reviewing, let folder = sessionFolder, let file = queue?.current, !preparingReviews {
            return (folder, file, reviewed, totalVideoCount, reviewPassEnded, reviews.cachedID(for: file))
        }
        guard let session = reviews.lastHomeReview, let folder = session.reviewFolder,
              let done = session.ratedVideos, let total = session.totalVideos,
              total > 0, (0...total).contains(done) else { return nil }
        return (folder, session.file, done, total, session.finished == true, session.fileIdentity)
    }

    /// Keep the full folder's sort order, independent of temporary search filters.
    var homeKeptVideos: [URL] {
        guard reviewing, !preparingReviews else { return [] }
        return queue?.files.filter {
            !MediaQueue.isCamera($0) && !MediaQueue.isAudio($0) && reviews.status(for: $0) == .keep
        } ?? []
    }

    var homeKeptCameraCount: Int {
        guard reviewing, !preparingReviews else { return 0 }
        return queue?.takes.keys.count { reviews.status(for: $0) == .keep } ?? 0
    }

    func openFromHome(_ url: URL, action: HomeIntent) {
        guard workspace == .player, isHome, !fileOperation, !showsDuplicates,
              !showsHealth, !showsSceneShelf, url.isFileURL else { return }
        cancelHomeOpen()
        let source = url.standardizedFileURL
        switch action {
        case .quickEdit:
            guard canStartProject, EditMedia.accepts(source) else {
                openError = "Quick Edit needs a supported video. Open this file in Watch to check playback."
                return
            }
            // No intermediate player open: avoid autoplay and two competing decoders.
            let editor = ClipEditor()
            installEditor(editor)
            editor.load(source, at: 0)
        case .review:
            let folder = URL(fileURLWithPath: source.path, isDirectory: true)
            open([folder], expandSingle: true, picked: nil, request: .start(nil, FolderOptions.current.recursive))
        case .resume:
            let folder = URL(fileURLWithPath: source.path, isDirectory: true)
            if reviewing, folder == sessionFolder, queue != nil {
                dismissHome()
                if browser.preview != nil { showPlayingFolder() }
                return
            }
            guard UserDefaults.standard.bool(forKey: "resumeFolder"),
                  var saved = reviews.session(for: folder), saved.scope != nil else {
                openError = "The saved review is unavailable. Reconnect the drive or choose a review folder."
                return
            }
            saved.reviewEnabled = true
            open([folder], expandSingle: true, picked: nil, request: .resume(saved))
        case .duplicates:
            prepareDuplicateFolder(URL(fileURLWithPath: source.path, isDirectory: true))
        }
    }

    // Only list this level. The existing Duplicate Review setup owns the
    // Include Subfolders choice and explicitly starts the scan.
    private func prepareDuplicateFolder(_ folder: URL) {
        guard duplicates.work == nil, !duplicates.moving else {
            openError = "Wait for the current duplicate scan to finish."
            return
        }
        var options = FolderOptions.current
        options.recursive = false
        let scope = options
        let order = fileSort
        cancelOpen()
        openingFromHome = true
        openTask = Task {
            defer { if !Task.isCancelled { openingFromHome = false } }
            do {
                try Task.checkCancellation()
                let work = Task.detached(priority: .userInitiated) {
                    try FolderListing.read(folder, options: scope, order: order)
                }
                let listing = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                try Task.checkCancellation()
                guard workspace == .player, isHome, !fileOperation else { return }
                homeDuplicateFolder = listing
                duplicates.page = .setup
                showsDuplicates = true
            } catch {
                if !Task.isCancelled { openError = error.localizedDescription }
            }
        }
    }
}

// Player contextual help
extension Playback {
    // A window sheet leaves Help available. Keep the marker and confirmation
    // scoped to this request, and let the mover revalidate the original snapshot.
    private func presentRecordingAlert(_ alert: NSAlert, confirm: @escaping @MainActor (Playback) -> Void) {
        guard let window = recordingMoveWindow, window.attachedSheet == nil else { return }
        let marker = GuideSectionView()
        marker.anchor = "library-archive-a-video-or-move-it-to-trash"
        alert.window.contentView?.addSubview(marker)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn, !self.fileOperation else { return }
            confirm(self)
        }
    }

    @MainActor var presentedHelpAnchor: String? {
        if fileActionPanel?.isVisible == true { return "library-locate-rename-or-move-a-file" }
        // A sheet can cover a different workspace, including Home.
        if let setup = projectSetup ?? clipEditor?.projectSetup {
            if setup.compatibility != nil { return "media-resolve-a-mixed-selection" }
            switch setup.mode {
            case .automatic: return "media-create-a-studio-project"
            case .preset: return "media-choose-a-preset-for-a-delivery-format"
            case .custom: return "media-design-a-custom-timeline"
            }
        }
        if showsExportQueue { return "queue-monitor-a-batch" }
        if showsSceneShelf { return "review-assemble-a-scene-collection" }
        if keptProposal != nil { return "review-start-a-project-from-whole-takes" }
        if showsInspector { return "health-check-the-format-first" }
        if showsLibrary { return "library-index-more-than-one-folder" }
        if showsHealth {
            if health.isRepairing || !health.saved.isEmpty || !health.failures.isEmpty {
                return "health-repair-several-recordings"
            }
            return "health-run-a-health-check"
        }
        if showsDuplicates {
            switch duplicates.page {
            case .setup: return "duplicates-scan-a-folder-for-duplicates"
            case .groups:
                return duplicates.groups.isEmpty ? "duplicates-scan-a-folder-for-duplicates" : "duplicates-compare-two-copies"
            case .confirm, .report: return "duplicates-choose-copies-in-bulk-and-review-every-move"
            }
        }

        return nil
    }

    @MainActor var playerHelpAnchor: String {
        switch workspace {
        case .visual: return "review-compare-shots-in-visual-review"
        case .cleanup: return "review-clean-up-remove-later-files"
        case .studio: return "panorama-animate-a-camera-move-in-360-studio"
        case .editor:
            return clipEditor?.quickHelpAnchor ?? "quick"
        case .player:
            if reviewPassEnded { return "review-what-happens-when-i-finish-reviewing-a-folder" }
            if case .failed = phase {
                return cameraActive ? "panorama-open-a-complete-recording" : "health-run-a-health-check"
            }
            if reviewing {
                if externalReview && needsDisplayReceipt {
                    return "troubleshooting-the-second-display-is-blank-or-review-actions-are-unavailable"
                }
                return "review-rate-a-folder"
            }
            if cameraActive {
                if camera?.tour != nil { return "panorama-sample-a-long-recording-and-bookmark-a-view" }
                return "panorama-look-around-and-compare-directions"
            }
            if quickReview.isRunning { return "player-play-skim-and-compare-takes" }
            if repairSummary != nil { return "health-save-one-recovered-video" }
            if undoFailed { return "library-archive-a-video-or-move-it-to-trash" }
            if !filter.isEmpty || filterProgress != nil { return "library-save-a-reusable-search" }
            if browser.preview != nil || !sidebarQuery.isEmpty { return "library-browse-folders-and-retrace-your-steps" }
            return "player"
        }
    }
}
