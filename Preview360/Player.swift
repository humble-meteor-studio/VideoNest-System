// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

struct MoveIntent: Identifiable {
  let id = UUID()
  let take: Take
  let trash: Bool
}
struct Notice: Identifiable {
  let id = UUID()
  let text: String
  var note: String? = nil
}

@MainActor final class Player: ObservableObject {
  @Published var direction = Direction()
  @Published private(set) var mode: ViewMode = .single
  @Published private(set) var tour: TourStyle?
  @Published private(set) var sampleNumber = 0
  private(set) var sampleTotal = 0
  private let resumeStore: ResumeStore
  private let viewStore: ViewStore
  @Published private(set) var rememberView = false
  @Published private(set) var lockDirection = false
  @Published private(set) var bookmarks = [ViewBookmark]()
  @Published private(set) var bookmarkFeedback: String?
  private var feedbackTask: Task<Void, Never>?
  private var viewOwner: Take?
  private var viewChanged = false
  private var lastSaved: (String, Int)?
  private var resumeError = false
  @Published private(set) var resumePoint: (take: Take, frame: Int)?
  @Published private(set) var image: Surfaces?
  @Published private(set) var message: String?
  @Published private(set) var name = ""
  @Published private(set) var playing = false
  @Published private(set) var loading = false
  @Published var controls = true
  var movie: Movie?
  private(set) var audio: AudioClock?
  private(set) var proxy: ScrubProxy?
  private var proxyTask: Task<Void, Never>?
  @Published private(set) var audioUnavailable = false
  @Published var muted = false { didSet { audio?.muted = muted } }
  let gpu: Renderer
  weak var window: NSWindow?
  weak var canvas: Canvas?
  var task: Task<Void, Never>?
  private var hideTask: Task<Void, Never>?
  private var hover = false
  @Published private(set) var takes: [Take] = []
  @Published var sidebar = false
  @Published var inspecting = false
  @Published var reviewing = false {
    didSet {
      guard oldValue != reviewing else { return }
      if reviewing {
        sidebar = true
        resumePoint = nil
      } else {
        stopSamples()
        saveReview(leaving: true)
        if let folder { resumePoint = resumeStore.match(folder: folder, takes: takes) }
      }
      activate()
    }
  }
  @Published private(set) var busy = false
  @Published private(set) var canUndo = false
  @Published var confirmation: MoveIntent?
  @Published var notice: Notice?
  let ratings: Ratings
  let keys: ReviewKeys
  @Published private(set) var trashAvailable = false
  private let mover: GroupMover
  private let journal: MoveJournal?
  private var history = [MoveReceipt]()
  private var folder: URL?
  private var generation = UUID()
  private var watcher: TakeWatch?
  private var libraryTask: Task<Void, Never>?
  var current: Take? { takes.indices.contains(selection) ? takes[selection] : nil }
  @Published private var selection = 0
  @Published private var pending: Int?
  private var scrubWasPlaying: Bool?
  private var fetchingScrubFrame = false
  var total: Int { movie?.count ?? 1 }
  var index: Int { image?.pair.index ?? 0 }
  var position: Int { pending ?? index }

  init(
    gpu: Renderer, ratings: Ratings? = nil, keys: ReviewKeys = .current,
    journal: MoveJournal? = nil, resumeStore: ResumeStore? = nil, viewStore: ViewStore? = nil
  ) {
    self.gpu = gpu
    self.resumeStore = resumeStore ?? ResumeStore()
    self.viewStore = viewStore ?? ViewStore(directory: journal?.directory)
    rememberView = (try? self.viewStore.remember()) ?? false
    self.ratings = ratings ?? Ratings()
    self.keys = keys
    self.journal = journal
    mover = GroupMover(journal: journal)
    if let note = journal?.pending() {
      notice = Notice(
        text:
          "A previous move may have been interrupted. Check both locations for each file before continuing. No file has been moved automatically.\n\n"
          + note, note: note)
    }
  }
  func acknowledgeNotice(_ value: Notice) {
    if let note = value.note { journal?.acknowledge(note) }
    notice = nil
  }
  func activate() {
    hideTask?.cancel()
    if !controls { controls = true }
    guard !hover, scrubWasPlaying == nil, image != nil else { return }
    hideTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      self?.controls = false
    }
  }
  func hovering(_ inside: Bool) {
    hover = inside
    activate()
  }
  private var pose: ViewPose { ViewPose(direction, mode: mode) }
  private func restore(_ view: ViewPose) {
    direction = view.direction
    mode = view.mode
    canvas?.needsDisplay = true
    activate()
  }
  private func viewError() {
    if notice == nil {
      notice = Notice(
        text: "Could not read or save views. Check the preview’s Application Support folder.")
    }
  }
  func toggleRememberView() {
    guard !lockDirection else { return }
    do {
      try viewStore.setRemember(!rememberView)
      rememberView.toggle()
      viewChanged = rememberView && tour == nil
    } catch { viewError() }
  }
  func toggleLockDirection() {
    if !lockDirection { saveView() }
    lockDirection.toggle()
    viewChanged = false
  }

  private func loadViews(_ take: Take, restorePose: Bool = true) {
    guard take.issue == nil, movie?.masterURL == take.master, total == take.count,
      takes.lazy.filter({ $0.fingerprint == take.fingerprint }).prefix(2).count == 1
    else { return }
    do {
      let entry = try viewStore.load(take)
      viewOwner = take
      bookmarks = entry.bookmarks
      if restorePose && rememberView && !lockDirection, let saved = entry.pose { restore(saved) }
    } catch { viewError() }
  }
  // Selection may already point at the next row. Save only against the verified
  // pair we actually opened, never the incoming row, a tour or a locked preview.
  private func saveView() {
    guard rememberView, !lockDirection, viewChanged, let viewOwner else { return }
    do {
      try viewStore.update(viewOwner) { $0.pose = pose }
      viewChanged = false
    } catch { viewError() }
  }
  private var currentOwner: Take? {
    guard !busy, !loading, !inspecting, confirmation == nil, notice == nil, let current,
      current.issue == nil, current.playable, current.master == movie?.masterURL,
      current.fingerprint == viewOwner?.fingerprint
    else { return nil }
    return viewOwner
  }
  var canBookmark: Bool {
    currentOwner != nil && image?.isProxy == false && pending == nil && scrubWasPlaying == nil
  }
  private func reportBookmark(_ text: String) {
    feedbackTask?.cancel()
    bookmarkFeedback = text
    feedbackTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
      self?.bookmarkFeedback = nil
    }
    activate()
  }
  func addBookmark() {
    guard canBookmark, let take = currentOwner else { return }
    let mark = ViewBookmark(id: UUID(), frame: index, view: pose)
    do {
      bookmarks = try viewStore.update(take) { entry in
        if entry.bookmarks.contains(where: { $0.frame == mark.frame && $0.view == mark.view }) {
          return
        }
        let i = entry.bookmarks.firstIndex { $0.frame > mark.frame } ?? entry.bookmarks.endIndex
        entry.bookmarks.insert(mark, at: i)
      }.bookmarks
      reportBookmark(bookmarks.contains(mark) ? "Bookmark added" : "Already bookmarked")
    } catch { viewError() }
  }
  func jump(to mark: ViewBookmark) {
    guard currentOwner != nil, bookmarks.contains(mark) else { return }
    seek(mark.frame, resume: false)
    restore(mark.view)
    viewChanged = true
  }
  func removeBookmark(_ mark: ViewBookmark) {
    guard let take = currentOwner, bookmarks.contains(mark) else { return }
    do {
      bookmarks = try viewStore.update(take) { entry in
        entry.bookmarks.removeAll { $0 == mark }
      }.bookmarks
      reportBookmark("Bookmark removed")
    } catch { viewError() }
  }

  func setMode(_ next: ViewMode) {
    guard movie != nil else { return }
    stopSamples()
    mode = next
    if mode == .panorama || mode == .planet { direction.pitch = 0 }
    viewChanged = true
    canvas?.needsDisplay = true
    activate()
  }

  /// Pick an exact direction from the current frame without a second seek.
  func focus(x: Double, y: Double, aspect: Double) {
    guard let target = mode.focus(x: x, y: y, aspect: aspect, direction: direction), movie != nil
    else { return }
    pause()
    direction = target
    setMode(.single)
  }

  func stopSamples() {
    if tour != nil {
      pause()
      activate()
    }
  }

  func playSamples(_ style: TourStyle) {
    guard let movie, !busy, confirmation == nil, !inspecting, notice == nil else { return }
    let clips = SamplePlan(count: movie.count, style: style).clips
    guard !clips.isEmpty else { return }
    saveView()
    viewChanged = false
    pause()
    mode = .single
    tour = style
    sampleTotal = clips.count
    sampleNumber = 1
    playing = true
    activate()
    task = Task {
      do {
        var i = 0
        while i < clips.count {
          try Task.checkCancellation()
          let clip = clips[i]
          var limit = i + 1
          // Keep the audio timeline continuous when short samples touch.
          while limit < clips.count && clips[limit - 1].end == clips[limit].start { limit += 1 }
          sampleNumber = i + 1
          pending = clip.start
          try await showTarget(movie, at: clip.start, resume: true, sample: clip)
          try await play(movie, from: clip.start, samples: clips[i..<limit])
          i = limit
        }
        try Task.checkCancellation()
        tour = nil
        playing = false
        saveReview()
        activate()
      } catch { if !Task.isCancelled { fail(error) } }
    }
  }

  // Never write a scrub preview, a stale image during selection, or a filename.
  private func saveReview(leaving: Bool = false) {
    guard reviewing || leaving, scrubWasPlaying == nil, let folder, let take = current,
      take.playable, take.issue == nil,
      let movie, movie.masterURL == take.master, let image, !image.isProxy
    else { return }
    let frame = image.pair.index
    if lastSaved?.0 == take.fingerprint && lastSaved?.1 == frame { return }
    do {
      try resumeStore.save(folder: folder, take: take, frame: frame)
      lastSaved = (take.fingerprint, frame)
    } catch { reportResumeError() }
  }
  private func reportResumeError() {
    if !resumeError && notice == nil {
      notice = Notice(
        text: "Could not save your review position. Check local Application Support storage.")
    }
    resumeError = true
  }
  func resumeReview() {
    guard !busy, confirmation == nil, let folder,
      let saved = resumeStore.match(folder: folder, takes: takes),
      let slot = takes.firstIndex(of: saved.take)
    else { return }
    selection = slot
    reviewing = true
    loadCurrent(at: saved.frame)
  }
  func forgetPosition() {
    guard let folder else { return }
    do {
      try resumeStore.clear(folder: folder)
      resumePoint = nil
      lastSaved = nil
    } catch { reportResumeError() }
  }
  func previousRated() {
    guard reviewing, selection > 0 else { return }
    if let previous = takes.prefix(selection).last(where: { ratings.rating($0) != nil }) {
      select(previous)
    }
  }
  func reset() {
    stopSamples()
    direction = Direction()
    viewChanged = true
    activate()
  }
  func zoom(_ factor: Double) {
    stopSamples()
    if mode == .panorama { setMode(.single) }
    canvas?.interact()
    direction.zoom(factor)
    viewChanged = true
    activate()
  }
  func rotate(_ dx: Double, _ dy: Double) {
    stopSamples()
    canvas?.interact()
    direction.rotate(dx, mode == .panorama || mode == .planet ? 0 : dy)
    viewChanged = true
    activate()
  }
  func fullscreen() {
    window?.toggleFullScreen(nil)
    activate()
  }
  func choose() {
    guard !busy, confirmation == nil, let window else { return }
    let panel = NSOpenPanel()
    panel.title = "Open an Insta360 recording or folder"
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    if let fileType = UTType(filenameExtension: "insv") { panel.allowedContentTypes = [fileType] }
    panel.beginSheetModal(for: window) { [weak self] response in
      if response == .OK, let url = panel.url { self?.open(url) }
    }
  }
  func open(_ url: URL) {
    guard !busy, confirmation == nil, url.isFileURL else { return }
    reviewing = false
    resumePoint = nil
    lastSaved = nil
    let path = url.standardizedFileURL
    let isFolder = (try? path.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    let root = isFolder ? path : path.deletingLastPathComponent()
    watcher = nil
    if folder != root {
      history.removeAll()
      canUndo = false
    }
    folder = root
    trashAvailable = false
    releaseRecording()
    inspecting = false
    hover = false
    takes = []
    selection = 0
    loading = true
    message = nil
    name = ""
    activate()
    let session = UUID()
    generation = session
    libraryTask?.cancel()
    libraryTask = Task { [weak self] in
      guard let self else { return }
      await refresh(root, preferred: isFolder ? nil : path, initial: true)
      guard !Task.isCancelled, generation == session else { return }
      observe(root)
    }
  }

  private func observe(_ root: URL) {
    watcher = TakeWatch(root) { [weak self] in
      await self?.refresh(root)
    }
  }

  private func refresh(_ root: URL, preferred: URL? = nil, initial: Bool = false) async {
    guard !busy, folder == root else { return }
    let session = generation
    do {
      let list = try await TakeScan.scan(root, reusing: takes)
      guard !Task.isCancelled, generation == session, !busy else { return }
      let old = current
      if !initial, preferred == nil, list == takes { return }
      let requested = preferred.flatMap { path in
        list.firstIndex {
          $0.members.contains { $0.standardizedFileURL.path == path.standardizedFileURL.path }
        }
      }
      let sameID = old.flatMap { other in list.firstIndex { $0.id == other.id } }
      let samePair = old.flatMap { other in
        list.firstIndex { !other.fingerprint.isEmpty && $0.fingerprint == other.fingerprint }
      }
      let next = requested ?? samePair ?? sameID ?? min(selection, max(0, list.count - 1))
      if !reviewing {
        resumePoint = resumeStore.match(folder: root, takes: list)
        if initial, preferred == nil, resumePoint != nil { sidebar = true }
      }
      takes = list
      selection = next
      if initial && preferred != nil && requested == nil {
        selection = list.count
        sidebar = true
        fail(PreviewError("This file is not a recognized recording. Select a take from the list."))
        return
      }
      if list.isEmpty {
        selection = 0
        name = ""
        window?.title = "VideoNest System 3.0.0 · 360° Preview"
        fail(
          PreviewError("No ONE R recordings here. Add a pair of VID files or open another folder."))
        return
      }
      guard let selected = current else { return }
      if !initial, selected == old, movie != nil || loading { return }
      if !initial, let old, let movie, old.master == selected.master, old.playable,
        selected.playable,
        old.fingerprint == selected.fingerprint, !old.fingerprint.isEmpty
      {
        // The optional proxy changed. Keep the current time, direction and playback.
        if selected.issue != nil {
          viewOwner = nil
          bookmarks = []
        } else if viewOwner == nil {
          loadViews(selected, restorePose: false)
        }
        loadProxy(movie, for: selected)
        return
      }
      loadCurrent()
    } catch {
      guard !Task.isCancelled, generation == session else { return }
      takes = []
      resumePoint = nil
      fail(PreviewError("Cannot read the folder. Check access or reconnect the drive."))
    }
  }

  func select(_ take: Take) {
    guard !busy, confirmation == nil, let slot = takes.firstIndex(of: take) else { return }
    if selection == slot && movie != nil {
      activate()
      return
    }
    selection = slot
    loadCurrent()
  }

  func advance(_ delta: Int) {
    if takes.indices.contains(selection + delta) { select(takes[selection + delta]) }
  }

  func rate(_ value: Rating?) {
    guard reviewing, !busy, confirmation == nil, let take = current, take.playable,
      take.issue == nil,
      !take.fingerprint.isEmpty, movie != nil
    else { return }
    do {
      stopSamples()
      try ratings.set(value, for: take)
      if value != nil && keys.advance { advance(1) }
    } catch { notice = Notice(text: "Could not save your rating. " + error.localizedDescription) }
  }

  func requestMove(trash: Bool) {
    guard !busy, confirmation == nil, notice == nil, let take = current else { return }
    guard take.issue == nil, take.playable, !take.fingerprint.isEmpty, movie != nil else {
      notice = Notice(
        text: take.issue ?? "Wait for both lenses to load before moving this recording.")
      return
    }
    if trash && !trashAvailable {
      notice = Notice(
        text:
          "Cannot guarantee Undo for this volume’s Trash. Use Archive or mark the recording Remove Later."
      )
      return
    }
    pause()
    confirmation = MoveIntent(take: take, trash: trash)
  }

  func confirmMove(_ intent: MoveIntent) {
    guard !busy, confirmation?.id == intent.id, let root = folder else { return }
    confirmation = nil
    guard current == intent.take, intent.take.issue == nil, intent.take.playable, movie != nil
    else {
      notice = Notice(text: "The recording changed. Check its files and try again.")
      return
    }
    performMove(in: root, operation: intent)
  }

  func undoMove() {
    guard !busy, confirmation == nil, let root = folder, !history.isEmpty else { return }
    performMove(in: root, operation: nil)
  }

  private func performMove(in root: URL, operation: MoveIntent?) {
    #if PREVIEW_TEST || BRIDGE_TEST
      // Keep the window harness read-only even when a test sheet is clicked.
      notice = Notice(text: "File operations are disabled in the window test.")
    #else
      busy = true
      sidebar = true
      watcher = nil
      generation = UUID()
      releaseRecording()
      loading = true
      libraryTask = Task {
        var restore: URL?
        do {
          if let intent = operation {
            let take = intent.take
            let files = take.members
            let snapshot = try MoveSnapshot(files)
            try await TakeScan.revalidate(take)
            try Task.checkCancellation()
            let receipt = try await mover.move(
              files, trash: intent.trash, expected: snapshot, archiveName: keys.archiveName)
            history.append(receipt)
          } else if let last = history.last {
            try await mover.undo(last)
            restore = last.originals.first
            history.removeLast()
          }
        } catch {
          notice = Notice(text: error.localizedDescription, note: journal?.pending())
        }
        canUndo = !history.isEmpty
        busy = false
        await refresh(root, preferred: restore, initial: true)
        if !Task.isCancelled && folder == root { observe(root) }
      }
    #endif
  }
  @Published private(set) var smoothing: MotionTrack?
  @Published private(set) var loadingMotion = false
  private var motionTask: Task<Void, Never>?
  var canSmooth: Bool { movie?.calibration.hasMotion == true && !busy && !loadingMotion }
  func toggleMotion() {
    guard let movie, canSmooth else { return }
    activate()
    if smoothing != nil {
      smoothing = nil
      canvas?.needsDisplay = true
      return
    }
    loadingMotion = true
    motionTask = Task { [weak self] in
      let work = Task.detached(priority: .userInitiated) {
        try MotionTrack(movie.masterURL, calibration: movie.calibration, count: movie.count)
      }
      let result = await withTaskCancellationHandler(
        operation: { await work.result }, onCancel: { work.cancel() })
      guard !Task.isCancelled, let self else { return }
      self.loadingMotion = false
      switch result {
      case .success(let track):
        self.smoothing = track
        self.canvas?.needsDisplay = true
      case .failure:
        if self.notice == nil {
          self.notice = Notice(
            text:
              "Motion smoothing is unavailable. This recording needs a complete, matching ONE R sensor track."
          )
        }
      }
    }
  }
  private func releaseRecording() {
    motionTask?.cancel()
    motionTask = nil
    smoothing = nil
    loadingMotion = false
    saveView()
    viewOwner = nil
    viewChanged = false
    bookmarks = []
    feedbackTask?.cancel()
    bookmarkFeedback = nil
    pause()
    proxyTask?.cancel()
    proxyTask = nil
    proxy = nil
    trashAvailable = false
    audio?.close()
    audio = nil
    audioUnavailable = false
    movie = nil
    image = nil
    CVMetalTextureCacheFlush(gpu.cache, 0)
  }
  func shutdown() {
    guard !busy else { return }
    saveReview()
    watcher = nil
    libraryTask?.cancel()
    generation = UUID()
    hideTask?.cancel()
    releaseRecording()
  }
  private func loadCurrent(at first: Int = 0) {
    releaseRecording()
    hover = false
    guard let take = current else { return }
    guard take.playable, let url = take.master else {
      name = take.members.first?.lastPathComponent ?? ""
      window?.title = name + "  ·  360° Preview"
      sidebar = true
      fail(PreviewError(take.issue ?? "This recording is incomplete. Check both lenses."))
      return
    }
    message = nil
    name = url.lastPathComponent
    window?.title = name + "  ·  360° Preview"
    loading = true
    if !lockDirection { direction = Direction() }
    task = Task {
      do {
        let source = try await Movie(url)
        try Task.checkCancellation()
        async let sound = try? AudioClock.open(source.masterURL, count: source.count)
        let pair = try await source.frame(first)
        let clock = await sound
        try Task.checkCancellation()
        audio = clock
        clock?.muted = muted
        audioUnavailable = clock == nil
        movie = source
        loadViews(current ?? take)
        try display(pair, source)
        loading = false
        saveReview()
        activate()
        loadProxy(source, for: current ?? take)
      } catch { if !Task.isCancelled { fail(error) } }
    }
  }

  private func loadProxy(_ source: Movie, for take: Take) {
    proxyTask?.cancel()
    proxy = nil
    trashAvailable = false
    guard take.issue == nil else { return }
    proxyTask = Task(priority: .utility) { [weak owner = self, mover] in
      let available = await mover.canUseTrash(for: source.masterURL)
      guard !Task.isCancelled else { return }
      owner?.trashAvailable = available
      guard take.members.count == 3 else { return }
      let preview = await ScrubProxy(master: source.masterURL, count: source.count)
      if !Task.isCancelled { owner?.proxy = preview }
    }
  }

  func fail(_ error: Error) {
    releaseRecording()
    loading = false
    message =
      (error as? PreviewError)?.errorDescription
      ?? "Cannot read this recording. Check both lens files and try again."
    activate()
  }

  private func display(_ pair: Pair, _ source: Movie) throws {
    image = try Surfaces(pair, source.calibration, cache: gpu.cache)
    canvas?.newFrame()
    if reviewing && !loading
      && (!playing || lastSaved?.0 != current?.fingerprint
        || abs(pair.index - (lastSaved?.1 ?? 0)) >= 150)
    {
      saveReview()
    }
  }
  func pause() {
    if playing { saveReview() }
    tour = nil
    task?.cancel()
    task = nil
    audio?.pause()
    playing = false
    pending = nil
    scrubWasPlaying = nil
    fetchingScrubFrame = false
    canvas?.scrubbing = false
  }

  func toggle() {
    guard movie != nil else { return }
    activate()
    if playing { pause() } else { seek(position >= total - 1 ? 0 : position, resume: true) }
  }

  // Keep a single active request while dragging. New pointer events replace
  // its destination instead of queuing hundreds of decodes.
  func scrub(_ to: Int, final: Bool) {
    guard let movie else { return }
    let target = min(total - 1, max(0, to))
    if final {
      seek(target, resume: scrubWasPlaying ?? playing)
      return
    }
    if scrubWasPlaying == nil {
      let resume = playing
      pause()
      scrubWasPlaying = resume
      canvas?.scrubbing = true
      activate()
    }
    pending = target
    guard !fetchingScrubFrame else { return }
    fetchingScrubFrame = true
    task = Task {
      defer { if !Task.isCancelled { fetchingScrubFrame = false } }
      do {
        while let n = pending {
          try Task.checkCancellation()
          let frame: Pair
          if let proxy {
            do {
              frame = try await proxy.frame(n)
            } catch {
              try Task.checkCancellation()
              self.proxy = nil
              continue
            }
          } else {
            frame = try await movie.frame(n)
          }
          try Task.checkCancellation()
          try display(frame, movie)
          if pending == n { return }
        }
      } catch { if !Task.isCancelled { fail(error) } }
    }
  }

  func seek(_ to: Int, resume: Bool) {
    guard let movie else { return }
    let n = min(total - 1, max(0, to))
    pause()
    activate()
    pending = n
    playing = resume
    task = Task {
      do {
        try await showTarget(movie, at: n, resume: resume, sample: nil)
        if resume { try await play(movie, from: n) } else { saveReview() }
      } catch { if !Task.isCancelled { fail(error) } }
    }
  }

  private func showTarget(_ movie: Movie, at n: Int, resume: Bool, sample: SampleClip?) async throws
  {
    async let sound: Void = startSound(n, enabled: resume)
    // Render a master pair for the final position, even on an exact LRV hit.
    if index != n || image?.isProxy != false {
      let pair = try await movie.frame(n)
      try Task.checkCancellation()
      if let sample { direction = Direction(yaw: sample.yaw(at: n)) }
      try display(pair, movie)
    } else if let sample {
      direction = Direction(yaw: sample.yaw(at: n))
      canvas?.needsDisplay = true
    }
    try Task.checkCancellation()
    pending = nil
    try await sound
    try Task.checkCancellation()
  }

  // Warm up the audio hardware in parallel with decoding the seek target.
  private func startSound(_ frame: Int, enabled: Bool) async throws {
    try Task.checkCancellation()
    guard enabled, let clock = audio else { return }
    do { try await clock.start(at: frame) } catch {
      try Task.checkCancellation()
      if audio === clock { disableAudio() }
    }
  }

  private func disableAudio() {
    audio?.close()
    audio = nil
    audioUnavailable = true
  }

  // Decode one pair ahead and re-read the media clock after each suspension.
  // If rendering falls behind, catch up by time, never by replaying a backlog.
  private func play(_ source: Movie, from start: Int, samples: ArraySlice<SampleClip> = [])
    async throws
  {
    let end = samples.last?.end ?? source.count
    var section = samples.startIndex
    var anchor = ContinuousClock.now
    var initial = pts(start).seconds
    var previous = initial
    var lastProgress = anchor
    func mediaTime() -> Double {
      let now = ContinuousClock.now
      if let clock = audio {
        let time = clock.seconds
        if time > previous {
          previous = time
          lastProgress = now
        } else if lastProgress.duration(to: now) > .seconds(1) {
          disableAudio()
          initial = previous
          anchor = now
        }
        return time
      }
      let elapsed = anchor.duration(to: now).components
      return initial + Double(elapsed.seconds) + Double(elapsed.attoseconds) * 1e-18
    }
    func wait(_ target: Double) async throws {
      while true {
        try Task.checkCancellation()
        let left = target - mediaTime()
        if left <= 0.0005 { return }
        try await Task.sleep(for: .seconds(min(left, 0.035)))
      }
    }
    var next = start + 1
    while next < end {
      try Task.checkCancellation()
      let due = Int(mediaTime() * frameRate)
      let n = min(end - 1, max(next, due))
      let pair = try await source.frame(n)
      // Start presenting early enough to account for the display pipeline.
      // Never advance the end time, a paused step or the actual seek target.
      try await wait(pts(n).seconds - (canvas?.displayDelay ?? 0))
      if !samples.isEmpty {
        while n >= samples[section].end {
          section += 1
          sampleNumber = section + 1
        }
        direction.yaw = samples[section].yaw(at: n)
      }
      try display(pair, source)
      next = n + 1
    }
    // A short AAC tail is silence, never a request for a nonexistent lens frame.
    try await wait(pts(end).seconds)
    audio?.pause()
    if samples.isEmpty {
      playing = false
      saveReview()
      activate()
    }
  }
  func key(_ event: NSEvent) -> Bool {
    guard !busy, confirmation == nil, notice == nil, !inspecting else { return false }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option) {
      if flags == .command {
        if event.keyCode == 51 {
          if !event.isARepeat { requestMove(trash: true) }
          return true
        }
        switch event.charactersIgnoringModifiers {
        case "1":
          setMode(.single)
          return true
        case "2":
          setMode(.dual)
          return true
        case "3":
          setMode(.panorama)
          return true
        case "4":
          setMode(.planet)
          return true
        case "d":
          if !event.isARepeat { addBookmark() }
          return true
        case "[":
          if !event.isARepeat { previousRated() }
          return true
        case "z":
          if !event.isARepeat { undoMove() }
          return true
        case "i":
          if !event.isARepeat, current != nil { inspecting = true }
          return true
        case "b":
          if !event.isARepeat {
            sidebar.toggle()
            activate()
          }
          return true
        case "r":
          if !event.isARepeat { reviewing.toggle() }
          return true
        default: break
        }
      }
      switch event.charactersIgnoringModifiers {
      case "+", "=": zoom(0.85)
      case "-", "−": zoom(1 / 0.85)
      case "0": reset()
      case "o": if !event.isARepeat { choose() }
      default: return false
      }
    } else if flags.isEmpty {
      if let input = event.charactersIgnoringModifiers, let action = keys.action(input),
        reviewing || action == "Archive"
      {
        if event.isARepeat { return true }
        switch action {
        case "Keep": rate(.keep)
        case "Review Again": rate(.again)
        case "Remove Later": rate(.later)
        case "Unreviewed": rate(nil)
        case "Skip": advance(1)
        case "Archive": requestMove(trash: false)
        case "Move to Trash": requestMove(trash: true)
        case "Undo": undoMove()
        default: return false
        }
        return true
      }
      switch event.keyCode {
      case 49: if !event.isARepeat { toggle() }
      case 46:
        if !event.isARepeat, !audioUnavailable {
          muted.toggle()
          activate()
        }
      case 123, 124:
        if !playing && event.isARepeat && pending != nil { return true }
        seek(
          position + (event.keyCode == 123 ? -1 : 1)
            * (playing ? Int((Double(keys.skipSeconds) * frameRate).rounded()) : 1),
          resume: playing)
      case 125, 126: advance(event.keyCode == 125 ? 1 : -1)
      default: return false
      }
    } else {
      return false
    }
    return true
  }
}

final class Canvas: MTKView {
  weak var player: Player?
  private var last: NSPoint?
  private var dragged = false
  private var click: Task<Void, Never>?
  private weak var interruptedFrame: Surfaces?
  private var dragScale: Double {
    guard let player else { return 1 }
    switch player.mode {
    case .single: return player.direction.fov / max(1, bounds.width)
    case .dual: return player.direction.fov * 2 / max(1, bounds.width)
    case .planet: return 360 / max(1, bounds.width)
    case .panorama: return 360 / max(1, min(bounds.width, 2 * bounds.height))
    }
  }
  private var tracking: NSTrackingArea?
  var draws = 0
  private(set) var displayDelay: Double = 0
  private var submittedAt: Double?
  func newFrame() {
    submittedAt = CACurrentMediaTime()
    needsDisplay = true
  }
  #if PREVIEW_TEST || BRIDGE_TEST
    var presented: ((Int, Double, Double?) -> Void)?
  #endif
  private var settle: Task<Void, Never>?
  private var moving = false
  var scrubbing = false { didSet { if scrubbing != oldValue { updateSize() } } }
  func interact() {
    settle?.cancel()
    if !moving {
      moving = true
      updateSize()
    }
    settle = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
      self?.moving = false
      self?.updateSize()
    }
  }
  private func updateSize() {
    guard bounds.width > 0, bounds.height > 0, window != nil else { return }
    let full = convertToBacking(bounds).size
    let ratio: CGFloat = (moving || scrubbing) ? min(1, 1440 / max(full.width, full.height)) : 1
    let desired = CGSize(
      width: max(1, (full.width * ratio).rounded()), height: max(1, (full.height * ratio).rounded())
    )
    if drawableSize != desired { drawableSize = desired }
    needsDisplay = true
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateSize()
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    updateSize()
  }
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    updateSize()
  }
  init(_ player: Player) {
    self.player = player
    super.init(frame: .zero, device: player.gpu.device)
    colorPixelFormat = .bgra8Unorm
    isPaused = true
    enableSetNeedsDisplay = true
    autoResizeDrawable = false
    player.canvas = self
  }
  required init(coder: NSCoder) { fatalError() }
  override var acceptsFirstResponder: Bool { true }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect, .mouseEnteredAndExited],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseMoved(with event: NSEvent) { player?.activate() }
  override func mouseEntered(with event: NSEvent) { player?.activate() }
  override func mouseDown(with event: NSEvent) {
    click?.cancel()
    defer { interruptedFrame = nil }
    dragged = false
    window?.makeFirstResponder(self)
    player?.activate()
    if event.clickCount == 2 {
      last = nil
      if let player, let interruptedFrame, player.image === interruptedFrame, !player.playing,
        !player.busy, player.mode != .single, player.position == player.index
      {
        player.toggle()
      }
      player?.fullscreen()
    } else {
      last = event.locationInWindow
    }
  }
  override func mouseDragged(with event: NSEvent) {
    guard let previous = last, let player else { return }
    let p = event.locationInWindow
    dragged = true
    let scale = dragScale
    player.rotate((previous.x - p.x) * scale, (previous.y - p.y) * scale)
    last = p
  }
  override func mouseUp(with event: NSEvent) {
    defer { last = nil }
    guard !dragged, last != nil, let player, player.mode != .single, bounds.width > 0,
      bounds.height > 0
    else { return }
    let point = convert(event.locationInWindow, from: nil)
    let x = point.x / bounds.width
    let y = isFlipped ? point.y / bounds.height : 1 - point.y / bounds.height
    let aspect = bounds.width / bounds.height
    let mode = player.mode
    let orientation = player.direction
    guard let frame = player.image, !frame.isProxy, player.position == player.index,
      mode.focus(x: x, y: y, aspect: aspect, direction: orientation) != nil
    else { return }
    // Freeze the selected frame immediately. A double click keeps the overview and resumes.
    if player.playing {
      interruptedFrame = frame
      player.pause()
    }
    click = Task { [weak self, weak player, weak frame] in
      do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) } catch { return }
      self?.interruptedFrame = nil
      guard let player, let frame, player.image === frame, !player.playing, !player.busy,
        player.position == player.index, player.mode == mode, player.direction == orientation
      else { return }
      player.focus(x: x, y: y, aspect: aspect)
    }
  }
  override func scrollWheel(with event: NSEvent) {
    guard let player else { return }
    let scale =
      (event.hasPreciseScrollingDeltas ? 1.6 : 22) * dragScale
    player.rotate(-event.scrollingDeltaX * scale, -event.scrollingDeltaY * scale)
  }
  override func magnify(with event: NSEvent) { player?.zoom(exp(-event.magnification)) }
  override func draw(_ dirtyRect: NSRect) {
    guard let player, let surfaces = player.image, let drawable = currentDrawable else { return }
    do {
      let buffer = try player.gpu.encode(
        surfaces, direction: player.direction, target: drawable.texture, mode: player.mode,
        motion: player.smoothing)
      // Estimate display latency only on the first presentation of a new frame.
      // Ignore occlusion, stalls and redraws of the same paused textures.
      if let submittedAt, player.playing, player.audio?.isRunning == true {
        drawable.addPresentedHandler { [weak self] output in
          let delay = output.presentedTime - submittedAt
          guard delay > 0, delay < 0.1 else { return }
          Task { @MainActor in
            guard let self else { return }
            self.displayDelay = min(1 / frameRate, 0.8 * self.displayDelay + 0.2 * delay)
          }
        }
      }
      submittedAt = nil
      #if PREVIEW_TEST || BRIDGE_TEST
        if let presented {
          let n = surfaces.pair.index
          let now = CACurrentMediaTime()
          let media = player.audio?.isRunning == true ? player.audio?.seconds : nil
          drawable.addPresentedHandler { output in
            let t = output.presentedTime
            guard t > 0 else { return }
            Task { @MainActor in
              presented(n, t, media.map { ($0 + t - now - pts(n).seconds) * 1000 })
            }
          }
        }
      #endif
      buffer.present(drawable)
      buffer.commit()
      draws += 1
    } catch { player.fail(error) }
  }
}
