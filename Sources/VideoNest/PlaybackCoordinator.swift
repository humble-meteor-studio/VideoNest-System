// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation
import Combine
import CoreImage
import Foundation

/// Owns one playback session. It never navigates the queue or changes the review library.
@MainActor
final class PlaybackCoordinator: ObservableObject {
    var onError: ((String) -> Void)?
    var shouldAutoplay: () -> Bool = { true }
    var nextWatchFile: () -> URL? = { nil }
    var prepareWatchSurface: ((AVPlayerItem?) -> Void)?
    private var preparedWatch: WatchPreparation?
    private var watchTask: Task<Void, Never>?
    private var lastWatchSelection: ContinuousClock.Instant?
    private(set) var openingPicture: CGImage?
    private var pictureExpiry: Task<Void, Never>?
    private var currentURL: URL?
    private var pendingResume: (file: URL, seconds: Double, rate: Float)?
    private var hasVideo: Bool { phase == .ready && currentURL.map { !MediaQueue.isAudio($0) } == true }

    enum Phase: Equatable {
        case empty, loading, converting, cancelled, ready, failed(String)
    }

    enum ItemSource: Equatable, Sendable {
        case original, recovered, repackaged, decoded(ContainerRoute), hevc

        var label: String {
            switch self {
            case .original: "Direct from original file"
            case .recovered: "Recovered H.264 playback"
            case .hevc: "HEVC from MKV · Apple VideoToolbox"
            case .repackaged: "Remuxed without re-encoding"
            case .decoded(let route): "Built-in \(route.decoderName) decoder"
            }
        }
    }

    @Published private(set) var hevc: HEVCPlayback?
    let player: AVPlayer
    let audioTracks: AudioTrackSelection
    private(set) lazy var subtitles = SubtitlePlayback(
        player: player,
        onReadError: { [weak self] in self?.onError?("Could not read the subtitle track.") },
        trackCleanup: { [weak self] task in self?.trackCleanup(task) }
    )
    @Published private(set) var phase: Phase = .empty
    @Published private(set) var preparing = false
    @Published private(set) var mediaInfo: MediaInfo?
    @Published private(set) var itemSource: ItemSource?
    @Published private(set) var routeReason: String?
    @Published private(set) var appliedDelayMS = 0
    private var sourceStamp: CacheStamp?
    // Keep only a route hint across file and camera switches, never a
    // descriptor, playback object, index or decoded image.
    private var lastHEVC: (url: URL, stamp: CacheStamp)?
    private var policy = PlaybackPolicy()
    private var previewLoad: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var cancelledLoads: [UUID: Task<Void, Never>] = [:]
    private var statusObservation: NSKeyValueObservation?
    private var failureObservation: AnyCancellable?
    private var endObservation: AnyCancellable?
    private var rateObservation: AnyCancellable?
    private var requestedRate: Float?
    private var reachedEndTime: CMTime?
    @Published private(set) var canReviewWithoutAudio = false
    @Published private(set) var reviewingWithoutAudio = false
    private(set) var localMovie: LocalMovie?
    private var playbackCopy: PlaybackCopy?
    private(set) var capturedFrame: (time: CMTime, image: CIImage, presentationTime: CMTime?)?
    private var stepTrack: AVAssetTrack?
    private var scrubRate: Float?
    private var skipTarget: CMTime?
    private var skipTask: Task<Void, Never>?
    private var lastMatroskaSeek: (issued: ContinuousClock.Instant, target: CMTime)?
    private var skipReadAhead: SkipReadAhead?
    private var mpegSkip: MPEGSkip?
    private var videoTimeObserver: Any?
    private var warmedAt: Double?
    private var mediaProbe: Task<MediaInfo?, Never>?

    init() {
        let player = AVPlayer()
        self.player = player
        audioTracks = AudioTrackSelection(player: player)
    }

    private var inspectionURL: URL? {
        guard let playbackCopy else { return nil }
        return preparing ? (itemSource == nil ? nil : playbackCopy.previewURL) : playbackCopy.url
    }

    func inspectCurrent() async {
        guard !Task.isCancelled, let url = currentURL, mediaInfo == nil else { return }
        if let mediaProbe { _ = await mediaProbe.value; return }
        let inspected = inspectionURL ?? url
        let movie = localMovie
        let stamp = sourceStamp
        let probe = Task { [weak self] () -> MediaInfo? in
            let info: MediaInfo?
            if let movie, let stamp {
                info = try? await SystemInspector.probe(movie.asset, stamp: stamp)
            } else {
                info = try? await SystemInspector.inspect(inspected)
            }
            guard !Task.isCancelled, let self, currentURL == url else { return nil }
            if inspected == (inspectionURL ?? url), localMovie === movie { mediaInfo = info }
            mediaProbe = nil
            return info
        }
        mediaProbe = probe
        _ = await probe.value
    }

    func cancelPreparation() {
        guard preparing else { return }
        stop()
        resetFileState()
        phase = .cancelled
    }

    private func configureTracks(for item: AVPlayerItem, source: ItemSource) async {
        if let video = try? await item.asset.loadTracks(withMediaType: .video).first,
           (try? await video.load(.canProvideSampleCursors)) == true {
            let format = try? await video.load(.formatDescriptions).first
            guard player.currentItem === item else { return }
            stepTrack = video
            if source == .original, let format {
                let codec = CMFormatDescriptionGetMediaSubType(format)
                if codec == kCMVideoCodecType_MPEG1Video || codec == kCMVideoCodecType_MPEG2Video {
                    mpegSkip = MPEGSkip(item: item)
                }
            }
        }
        guard player.currentItem === item else { return }
        await audioTracks.configure(for: item)
        guard player.currentItem === item else { return }
        await subtitles.configureNativeTracks(for: item, repackaged: source != .original && source != .recovered)
    }

    private var outputInterrupted = false
    func pauseForOutputChange() {
        cancelWatchPreparation()
        outputInterrupted = true
        pendingResume?.rate = 0
        requestedRate = 0
        scrubRate = nil
        player.pause()
        if let hevc, hevc.isPlaying { hevc.toggle() }
    }

    func togglePlaying() {
        outputInterrupted = false
        if let hevc { hevc.toggle(); return }
        guard phase == .ready, let item = player.currentItem else { return }
        if player.timeControlStatus == .paused {
            if isAtEnd(item) {
                resetSkips()
                let start = item.seekableTimeRanges.first?.timeRangeValue.start ?? .zero
                reachedEndTime = nil
                player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()
        }
        else { player.pause() }
    }

    private func isAtEnd(_ item: AVPlayerItem) -> Bool {
        let current = item.currentTime()
        guard current.isNumeric else { return false }
        if let reachedEndTime, current >= reachedEndTime { return true }
        return item.duration.isNumeric && item.duration > .zero && current >= item.duration
    }

    func canStepFrame(_ offset: Int) -> Bool {
        if let hevc { return hevc.canStep(offset) }
        guard phase == .ready, player.timeControlStatus == .paused, let item = player.currentItem,
              let file = currentURL, !MediaQueue.isAudio(file) else { return false }
        return offset > 0 ? item.canStepForward : item.canStepBackward
    }

    func stepFrame(_ offset: Int, whileHeld: (() -> Bool)? = nil) {
        PlaybackPriority.request()
        if let hevc {
            if whileHeld?() != false { hevc.step(offset) }
            return
        }
        guard canStepFrame(offset), let item = player.currentItem else { return }
        if whileHeld?() != false {
            resetSkips()
            // The system can round up to the next frame before stepping when
            // the pause falls between samples (e.g. audio starts 43 ms early).
            if let cursor = stepTrack?.makeSampleCursor(presentationTimeStamp: item.currentTime()),
               cursor.stepInPresentationOrder(byCount: Int64(offset)) == Int64(offset) {
                let target = cursor.presentationTimeStamp
                item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            } else {
                item.step(byCount: offset)
            }
        }
    }

    private func resetSkips() {
        scrubRate = nil
        lastMatroskaSeek = nil
        skipTask?.cancel()
        skipTask = nil
        skipTarget = nil
    }

    func skip(_ seconds: Double) {
        if let hevc {
            if hevc.isPlaying {
                PlaybackPriority.request()
                hevc.seek(to: hevc.currentTime + seconds)
            }
            return
        }
        guard player.timeControlStatus != .paused || currentURL.map(MediaQueue.isAudio) == true,
              let item = player.currentItem else { return }
        let time = (skipTarget ?? item.currentTime()).seconds
        seek(to: time + seconds, skipForward: seconds > 0)
    }

    // Let one seek finish so rapid pointer updates cannot starve the display.
    // While it runs, replace the destination rather than queueing earlier frames.
    func previewSeek(to seconds: Double) {
        guard phase == .ready, seconds.isFinite else { return }
        PlaybackPriority.request()
        if let hevc { hevc.previewSeek(to: seconds); return }
        guard let item = player.currentItem else { return }
        if scrubRate == nil {
            resetSkips()
            reachedEndTime = nil
            scrubRate = player.rate
            player.pause()
            item.cancelPendingSeeks()
        }
        let target = CMTime(seconds: seconds, preferredTimescale: 60_000)
        guard skipTarget != target else { return }
        skipTarget = target
        guard skipTask == nil else { return }
        // Submit the first preview within this input event. While the seek is
        // in flight, newer drag positions still coalesce into skipTarget.
        skipTask = .immediate { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            let tolerance = CMTime(value: 1, timescale: 15)
            while !Task.isCancelled, player.currentItem === item, let next = skipTarget {
                if localMovie?.usesCompatibilityDecoder == true {
                    localMovie?.prioritizeSkip(to: next.seconds, forward: next > item.currentTime())
                }
                _ = await item.seek(to: next, toleranceBefore: tolerance, toleranceAfter: tolerance)
                guard !Task.isCancelled, player.currentItem === item else { return }
                if next == skipTarget { break }
            }
            if !Task.isCancelled { skipTask = nil }
        }
    }

    /// Absolute scrubs supersede queued skips, including delayed VP8 repeats.
    /// Keep the decoder hints and MPEG recovery used by keyboard skips.
    func seek(to seconds: Double, skipForward: Bool? = nil) {
        guard phase == .ready, seconds.isFinite else { return }
        PlaybackPriority.request()
        if let hevc { hevc.seek(to: seconds); return }
        guard let item = player.currentItem else { return }
        let fromSkip = skipForward != nil
        let resumeRate = scrubRate
        scrubRate = nil
        defer {
            if let resumeRate, resumeRate > 0 { player.rate = resumeRate }
        }
        let ranges = item.seekableTimeRanges.map(\.timeRangeValue)
        let lower = ranges.first?.start.seconds ?? 0
        let upper = ranges.last?.end.seconds ?? item.duration.seconds
        guard lower.isFinite, upper.isFinite, upper >= lower else { return }
        // A reversal can revisit the same destination. The task, not just
        // its target time, must still be current after every suspension.
        skipTask?.cancel()
        if !fromSkip {
            lastMatroskaSeek = nil
            reachedEndTime = nil
        }
        // Preserve skips beyond the opening section until the complete item is ready.
        if preparing, fromSkip, seconds >= upper {
            skipTarget = CMTime(seconds: seconds, preferredTimescale: 60_000)
            return
        }
        let target = CMTime(seconds: min(upper, max(lower, seconds)), preferredTimescale: 60_000)
        let superseding = skipTarget != nil
        skipTarget = target
        // Accumulate every key immediately but submit just the final seek
        // from a batch of input events. No timer delays a single key.
        skipTask = Task { @MainActor [weak self, weak item] in
            guard !Task.isCancelled, let self, let item, player.currentItem === item else { return }
            if fromSkip, itemSource == .decoded(.matroska) {
                // Three overlapping VP8 seeks can advance the AVPlayer clock
                // while leaving the picture frozen. Submit the first immediately.
                // Coalesce only rapid repeats and cap the wait for held keys.
                if let last = lastMatroskaSeek, .now - last.issued < .milliseconds(100) {
                    let position = item.currentTime()
                    let deadline = min(last.issued + .milliseconds(100), .now + .milliseconds(45))
                    do { try await Task.sleep(until: deadline, clock: .continuous) }
                    catch { return }
                    guard !Task.isCancelled, player.currentItem === item else { return }
                    // A timeline drag can supersede a queued repeat. The clock
                    // may also have reached the previous in-flight destination.
                    let current = item.currentTime()
                    let margin = 0.1 + 0.1 * abs(Double(player.rate))
                    guard abs((current - position).seconds) <= margin ||
                          abs((current - last.target).seconds) <= margin else { resetSkips(); return }
                }
                guard player.timeControlStatus != .paused else { resetSkips(); return }
                lastMatroskaSeek = (.now, target)
            }
            let decoded = localMovie?.usesCompatibilityDecoder == true
            if superseding || decoded { item.cancelPendingSeeks() }
            // The clock can block behind a pending seek. Only read it for
            // assets that actually need a directional decoder or cache hint.
            if decoded || skipReadAhead != nil {
                let forward = skipForward ?? (target > item.currentTime())
                skipReadAhead?.didSkip(forward: forward)
                if decoded {
                    warmedAt = nil
                    localMovie?.prioritizeSkip(to: target.seconds, forward: forward)
                }
            }
            if let mpegSkip, let track = stepTrack, target < item.currentTime(), target.seconds > lower {
                await mpegSkip.seek(to: target, lower: lower, in: item, track: track, player: player) {
                    self.skipTarget = $0
                }
            } else {
                _ = await item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard !Task.isCancelled, player.currentItem === item else { return }
            skipTarget = nil
            skipTask = nil
        }
    }

    func captureFrame() async -> CIImage? {
        if let image = hevc?.image { return CIImage(cvPixelBuffer: image) }
        guard hasVideo, let item = player.currentItem else { return nil }
        guard !Task.isCancelled else { return nil }
        let current = item.currentTime()
        guard current.isNumeric else { return nil }
        let time = isAtEnd(item) ? CMTimeMaximum(.zero, current - CMTime(value: 1, timescale: 1000)) : current
        if let capturedFrame, capturedFrame.time == time { return capturedFrame.image }

        // Decode the requested local picture independently. Attaching a second
        // live decoder to each short-lived item can race with CoreMedia teardown.
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let result = try? await generator.image(at: time),
              !Task.isCancelled, player.currentItem === item else { return nil }
        let image = CIImage(cgImage: result.image)
        capturedFrame = (time, image, result.actualTime)
        return image
    }

    func close() {
        stop()
        currentURL = nil
        pendingResume = nil
        resetFileState()
        phase = .empty
    }

    func shutdown() async {
        lastHEVC = nil
        close()
        while let (id, task) = cancelledLoads.first {
            await task.value
            cancelledLoads[id] = nil
        }
    }

    func hasPreparedPicture(for url: URL) -> Bool {
        guard let entry = preparedWatch, entry.asset.url == url, entry.picture != nil,
              entry.stamp == CacheStamp(url) else { return false }
        let preferences = PlaybackPolicy()
        return preferences.delayMS == 0 && entry.checkedRecovery == preferences.allowRemux
    }

    private func prepareNextWatchItem(after item: AVPlayerItem) {
        guard watchTask == nil, !outputInterrupted, itemSource == .original, appliedDelayMS == 0,
              let next = nextWatchFile(), next != currentURL else { return }
        let checkRecovery = policy.allowRemux
        watchTask = Task(priority: .utility) { [weak self, weak item] in
            // Let the active decoder and audio route settle. Holding an arrow
            // cancels this delay before the speculative work starts.
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            guard !Task.isCancelled, let item, self?.player.currentItem === item,
                  self?.nextWatchFile() == next, self?.outputInterrupted == false else { return }
            let prepared = await WatchPreparation.prepare(next, checkRecovery: checkRecovery)
            guard !Task.isCancelled, let self, player.currentItem === item, nextWatchFile() == next,
                  !outputInterrupted else { return }
            preparedWatch = prepared
        }
    }

    private func cancelWatchPreparation() {
        preparedWatch = nil
        if let task = watchTask {
            watchTask = nil
            task.cancel()
            trackCleanup(task)
        }
    }

    private func stop() {
        cancelWatchPreparation()
        lastWatchSelection = nil
        cancelPreviewLoad()
        preparing = false
        if let loadTask {
            self.loadTask = nil
            loadTask.cancel()
            trackCleanup(loadTask)
        }
        localMovie?.close()
        localMovie = nil
        clearPlayer()
        playbackCopy = nil
    }

    private func clearPlayer() {
        prepareWatchSurface?(nil)
        pictureExpiry?.cancel()
        pictureExpiry = nil
        openingPicture = nil
        hevc?.close()
        hevc = nil
        appliedDelayMS = 0
        itemSource = nil
        audioTracks.clearItem()
        subtitles.clearItem()
        capturedFrame = nil
        stepTrack = nil
        mpegSkip = nil
        warmedAt = nil
        resetSkips()
        skipReadAhead?.cancel()
        skipReadAhead = nil
        statusObservation = nil
        failureObservation = nil
        endObservation = nil
        rateObservation = nil
        requestedRate = nil
        reachedEndTime = nil
        if let videoTimeObserver { player.removeTimeObserver(videoTimeObserver); self.videoTimeObserver = nil }
        if player.currentItem != nil {
            // Detach first. Pausing an active item can block the main thread
            // while the audio output drains. Clear the rate on the empty
            // player so the next item still waits for track selection.
            player.replaceCurrentItem(with: nil)
            player.pause()
        }
    }

    private func trackCleanup(_ task: Task<Void, Never>) {
        let id = UUID()
        cancelledLoads[id] = task
        Task { [weak self] in
            await task.value
            self?.cancelledLoads[id] = nil
        }
    }

    func followRename(to url: URL) {
        // An already prepared item owns its open asset. Keep its exact position,
        // tracks and playback rate. Pending jobs, however, still use the old path.
        if phase == .ready, !preparing, itemSource != .recovered, let sourceStamp, CacheStamp(url) == sourceStamp {
            currentURL = url
            mediaProbe?.cancel()
            mediaProbe = nil
        } else {
            let position = hevc?.currentTime ?? player.currentTime().seconds
            let resume = phase == .ready && position.isFinite ? position : pendingResume?.seconds
            let rate = phase == .ready ? (hevc.map { $0.isPlaying ? 1 : 0 } ?? scrubRate ?? requestedRate ?? player.rate) : pendingResume?.rate ?? 0
            open(url, resume: resume)
            pendingResume?.rate = rate
        }
    }

    func open(_ url: URL, resume: Double? = nil, watchNavigation: Bool = false) {
        let selection = ContinuousClock.now
        let browsing = watchNavigation && resume == nil && !MediaQueue.isAudio(url)
        let burst = browsing && phase == .loading &&
            lastWatchSelection.map { selection - $0 < .milliseconds(100) } == true
        let candidate = browsing && preparedWatch?.asset.url == url ? preparedWatch : nil
        outputInterrupted = false
        PlaybackPriority.request(opening: true)
        stop()
        resetFileState()
        currentURL = url
        sourceStamp = CacheStamp(url)
        policy = PlaybackPolicy()
        lastWatchSelection = browsing ? selection : nil
        let warm = candidate.flatMap { entry -> WatchPreparation? in
            guard entry.stamp == sourceStamp, entry.checkedRecovery == policy.allowRemux,
                  policy.delayMS == 0, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
            return entry
        }
        if let picture = warm?.picture {
            openingPicture = picture
            pictureExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.openingPicture = nil
            }
        }
        if !policy.allowRemux || (lastHEVC?.url == url && lastHEVC?.stamp != sourceStamp) {
            lastHEVC = nil
        }
        pendingResume = resume.map { (url, $0, 0) }
        phase = .loading
        // Ordinary steps start immediately. Only coalesce repeated Watch
        // selections while the previous item is still loading.
        loadTask = .immediate { [self] in
            if burst && warm == nil {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard !Task.isCancelled, currentURL == url else { return }
            subtitles.open(url)
            if let warm {
                await play(warm.asset, originalURL: url, source: .original)
                return
            }
            // Avoid repeating the native and remux failures for the same
            // file version. HEVCPlayback still verifies the newly opened
            // descriptor, parses its index and decodes the first picture.
            if let hint = lastHEVC, hint.url == url, hint.stamp == sourceStamp, policy.allowRemux {
                do {
                    let direct = try await HEVCPlayback.prepare(url, stamp: hint.stamp,
                                                               videoOnly: false, delayMS: policy.delayMS)
                    guard !Task.isCancelled, currentURL == url, sourceUnchanged(url) else {
                        direct.close()
                        return
                    }
                    playHEVC(direct, videoOnly: false, handoff: nil)
                    return
                } catch {
                    guard !Task.isCancelled, currentURL == url else { return }
                    lastHEVC = nil
                    guard sourceUnchanged(url) else { return }
                    // Fall through for the normal error and recovery paths.
                }
            }
            do {
                let (asset, recovery) = try await SystemPlaybackEngine.prepare(
                    url, audioOnly: MediaQueue.isAudio(url), recoveryStamp: policy.allowRemux ? sourceStamp : nil,
                    originalSize: sourceStamp?.size ?? 0
                )
                guard !Task.isCancelled, currentURL == url, sourceUnchanged(url) else {
                    recovery?.close()
                    return
                }
                if let recovery {
                    localMovie = recovery
                    routeReason = "Using a corrected H.264 index in memory. The original file is unchanged."
                }
                await play(asset, originalURL: url, source: recovery == nil ? .original : .recovered)
            } catch {
                guard !Task.isCancelled, currentURL == url else { return }
                if case PlaybackError.unavailable = error {
                    phase = .failed(PlaybackError.unavailable.localizedDescription)
                    return
                }
                guard sourceUnchanged(url) else { return }
                guard Self.compatibilityFailure(error) else {
                    phase = .failed(PlaybackError.unavailable.localizedDescription)
                    return
                }
                await tryRepackaging(url)
            }
        }
    }

    /// Access failures and cancellation cannot be fixed by changing the codec.
    static func compatibilityFailure(_ error: Error) -> Bool {
        if case PlaybackError.unsupported = error { return true }
        guard let av = error as? AVError else { return false }
        switch av.code {
        case .fileFormatNotRecognized, .fileFailedToParse, .invalidSourceMedia,
             .decoderNotFound, .operationNotSupportedForAsset, .decodeFailed:
            return true
        default: return false
        }
    }

    func reviewWithoutAudio() {
        guard case .failed = phase, canReviewWithoutAudio, let url = currentURL, sourceUnchanged(url) else { return }
        canReviewWithoutAudio = false
        phase = .loading
        loadTask = Task { await tryRepackaging(url, videoOnly: true) }
    }

    private func tryRepackaging(_ url: URL, videoOnly: Bool = false, handoff: Handoff? = nil) async {
        guard !Task.isCancelled else { return }
        guard !MediaQueue.isAudio(url) else {
            phase = .failed(PlaybackError.unsupportedAudio.localizedDescription)
            return
        }
        do {
            let route = try await ContainerRoute.identify(url)
            try Task.checkCancellation()
            guard sourceUnchanged(url) else { return }
            guard policy.allowRemux else { throw PlaybackError.compatibilityDisabled }
            preparing = true
            phase = .converting
            if let stamp = sourceStamp {
                do {
                    let movie = try await LocalMovie.open(url, stamp: stamp, route: route, videoOnly: videoOnly)
                    try Task.checkCancellation()
                    guard sourceUnchanged(url) else { return }
                    localMovie = movie
                    let asset = try await SystemPlaybackEngine.validate(movie.asset, audioOnly: false)
                    try Task.checkCancellation()
                    guard sourceUnchanged(url) else { return }
                    preparing = false
                    reviewingWithoutAudio = videoOnly
                    let kind = movie.decoderRoute.map(ItemSource.decoded) ?? .repackaged
                    routeReason = videoOnly ? "Video-only review · audio omitted by request" :
                        movie.decoderRoute.map { "On-demand " + $0.decoderName + " decoding" } ??
                        "On-demand playback from the original tracks"
                    phase = .loading
                    await play(asset, originalURL: url, source: kind, handoff: handoff)
                    return
                } catch {
                    guard !Task.isCancelled, sourceUnchanged(url) else { return }
                    let usedDecoder = localMovie?.decoderRoute != nil
                    localMovie?.close()
                    localMovie = nil
                    if route == .matroska, case SystemRemux.UnsupportedTrack.hevc = error {
                        let direct = try await HEVCPlayback.prepare(url, stamp: stamp, videoOnly: videoOnly,
                                                                    delayMS: policy.delayMS)
                        guard !Task.isCancelled, sourceUnchanged(url) else { direct.close(); return }
                        if !videoOnly { lastHEVC = (url, stamp) }
                        playHEVC(direct, videoOnly: videoOnly, handoff: handoff)
                        return
                    }
                    // A decoder failure is terminal. Only layouts supported by
                    // the sequential writer may proceed to a temporary copy.
                    if usedDecoder || route.permitsDecoder(after: error) { throw error }
                    switch error {
                    case AVIContainer.Failure.unsupported, AVIContainer.Failure.legacyCodec,
                         ASFContainer.Failure.unsupportedLayout:
                        break
                    default:
                        guard Self.compatibilityFailure(error) else { throw error }
                    }
                }
            }
            let copy = try PlaybackCopy(route: route)
            playbackCopy = copy
            let source = try await route.prepare(url, copy: copy, videoOnly: videoOnly) { [weak self] kind in
                guard handoff == nil else { return }
                await self?.startPreview(copy, original: url, source: kind, videoOnly: videoOnly)
            }
            try Task.checkCancellation()
            let asset = try await SystemPlaybackEngine.playableAsset(copy.url, audioOnly: false)
            try Task.checkCancellation()
            guard playbackCopy === copy, sourceUnchanged(url) else { return }
            await finishCopy(asset, original: url, source: source, videoOnly: videoOnly, handoff: handoff)
        } catch {
            guard !Task.isCancelled, sourceUnchanged(url) else { return }
            cancelPreviewLoad()
            clearPlayer()
            playbackCopy = nil
            reviewingWithoutAudio = false
            routeReason = nil
            let audioFailure: Bool
            switch error {
            case ASFContainer.Failure.unsupportedAudio, SystemRemux.UnsupportedTrack.audio(_):
                audioFailure = !videoOnly
            default:
                audioFailure = false
            }
            if audioFailure {
                let playable = await checkSilentPicture(url, asf: error is ASFContainer.Failure)
                guard !Task.isCancelled, sourceUnchanged(url) else { return }
                canReviewWithoutAudio = playable
                if !playable {
                    preparing = false
                    phase = .failed("The audio is unsupported and the picture could not be opened separately. Try an MP4 copy with H.264 video and AAC audio.")
                    return
                }
            }
            preparing = false
            if let failure = error as? CocoaError, failure.code == .fileWriteOutOfSpace {
                phase = .failed("There is not enough space for a temporary playback copy. Free some disk space and reopen the file.")
            } else if videoOnly {
                phase = .failed("The picture could not play even without audio. Try an MP4 copy with H.264 video and AAC audio.")
            } else {
                phase = .failed((error as? LocalizedError)?.errorDescription ?? PlaybackError.unsupported.localizedDescription)
            }
        }
    }

    private func playHEVC(_ direct: HEVCPlayback, videoOnly: Bool, handoff: Handoff?) {
        let resume = pendingResume
        pendingResume = nil
        direct.volume = player.volume
        direct.muted = player.isMuted
        direct.onFailure = { [weak self, weak direct] error in
            guard let self, let direct, hevc === direct else { return }
            clearPlayer()
            if case SystemRemux.UnsupportedTrack.audio = error { canReviewWithoutAudio = true }
            phase = .failed((error as? LocalizedError)?.errorDescription ?? PlaybackError.unsupported.localizedDescription)
        }
        subtitles.externalTime = { [weak direct] in direct?.currentTime }
        direct.onFrame = { [weak self] in self?.subtitles.refresh() }
        hevc = direct
        itemSource = .hevc
        routeReason = ItemSource.hevc.label
        preparing = false
        reviewingWithoutAudio = videoOnly
        appliedDelayMS = direct.hasAudio ? policy.delayMS : 0
        if let time = handoff?.time.seconds ?? resume?.seconds, time > 0, time < direct.duration {
            direct.seek(to: time)
        }
        phase = .ready
        let autoplay = shouldAutoplay() && !UserDefaults.standard.bool(forKey: PlayerPreferences.startPaused)
        if !outputInterrupted, (handoff?.rate ?? resume?.rate).map({ $0 != 0 }) ?? autoplay { direct.toggle() }
    }

    /// Never offer silent review for an audio error alone. Verify an actual
    /// picture first, without starting playback or generating a complete copy.
    private func checkSilentPicture(_ url: URL, asf: Bool) async -> Bool {
        guard let sourceStamp, !Task.isCancelled else { return false }
        do {
            let movie: LocalMovie?
            let prefix: PlaybackCopy?
            let asset: AVURLAsset
            if asf {
                // ASF AVC needs length-prefixed samples. Reuse its writer for
                // the first complete picture, limiting input to 8 MiB.
                let copy = try PlaybackCopy(route: .asf)
                try await ASFContainer.copy(url, to: copy.url, videoOnly: true, firstPictureOnly: true)
                asset = try await SystemPlaybackEngine.playableAsset(copy.url, audioOnly: false)
                prefix = copy
                movie = nil
            } else {
                let input: LocalMovie
                do {
                    input = try await LocalMovie.open(url, stamp: sourceStamp, route: .matroska, videoOnly: true)
                } catch SystemRemux.UnsupportedTrack.hevc {
                    let direct = try await HEVCPlayback.prepare(url, stamp: sourceStamp, videoOnly: true)
                    direct.close()
                    return !Task.isCancelled
                }
                asset = try await SystemPlaybackEngine.validate(input.asset, audioOnly: false)
                prefix = nil
                movie = input
            }
            defer { movie?.close(); withExtendedLifetime(prefix) {} }
            try Task.checkCancellation()
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 160, height: 90)
            _ = try await generator.image(at: .zero)
            return !Task.isCancelled
        } catch { return false }
    }

    private func startPreview(_ copy: PlaybackCopy, original: URL, source: ItemSource, videoOnly: Bool) {
        guard playbackCopy === copy, preparing, pendingResume == nil, !Task.isCancelled else { return }
        // The writer can continue as soon as the independent prefix has been published.
        previewLoad = Task {
            guard let asset = try? await SystemPlaybackEngine.playableAsset(copy.previewURL, audioOnly: false),
                  !Task.isCancelled, playbackCopy === copy, preparing else { return }
            reviewingWithoutAudio = videoOnly
            routeReason = "Opening section · preparing the rest of the file"
            await play(asset, originalURL: original, source: source)
        }
    }

    private func cancelPreviewLoad() {
        if let job = previewLoad {
            previewLoad = nil
            job.cancel()
            trackCleanup(job)
        }
    }

    private struct Handoff: Sendable {
        let time: CMTime
        let rate: Float
    }

    private func finishCopy(_ asset: AVURLAsset, original: URL, source: ItemSource, videoOnly: Bool, handoff: Handoff?) async {
        cancelPreviewLoad()
        var handoff = handoff
        if let preview = player.currentItem {
            if phase == .ready {
                let position = skipTarget ?? preview.currentTime()
                let speed = scrubRate ?? (reachedEndTime != nil && isAtEnd(preview) ? player.defaultRate : player.rate)
                if position.isNumeric { handoff = Handoff(time: position, rate: speed) }
            }
            clearPlayer()
        }
        mediaProbe?.cancel()
        mediaProbe = nil
        mediaInfo = nil
        reviewingWithoutAudio = videoOnly
        routeReason = videoOnly ? "Video-only review · audio omitted by request" : source.label
        preparing = false
        phase = .loading
        await play(asset, originalURL: original, source: source, handoff: handoff)
    }

    private func sourceUnchanged(_ url: URL) -> Bool {
        guard let sourceStamp, CacheStamp(url) == sourceStamp else {
            stop()
            resetFileState()
            phase = .failed("The file changed or is no longer available. Open it again.")
            return false
        }
        return true
    }

    private func resetFileState() {
        canReviewWithoutAudio = false
        reviewingWithoutAudio = false
        sourceStamp = nil
        routeReason = nil
        if let mediaProbe {
            mediaProbe.cancel()
            trackCleanup(Task { _ = await mediaProbe.value })
            self.mediaProbe = nil
        }
        subtitles.reset()
        audioTracks.resetSelection()
        mediaInfo = nil
    }

    private func play(_ asset: AVURLAsset, originalURL: URL, source: ItemSource, handoff: Handoff? = nil) async {
        let delay = policy.delayMS
        var selected: AVAsset = asset
        if delay != 0, !MediaQueue.isAudio(originalURL),
           let adjusted = try? await AudioOffset.composition(asset, milliseconds: delay) {
            guard !Task.isCancelled else { return }
            appliedDelayMS = delay
            selected = adjusted
        }
        guard !Task.isCancelled, currentURL == originalURL, sourceUnchanged(originalURL) else { return }
        itemSource = source
        let item = AVPlayerItem(asset: selected)
        if let localMovie {
            item.preferredForwardBufferDuration = localMovie.usesCompatibilityDecoder ? 0.15 : 1.0
        }
        endObservation = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .sink { @Sendable [weak self, weak item] _ in
                guard let item else { return }
                let time = item.currentTime()
                Task { @MainActor in
                    guard let self, self.player.currentItem === item, time.isNumeric else { return }
                    self.reachedEndTime = time
                }
            }
        failureObservation = NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .sink { @Sendable [weak self, weak item] notification in
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                Task { @MainActor in
                    guard let self, let item else { return }
                    self.handleFailure(item, source: source, error: error ?? item.error)
                }
            }
        if source == .original || source == .recovered {
            // An item failure can halt AVPlayer before it sends its failure
            // notification. Retain the requested rate, including an explicit pause.
            let rateReasonKey = AVPlayer.rateDidChangeReasonKey
            rateObservation = NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification, object: player)
                .sink { @Sendable [weak self, weak item] note in
                    guard let reason = note.userInfo?[rateReasonKey] as? AVPlayer.RateDidChangeReason,
                          reason == .setRateCalled, let player = note.object as? AVPlayer else { return }
                    let rate = player.rate
                    Task { @MainActor in
                        guard let self, let item, self.player.currentItem === item else { return }
                        self.requestedRate = rate
                    }
                }
        }
        statusObservation = item.observe(\.status, options: [.new]) { @Sendable [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    let resume = self.pendingResume
                    if let handoff {
                        let target = item.duration.isNumeric ? min(handoff.time, item.duration) : handoff.time
                        await item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                        guard self.player.currentItem === item else { return }
                    } else if let resume, resume.file == originalURL {
                        let duration = self.mediaInfo?.duration ?? item.duration.seconds
                        if resume.seconds > 0, duration > resume.seconds {
                            let target = CMTime(seconds: resume.seconds, preferredTimescale: 600)
                            await item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                            guard self.player.currentItem === item else { return }
                        }
                    }
                    await self.configureTracks(for: item, source: source)
                    guard self.player.currentItem === item else { return }
                    self.pendingResume = nil
                    self.phase = .ready
                    guard !self.outputInterrupted else { return }
                    if handoff == nil, resume == nil, !MediaQueue.isAudio(originalURL) {
                        self.prepareNextWatchItem(after: item)
                    }
                    if let handoff {
                        if handoff.rate != 0 { self.player.playImmediately(atRate: handoff.rate) }
                    } else if let resume {
                        if resume.rate != 0 { self.player.playImmediately(atRate: resume.rate) }
                    } else if self.shouldAutoplay() && !UserDefaults.standard.bool(forKey: PlayerPreferences.startPaused) {
                        self.player.play()
                    }
                case .failed:
                    self.handleFailure(item, source: source, error: item.error)
                default: break
                }
            }
        }
        let isVideo = !MediaQueue.isAudio(originalURL)
        if source == .original, isVideo, appliedDelayMS == 0, let stamp = sourceStamp {
            skipReadAhead = SkipReadAhead(asset: asset, stamp: stamp)
        }
        if isVideo, source == .original, appliedDelayMS == 0 { prepareWatchSurface?(item) }
        player.replaceCurrentItem(with: item)
        if isVideo {
            videoTimeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.subtitles.refresh()
                    guard self.skipTarget == nil, self.player.timeControlStatus == .playing else { return }
                    if let movie = self.localMovie, movie.usesCompatibilityDecoder {
                        let time = item.currentTime().seconds
                        if time.isFinite, self.warmedAt.map({ abs(time - $0) >= 0.5 }) ?? true {
                            self.warmedAt = time
                            movie.warmSkips(from: time, interval: Double(PlayerPreferences.skipSeconds))
                        }
                    } else if let hints = self.skipReadAhead, hints.isPredicting {
                        hints.warm(at: item.currentTime().seconds, duration: item.duration.seconds,
                                   interval: Double(PlayerPreferences.skipSeconds))
                    }
                }
            }
            subtitles.observeTimeJumps(of: item)
        }
    }

    private func handleFailure(_ item: AVPlayerItem, source: ItemSource, error: Error?) {
        guard player.currentItem === item, let currentURL, sourceUnchanged(currentURL) else { return }
        if preparing, source != .original {
            // A prefix that the system cannot display must not cancel the full copy.
            clearPlayer()
            phase = .converting
            return
        }
        let position = skipTarget ?? item.currentTime()
        let handoff = phase == .ready && position.isNumeric ?
            Handoff(time: position, rate: scrubRate ?? requestedRate ?? player.rate) : nil
        stop()
        if source == .recovered {
            // A virtual asset can pass validation but fail in AVPlayer. Keep
            // the playable portion of the original and never retry recovery.
            routeReason = nil
            mediaProbe?.cancel()
            mediaProbe = nil
            mediaInfo = nil
            phase = .loading
            loadTask = Task {
                let asset = try? await SystemPlaybackEngine.playableAsset(currentURL, audioOnly: false)
                guard !Task.isCancelled, self.currentURL == currentURL, sourceUnchanged(currentURL) else { return }
                guard let asset else {
                    phase = .failed(PlaybackError.unsupported.localizedDescription)
                    return
                }
                await play(asset, originalURL: currentURL, source: .original, handoff: handoff)
            }
            return
        }
        // Only an original item can enter this branch. Removing its observers
        // and checking item identity also coalesces status + notification failures.
        guard source == .original, let error, Self.compatibilityFailure(error) else {
            phase = .failed(PlaybackError.unsupported.localizedDescription)
            return
        }
        mediaProbe?.cancel()
        mediaProbe = nil
        mediaInfo = nil
        phase = .loading
        loadTask = Task { await tryRepackaging(currentURL, handoff: handoff) }
    }
}
