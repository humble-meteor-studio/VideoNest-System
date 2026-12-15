// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AppKit
import MetalKit
import SwiftUI
struct Notice: Identifiable {
  let id = UUID()
  let text: String
}

// One presentation receipt owns the exact decoded pair and the projection parameters
// submitted together. Loading a new pair does not make it the visible picture.
struct CameraPresentation: Sendable {
  let image: Surfaces
  let pose: ViewPose
  let motion: MotionTrack?
  let size: CGSize
}

@MainActor final class Player: ObservableObject {
  @Published var direction = Direction()
  @Published private(set) var mode: ViewMode = .single
  @Published private(set) var tour: TourStyle?
  @Published private(set) var sampleNumber = 0
  private(set) var sampleTotal = 0
  private let viewStore: ViewStore
  @Published private(set) var rememberView = false
  @Published private(set) var lockDirection = false
  private var lockedPose: ViewPose?
  @Published private(set) var bookmarks = [ViewBookmark]()
  @Published private(set) var bookmarkFeedback: String?
  private var feedbackTask: Task<Void, Never>?
  private var viewOwner: Take?
  private var viewChanged = false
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
  var onMuteChange: ((Bool) -> Void)?
  var onToggle: (() -> Void)?
  func toggleMute() {
    muted.toggle()
    if sampleWasMuted != nil { sampleWasMuted = muted }
    onMuteChange?(muted)
    activate()
  }
  let gpu: Renderer
  weak var window: NSWindow?
  weak var canvas: Canvas?
  var task: Task<Void, Never>?
  private var hideTask: Task<Void, Never>?
  private var hover = false
  @Published private(set) var current: Take?
  @Published var notice: Notice?
  @Published private(set) var presentedMaster = false
  private var generation = UUID()
  private(set) var presentation = UUID()
  private(set) var visibleFrame: CameraPresentation?
  private var presentedAt: CFTimeInterval = 0
  var presentedPose: ViewPose? { visibleFrame?.pose }
  var presentedIndex: Int? { visibleFrame?.image.pair.index }
  private func invalidatePresentation() {
    visibleFrame = nil
    presentedAt = 0
    presentation = UUID()
    presentedMaster = false
  }
  private var sampleWasMuted: Bool?
  var onReady: (() -> Void)?
  var onSamplesEnded: ((Bool) -> Void)?
  var duration: Double { Double(current?.count ?? 0) / frameRate }
  var frame: Int { index }
  var canRate: Bool {
    presentedMaster && current?.playable == true && current?.issue == nil &&
    current?.master == movie?.masterURL && !loading && pending == nil &&
    image?.isProxy == false && scrubWasPlaying == nil && notice == nil
  }
  var canExport: Bool { canExportPNG && canRate }
  func didPresent(_ frame: CameraPresentation, token: UUID, at time: CFTimeInterval) {
    guard presentation == token, time > presentedAt, !frame.image.isProxy,
      pending == nil, scrubWasPlaying == nil else { return }
    visibleFrame = frame
    presentedAt = time
    // Do not publish every presentation. The rest of the window only needs readiness.
    if !presentedMaster { presentedMaster = true }
  }

  /// In-flight draws of a newer frame must not change the picture chosen by the user.
  func freeze(_ frame: CameraPresentation) {
    pause()
    presentation = UUID()
    image = frame.image
    smoothing = frame.motion
    restore(frame.pose)
  }
  @Published private var pending: Int?
  private var scrubWasPlaying: Bool?
  private var fetchingScrubFrame = false
  var total: Int { movie?.count ?? 1 }
  var index: Int { image?.pair.index ?? 0 }
  var position: Int { pending ?? index }

  init(gpu: Renderer, viewStore: ViewStore? = nil) {
    self.gpu = gpu
    self.viewStore = viewStore ?? ViewStore()
    rememberView = (try? self.viewStore.remember()) ?? false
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
        text: "Could not read or save views. Check the app’s Application Support folder.")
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
    lockedPose = lockDirection ? pose : nil
    viewChanged = false
  }

  private func userChangedView() {
    viewChanged = true
    if lockDirection { lockedPose = pose }
  }

  private func loadViews(_ take: Take, restorePose: Bool = true) {
    guard take.issue == nil, movie?.masterURL == take.master, total == take.count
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
    guard !loading, notice == nil, let current,
      current.issue == nil, current.playable, current.master == movie?.masterURL,
      current.fingerprint == viewOwner?.fingerprint
    else { return nil }
    return viewOwner
  }
  var canBookmark: Bool {
    currentOwner != nil && !loadingMotion && canRate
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
    guard canBookmark, let take = currentOwner, let visibleFrame else { return }
    guard TakeScan.matchesVersion(take) else { recordingChanged(); return }
    let mark = ViewBookmark(id: UUID(), frame: visibleFrame.image.pair.index,
      view: visibleFrame.pose, motionEnabled: visibleFrame.motion != nil)
    do {
      bookmarks = try viewStore.update(take) { entry in
        if entry.bookmarks.contains(where: {
          $0.frame == mark.frame && $0.view == mark.view &&
            ($0.motionEnabled ?? false) == mark.motionEnabled
        }) {
          return
        }
        let i = entry.bookmarks.firstIndex { $0.frame > mark.frame } ?? entry.bookmarks.endIndex
        entry.bookmarks.insert(mark, at: i)
      }.bookmarks
      reportBookmark(bookmarks.contains(mark) ? "Bookmark added" : "Already bookmarked")
    } catch { viewError() }
  }
  func jump(to mark: ViewBookmark) {
    guard let take = currentOwner, bookmarks.contains(mark) else { return }
    guard TakeScan.matchesVersion(take) else { recordingChanged(); return }
    invalidatePresentation()
    seek(mark.frame, resume: false)
    restore(mark.view)
    if let enabled = mark.motionEnabled {
      motionTask?.cancel()
      loadingMotion = false
      if enabled != (smoothing != nil) { toggleMotion() }
    }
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
    userChangedView()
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

  var onPlaySamples: ((TourStyle) -> Void)?
  func playConfiguredSamples(_ style: TourStyle) {
    if let onPlaySamples { onPlaySamples(style) }
    else { playSamples(style) }
  }
  func playSamples(_ style: TourStyle = .guided, count: Int = 5, seconds: Int = 4,
                   minimum: Int = 0, sound: Bool = true) {
    guard let movie, !loading, notice == nil else { return }
    let clips = SamplePlan(count: movie.count, style: style, sections: count, seconds: seconds,
                           minimum: minimum).clips
    guard !clips.isEmpty else { return }
    saveView()
    viewChanged = false
    pause()
    mode = .single
    sampleWasMuted = muted
    if !sound { muted = true }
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
          invalidatePresentation()
          pending = clip.start
          try await showTarget(movie, at: clip.start, resume: true, sample: clip)
          try await play(movie, from: clip.start, samples: clips[i..<limit])
          i = limit
        }
        try Task.checkCancellation()
        playing = false
        activate()
        finishSamples(completed: true)
      } catch { if !Task.isCancelled { fail(error) } }
    }
  }

  private func finishSamples(completed: Bool) {
    guard tour != nil else { return }
    tour = nil
    if let saved = sampleWasMuted { muted = saved }
    sampleWasMuted = nil
    onSamplesEnded?(completed)
  }
  func reset() {
    stopSamples()
    direction = Direction()
    userChangedView()
    activate()
  }
  func zoom(_ factor: Double) {
    stopSamples()
    if mode == .panorama { setMode(.single) }
    canvas?.interact()
    direction.zoom(factor)
    userChangedView()
    activate()
  }
  func rotate(_ dx: Double, _ dy: Double) {
    stopSamples()
    canvas?.interact()
    direction.rotate(dx, mode == .panorama || mode == .planet ? 0 : dy)
    userChangedView()
    activate()
  }
  func fullscreen() {
    window?.toggleFullScreen(nil)
    activate()
  }
  @Published private(set) var smoothing: MotionTrack?
  @Published private(set) var loadingMotion = false
  private var motionTask: Task<Void, Never>?
  var canSmooth: Bool { movie?.calibration.hasMotion == true && !loadingMotion }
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
    generation = UUID()
    invalidatePresentation()
    audio?.close()
    audio = nil
    audioUnavailable = false
    movie = nil
    image = nil
    CVMetalTextureCacheFlush(gpu.cache, 0)
  }
  func closeIntegrated() {
    hideTask?.cancel()
    releaseRecording()
    current = nil
    loading = false
    notice = nil
    message = nil
    hover = false
  }

  /// A new proxy may arrive while either master is playing. Replacing a master
  /// requires a new session even when the path on disk is unchanged.
  func refreshIntegrated(_ take: Take) {
    guard let previous = current else { return }
    guard take.playable, previous.playable, take.master == previous.master,
          take.count == previous.count, !take.fingerprint.isEmpty,
          previous.fingerprint == take.fingerprint else {
      openIntegrated(take)
      return
    }
    guard previous != take else { return }
    current = take
    guard let movie else { return }
    if take.issue != nil {
      viewOwner = nil
      bookmarks = []
    } else if viewOwner == nil {
      loadViews(take, restorePose: false)
    } else {
      viewOwner = take
    }
    loadProxy(movie, for: take)
  }

  // Stamps can require filesystem I/O on removable or network volumes.
  private func validateOpening(_ take: Take) async throws -> Take {
    while true {
      try Task.checkCancellation()
      guard let candidate = current, candidate.fingerprint == take.fingerprint,
            candidate.master == take.master else { throw CancellationError() }
      let valid = await Task.detached(priority: .userInitiated) {
        TakeScan.matchesVersion(candidate)
      }.value
      try Task.checkCancellation()
      if candidate != current { continue }  // The optional preview arrived mid-open.
      guard valid else {
        recordingChanged()
        throw CancellationError()
      }
      return candidate
    }
  }

  var onRecordingChanged: (() -> Void)?
  private func recordingChanged() {
    viewOwner = nil
    fail(PreviewError("This recording changed. Check both lenses and reopen the folder."))
    onRecordingChanged?()
  }

  func openIntegrated(_ take: Take, at frame: Int = 0, autoplay: Bool = false) {
    closeIntegrated()
    current = take
    let token = generation
    let first = min(max(0, frame), max(0, take.count - 1))
    guard take.playable, let url = take.master else {
      name = take.members.first?.lastPathComponent ?? ""
      fail(PreviewError(take.issue ?? "This recording is incomplete. Check both lenses."))
      return
    }
    message = nil
    name = url.lastPathComponent
    loading = true
    if let lockedPose { restore(lockedPose) }
    else { direction = Direction(); mode = .single }
    task = Task {
      do {
        _ = try await validateOpening(take)
        let source = try await Movie(url)
        try Task.checkCancellation()
        async let sound = try? AudioClock.open(source.masterURL, count: source.count)
        let pair = try await source.frame(first)
        let clock = await sound
        try Task.checkCancellation()
        let current = try await validateOpening(take)
        guard token == generation else { clock?.close(); return }
        guard current.master == source.masterURL, source.count == take.count else {
          clock?.close()
          recordingChanged()
          return
        }
        audio = clock
        clock?.muted = muted
        audioUnavailable = clock == nil
        movie = source
        loadViews(current)
        try display(pair, source)
        loading = false
        activate()
        loadProxy(source, for: current)
        if autoplay { toggle() }
        onReady?()
      } catch { if !Task.isCancelled && generation == token { fail(error) } }
    }
  }

  private func loadProxy(_ source: Movie, for take: Take) {
    proxyTask?.cancel()
    proxy = nil
    guard take.issue == nil, take.members.count == 3 else { return }
    proxyTask = Task(priority: .utility) { [weak owner = self] in
      let preview = await ScrubProxy(master: source.masterURL, count: source.count)
      if !Task.isCancelled && owner?.current == take { owner?.proxy = preview }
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
  }

  func step(_ delta: Int) {
    guard !playing, movie != nil, scrubWasPlaying == nil else { return }
    // A burst of manual steps targets the sum of all presses. Cancel obsolete
    // decodes rather than dropping a press or allowing an unbounded backlog.
    let goal = min(max(0, position + delta), total - 1)
    if goal != position { seek(goal, resume: false) }
  }
  func skip(seconds: Double) {
    guard seconds.isFinite, movie != nil else { return }
    let offset = Int((min(duration, max(-duration, seconds)) * frameRate).rounded())
    seek(position + offset, resume: playing)
  }

  func pause() {
    task?.cancel()
    task = nil
    audio?.pause()
    playing = false
    pending = nil
    scrubWasPlaying = nil
    fetchingScrubFrame = false
    canvas?.scrubbing = false
    finishSamples(completed: false)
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
      invalidatePresentation()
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
    if n != index || image?.isProxy == true { invalidatePresentation() }
    pending = n
    playing = resume
    task = Task {
      do {
        try await showTarget(movie, at: n, resume: resume, sample: nil)
        if resume { try await play(movie, from: n) }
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
    } else {
      if let sample { direction = Direction(yaw: sample.yaw(at: n)) }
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
      activate()
    }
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
  #if CAMERA_TEST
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
    if let window { player?.window = window }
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
        player.mode != .single, player.position == player.index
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
    guard let visible = player.visibleFrame, visible.pose.mode != .single,
          player.position == player.index, visible.size.height > 0 else { return }
    let frame = visible.image
    let aspect = visible.size.width / visible.size.height
    let mode = visible.pose.mode
    let orientation = visible.pose.direction
    guard mode.focus(x: x, y: y, aspect: aspect, direction: orientation) != nil else { return }
    // Freeze the selected frame immediately. A double click keeps the overview and resumes.
    if player.playing { interruptedFrame = frame }
    player.freeze(visible)
    click = Task { [weak self, weak player, weak frame] in
      do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) } catch { return }
      self?.interruptedFrame = nil
      guard let player, let frame, player.image === frame, !player.playing,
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
      #if CAMERA_TEST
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
      if !surfaces.isProxy, player.position == player.index, !scrubbing {
        let token = player.presentation
        let frame = CameraPresentation(image: surfaces, pose: ViewPose(player.direction, mode: player.mode),
                                       motion: player.smoothing, size: convertToBacking(bounds).size)
        drawable.addPresentedHandler { [weak player] output in
          let time = output.presentedTime
          Task { @MainActor in player?.didPresent(frame, token: token, at: time) }
        }
      }
      buffer.present(drawable)
      buffer.commit()
      draws += 1
    } catch { player.fail(error) }
  }
}
