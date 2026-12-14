// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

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
        case .compatibilityDisabled: "This file did not play directly. In Settings, turn on Allow Compatibility Playback, then reopen the file to try again."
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
    }

    let quickReview = QuickReview()
    @Published var showsDuplicates = false
    let engine = PlaybackCoordinator()
    private var engineChanges: AnyCancellable?
    var player: AVPlayer { engine.player }
    var audioTracks: AudioTrackSelection { engine.audioTracks }
    var subtitles: SubtitlePlayback { engine.subtitles }
    var phase: Phase { engine.phase }
    var preparing: Bool { engine.preparing }
    var mediaInfo: MediaInfo? { engine.mediaInfo }
    var itemSource: ItemSource? { engine.itemSource }

    @Published private(set) var queue: MediaQueue? {
        didSet {
            if oldValue?.revision != queue?.revision { refreshVisibleFiles() }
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
    @Published private(set) var filter = SmartFilter()
    @Published private(set) var filterProgress: Double?
    private var filterTask: Task<Void, Never>?
    private var allowed: Set<URL>?
    let reviews = ReviewStore()
    @Published private(set) var reviewing = false
    @Published private(set) var reviewFilter: ReviewStatus?
    @Published private(set) var reviewed = 0
    @Published private(set) var preparingReviews = false
    private var reviewTask: Task<Void, Never>?
    private var pendingResume: (file: URL, seconds: Double)?
    private var sessionFolder: URL?
    private var countedRevision: UUID?
    private var visible = VisibleMedia(files: [], query: "")
    var visibleFiles: [URL] { visible.files }
    var visibleVideoCount: Int { visible.videoCount }
    var visibleAudioCount: Int { visibleFiles.count - visibleVideoCount }
    var totalVideoCount: Int { visible.totalVideoCount }
    var visiblePosition: Int? { queue.flatMap { visible.position(of: $0.index) } }
    var activeFile: URL? { noMoreMatches ? nil : queue?.current }

    func refreshVisibleFiles() {
        let total = countedRevision == queue?.revision ? visible.totalVideoCount : nil
        visible = VisibleMedia(files: queue?.files ?? [], query: searchTerm, knownTotal: total,
                               includes: reviewFilter == nil && allowed == nil ? nil : { self.matchesFilters($0) })
        if countedRevision != queue?.revision { recountReviews() }
        countedRevision = queue?.revision
    }

    func matchesFilters(_ url: URL) -> Bool {
        if let allowed, !allowed.contains(url) { return false }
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

    var canTrash: Bool { filterProgress == nil && visiblePosition != nil && activeFile != nil && openError == nil }
    var canArchive: Bool { canTrash && activeFile.map { !MediaQueue.isAudio($0) } == true }

    private var queueID = UUID()
    private var selectedIdentity: MediaSelection?
    private var undoHistory: [UndoOperation] = []
    private var messageTask: Task<Void, Never>?
    private var sortTask: Task<Void, Never>?
    var undoTitle: String { undoHistory.last?.title ?? "Undo" }
    private var openTask: Task<Void, Never>?
    init() {
        engineChanges = engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        engine.shouldAutoplay = { [weak self] in self?.quickReview.isRunning == false }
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

    func open(_ urls: [URL], expandSingle: Bool = true) {
        quickReview.cancel()
        openTask?.cancel()
        openTask = Task {
            do {
                saveSession()
                let root = expandSingle && urls.count == 1 ? urls[0].standardizedFileURL : nil
                let folder = root.flatMap { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
                let session = UserDefaults.standard.bool(forKey: "resumeFolder") && root?.hasDirectoryPath == true
                    ? folder.flatMap { reviews.session(for: $0) } : nil
                let order = session.flatMap { MediaQueue.SortOrder(rawValue: $0.sort) } ?? fileSort
                let work = Task.detached(priority: .userInitiated) { try MediaQueue.open(urls, order: order, expandSingle: expandSingle) }
                let selection = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                try Task.checkCancellation()
                reviewTask?.cancel()
                preparingReviews = false
                if let enabled = session?.reviewEnabled { reviewing = enabled }
                if reviewing || session != nil {
                    await reviews.prepare(selection.files)
                    try Task.checkCancellation()
                }
                cancelFilter()
                filter = SmartFilter()
                allowed = nil
                sessionFolder = folder
                pendingResume = nil
                sortTask?.cancel()
                queueID = UUID()
                noMoreMatches = false
                reviewFilter = reviewing ? session?.reviewFilter : nil
                fileQuery = session?.search ?? ""
                if session != nil { fileSort = order }
                queue = selection
                if order != fileSort { scheduleSort() }
                if let session {
                    UserDefaults.standard.set(session.sidebarVisible, forKey: "sidebarPinned")
                    if let data = session.smartFilters, let saved = try? JSONDecoder().decode(SmartFilter.self, from: data), !saved.isEmpty {
                        endSelection()
                        applyFilter(saved, resume: session)
                    } else if let file = reviews.restoredFile(session, in: selection.files), visibleFiles.contains(file) {
                        pendingResume = (file, session.position)
                        activate(file)
                    } else if let file = visibleFiles.first {
                        pendingResume = (file, 0)
                        activate(file)
                    } else { endSelection() }
                } else { loadCurrent() }
            } catch {
                guard !Task.isCancelled else { return }
                openError = error.localizedDescription
            }
        }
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
        guard fileSort != order, queue != nil else { return }
        fileSort = order
        scheduleSort()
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
        quickReview.cancel()
        guard activeFile != url, visibleFiles.contains(url) else { return }
        activate(url)
    }

    private func activate(_ url: URL) {
        guard var selection = queue, let index = selection.files.firstIndex(of: url),
              selection.move(index - selection.index) else { return }
        noMoreMatches = false
        queue = selection
        loadCurrent()
    }

    func cancelPreparation() {
        quickReview.cancel()
        engine.cancelPreparation()
    }

    func retryPreparation() { loadCurrent() }
    func togglePlaying() { quickReview.cancel(); engine.togglePlaying() }
    func skip(_ seconds: Double) { quickReview.cancel(); engine.skip(seconds) }
    func canStepFrame(_ offset: Int) -> Bool { engine.canStepFrame(offset) }
    func stepFrame(_ offset: Int, whileHeld: (() -> Bool)? = nil) {
        quickReview.cancel()
        engine.stepFrame(offset, whileHeld: whileHeld)
    }
    func captureFrame() async -> CIImage? { await engine.captureFrame() }

    private func loadCurrent() {
        quickReview.cancel()
        guard let url = activeFile else { engine.close(); return }
        selectedIdentity = try? MediaSelection(url)
        let resume = pendingResume?.file == url ? pendingResume?.seconds : nil
        pendingResume = nil
        engine.open(url, resume: resume)
    }

    func archiveCurrent() {
        guard canArchive else { return }
        let defaults = UserDefaults.standard
        let folder = defaults.string(forKey: PlayerPreferences.archiveFolder) ?? PlayerPreferences.defaultArchiveFolder
        moveCurrent { file, expected in
            try MediaArchive.move(file, toFolderNamed: folder,
                                  includeSubtitles: defaults.bool(forKey: "archiveSubtitles"), expected: expected)
        }
    }

    func trashCurrent() {
        moveCurrent { try MediaMove.trash($0, expected: $1) }
    }

    private func moveCurrent(using perform: (URL, MediaSelection) throws -> MediaMove) {
        guard canTrash, var selection = queue else { return }
        do {
            guard let selectedIdentity else { throw MediaMove.MoveError.changed }
            let move = try perform(selection.current, selectedIdentity)
            let destination = move.isTrash ? "Trash" : move.folder.lastPathComponent
            registerUndo(title: move.isTrash ? "Undo Move to Trash" : "Undo Archive",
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
        openTask?.cancel()
        let next = neighbor(1) ?? neighbor(-1)
        let hasFiles = selection.removeCurrent()
        if let next, hasFiles, let index = selection.files.firstIndex(of: next) {
            _ = selection.move(index - selection.index)
            queue = selection
            loadCurrent()
        } else {
            quickReview.cancel()
            engine.close()
            queue = hasFiles ? selection : nil
            noMoreMatches = hasFiles || !searchTerm.isEmpty
        }
        if sortTask != nil { scheduleSort() }
    }

    private func restore(_ url: URL, at index: Int) {
        let matches = MediaQueue.matches(url, query: searchTerm) && matchesFilters(url)
        if var selection = queue {
            selection.restore(url, at: index, select: matches)
            queue = selection
        } else {
            queue = MediaQueue(files: [url], index: 0)
        }
        if matches {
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
        guard let operation = undoHistory.last else { return }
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
        saveSession()
        cancelFilter()
        allowed = nil
        filter = SmartFilter()
        sessionFolder = nil
        reviewTask?.cancel()
        preparingReviews = false
        pendingResume = nil
        queueID = UUID()
        noMoreMatches = false
        sortTask?.cancel()
        openTask?.cancel()
        quickReview.cancel()
        engine.close()
        queue = nil
        openError = nil
    }

    func shutdown() async {
        close()
        reviews.flush()
        await engine.shutdown()
    }
}

extension Playback {
    func saveSession() {
        guard UserDefaults.standard.bool(forKey: "resumeFolder"), let folder = sessionFolder,
              let file = activeFile, phase == .ready else { return }
        let seconds = player.currentTime().seconds
        reviews.save(ReviewSession(file: file, position: seconds.isFinite ? seconds : 0, sort: fileSort.rawValue,
                                   search: fileQuery, reviewFilter: reviewFilter, smartFilters: try? JSONEncoder().encode(currentFilter),
                                   sidebarVisible: UserDefaults.standard.bool(forKey: "sidebarPinned"), reviewEnabled: reviewing), for: folder)
    }

    func setReviewMode(_ enabled: Bool) {
        reviewTask?.cancel()
        reviewing = enabled
        preparingReviews = false
        setReviewFilter(nil)
        guard enabled, let files = queue?.files else { return }
        preparingReviews = true
        reviewTask = Task { [weak self] in
            await self?.reviews.prepare(files)
            guard !Task.isCancelled, let self else { return }
            self.preparingReviews = false
            self.recountReviews()
            self.refreshVisibleFiles()
        }
    }

    private func recountReviews() {
        reviewed = reviewing ? queue?.files.count { !MediaQueue.isAudio($0) && reviews.status(for: $0) != .unreviewed } ?? 0 : 0
    }

    func setReviewFilter(_ value: ReviewStatus?) {
        quickReview.cancel()
        reviewFilter = value
        refreshVisibleFiles()
        if queue != nil, visiblePosition == nil || noMoreMatches {
            if let first = visibleFiles.first { activate(first) }
            else { endSelection() }
        }
    }

    private func endSelection() {
        quickReview.cancel()
        engine.close()
        noMoreMatches = true
    }

    func rate(_ status: ReviewStatus) {
        guard reviewing, !preparingReviews, canArchive, let file = activeFile,
              let id = try? MediaSelection(file), id == selectedIdentity else { return }
        let old = reviews.status(for: file)
        guard old != status else { return }
        guard reviews.setStatus(status, for: file) else { return }
        registerUndo(isReview: true, title: "Undo Review", message: "\(file.lastPathComponent) · \(status.rawValue)") {
            [session = queueID] playback in
            guard try MediaSelection(file) == id else { throw MediaMove.MoveError.changed }
            guard playback.reviews.setStatus(old, for: file) else { throw CocoaError(.fileWriteUnknown) }
            playback.recountReviews()
            playback.refreshVisibleFiles()
            if session == playback.queueID, playback.visibleFiles.contains(file) { playback.activate(file) }
        }
        recountReviews()
        if reviewFilter != nil { refreshVisibleFiles() }
        if visiblePosition == nil || UserDefaults.standard.bool(forKey: "reviewAdvance") {
            if let next = neighbor(1) { activate(next) }
            else if visiblePosition == nil {
                if let first = visibleFiles.first { activate(first) } else { endSelection() }
            }
        }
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
        filterProgress = 0
        filterTask = Task { [weak self] in
            var criteria = value
            criteria.rating = nil
            let result = await criteria.select(from: files) { [weak self] fraction in
                if !Task.isCancelled { self?.filterProgress = fraction }
            }
            guard !Task.isCancelled, let self else { return }
            if value.rating != nil && (!self.reviewing || self.preparingReviews) {
                self.reviewTask?.cancel()
                await self.reviews.prepare(files)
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
                let restored = self.reviews.restoredFile(resume, in: files)
                if let file = restored.flatMap({ self.visibleFiles.contains($0) ? $0 : nil }) ?? self.visibleFiles.first {
                    self.pendingResume = (file, file == restored ? resume.position : 0)
                    self.activate(file)
                } else { self.endSelection() }
            } else { self.setReviewFilter(value.rating) }
        }
    }
}
