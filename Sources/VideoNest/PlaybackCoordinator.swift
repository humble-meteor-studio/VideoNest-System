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
    private var currentURL: URL?
    private var pendingResume: (file: URL, seconds: Double)?
    private var hasVideo: Bool { phase == .ready && currentURL.map { !MediaQueue.isAudio($0) } == true }

    enum Phase: Equatable {
        case empty, loading, converting, cancelled, ready, failed(String)
    }

    enum ItemSource: Sendable {
        case original, repackaged

        var label: String {
            switch self {
            case .original: "Direct from original file"
            case .repackaged: "Remuxed without re-encoding"
            }
        }
    }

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
    private var policy = PlaybackPolicy()
    private var previewLoad: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var cancelledLoads: [UUID: Task<Void, Never>] = [:]
    private var statusObservation: NSKeyValueObservation?
    private var failureObservation: AnyCancellable?
    private var endObservation: AnyCancellable?
    private var reachedEndTime: CMTime?
    @Published private(set) var canReviewWithoutAudio = false
    @Published private(set) var reviewingWithoutAudio = false
    private(set) var localMovie: LocalMovie?
    private var playbackCopy: PlaybackCopy?
    private(set) var capturedFrame: (time: CMTime, image: CIImage, presentationTime: CMTime?)?
    private var stepTrack: AVAssetTrack?
    private var skipTarget: CMTime?
    private var mpegPreroll = false
    private var videoTimeObserver: Any?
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
                mpegPreroll = codec == kCMVideoCodecType_MPEG1Video || codec == kCMVideoCodecType_MPEG2Video
            }
        }
        guard player.currentItem === item else { return }
        await audioTracks.configure(for: item)
        guard player.currentItem === item else { return }
        await subtitles.configureNativeTracks(for: item, repackaged: source == .repackaged)
    }

    func togglePlaying() {
        guard phase == .ready, let item = player.currentItem else { return }
        if player.timeControlStatus == .paused {
            if isAtEnd(item) {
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
        guard phase == .ready, player.timeControlStatus == .paused, let item = player.currentItem,
              let file = currentURL, !MediaQueue.isAudio(file) else { return false }
        return offset > 0 ? item.canStepForward : item.canStepBackward
    }

    func stepFrame(_ offset: Int, whileHeld: (() -> Bool)? = nil) {
        guard canStepFrame(offset), let item = player.currentItem else { return }
        if whileHeld?() != false {
            skipTarget = nil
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

    func skip(_ seconds: Double) {
        guard phase == .ready, player.timeControlStatus != .paused, let item = player.currentItem else { return }
        let time = (skipTarget ?? item.currentTime()).seconds
        guard time.isFinite else { return }
        let ranges = item.seekableTimeRanges.map(\.timeRangeValue)
        let lower = ranges.first?.start.seconds ?? 0
        let upper = ranges.last?.end.seconds ?? item.duration.seconds
        guard lower.isFinite, upper.isFinite, upper >= lower else { return }
        // Preserve skips beyond the opening section until the complete item is ready.
        if preparing, time + seconds >= upper {
            skipTarget = CMTime(seconds: time + seconds, preferredTimescale: 60_000)
            return
        }
        let target = CMTime(seconds: min(upper, max(lower, time + seconds)), preferredTimescale: 60_000)
        skipTarget = target
        // Some MPEG-1/2 streams advance the clock but return no pictures
        // after a backward jump into a GOP. Prime the decoder from an earlier
        // sample, then request the exact time. Never walk the entire track.
        if mpegPreroll, target < item.currentTime(), target.seconds > lower,
           let cursor = stepTrack?.makeSampleCursor(presentationTimeStamp: target) {
            for _ in 0..<48 {
                if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue ||
                    cursor.stepInPresentationOrder(byCount: -1) != -1 { break }
            }
            let start = cursor.presentationTimeStamp
            if start.isNumeric, start.seconds >= lower, start < target {
                item.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] finished in
                    Task { @MainActor in
                        guard let self, let item, self.player.currentItem === item, self.skipTarget == target else { return }
                        guard finished else { self.skipTarget = nil; return }
                        self.finishSkip(to: target, in: item)
                    }
                }
                return
            }
        }
        finishSkip(to: target, in: item)
    }

    private func finishSkip(to target: CMTime, in item: AVPlayerItem) {
        item.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item, self.skipTarget == target else { return }
                self.skipTarget = nil
            }
        }
    }

    func captureFrame() async -> CIImage? {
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
        close()
        while let (id, task) = cancelledLoads.first {
            await task.value
            cancelledLoads[id] = nil
        }
    }

    private func stop() {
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
        appliedDelayMS = 0
        itemSource = nil
        audioTracks.clearItem()
        subtitles.clearItem()
        capturedFrame = nil
        stepTrack = nil
        mpegPreroll = false
        skipTarget = nil
        statusObservation = nil
        failureObservation = nil
        endObservation = nil
        reachedEndTime = nil
        if let videoTimeObserver { player.removeTimeObserver(videoTimeObserver); self.videoTimeObserver = nil }
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func trackCleanup(_ task: Task<Void, Never>) {
        let id = UUID()
        cancelledLoads[id] = task
        Task { [weak self] in
            await task.value
            self?.cancelledLoads[id] = nil
        }
    }

    func open(_ url: URL, resume: Double? = nil) {
        stop()
        resetFileState()
        currentURL = url
        sourceStamp = CacheStamp(url)
        policy = PlaybackPolicy()
        pendingResume = resume.map { (url, $0) }
        subtitles.open(url)
        phase = .loading
        loadTask = Task {
            guard !Task.isCancelled, currentURL == url else { return }
            guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else {
                phase = .failed(PlaybackError.unavailable.localizedDescription)
                return
            }
            if (sourceStamp?.size ?? 0) >= 1_000_000_000 || url.pathExtension.lowercased() == "avi",
               await AVIContainer.hasContinuation(url) {
                guard !Task.isCancelled, sourceUnchanged(url) else { return }
                await tryRepackaging(url)
                return
            }
            do {
                let asset = try await SystemPlaybackEngine.playableAsset(url, audioOnly: MediaQueue.isAudio(url))
                try Task.checkCancellation()
                guard sourceUnchanged(url) else { return }
                await play(asset, originalURL: url, source: .original)
            } catch {
                guard !Task.isCancelled, sourceUnchanged(url) else { return }
                await tryRepackaging(url)
            }
        }
    }

    func reviewWithoutAudio() {
        guard case .failed = phase, canReviewWithoutAudio, let url = currentURL, sourceUnchanged(url) else { return }
        canReviewWithoutAudio = false
        phase = .loading
        loadTask = Task { await tryRepackaging(url, videoOnly: true) }
    }

    private func tryRepackaging(_ url: URL, videoOnly: Bool = false) async {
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
                    if let movie = try await LocalMovie.open(url, stamp: stamp, route: route, videoOnly: videoOnly) {
                        try Task.checkCancellation()
                        guard sourceUnchanged(url) else { return }
                        localMovie = movie
                        let asset = try await SystemPlaybackEngine.validate(movie.asset, audioOnly: false)
                        try Task.checkCancellation()
                        guard sourceUnchanged(url) else { return }
                        preparing = false
                        reviewingWithoutAudio = videoOnly
                        let kind = ItemSource.repackaged
                        routeReason = videoOnly ? "Video-only review · audio omitted by request" :
                            "On-demand playback from the original tracks"
                        phase = .loading
                        await play(asset, originalURL: url, source: kind)
                        return
                    }
                } catch {
                    guard !Task.isCancelled, sourceUnchanged(url) else { return }
                    localMovie?.close()
                    localMovie = nil
                    // Both Matroska paths use the same track policy. Retrying a
                    // rejected codec would create a temporary copy for no benefit.
                    if error is SystemRemux.UnsupportedTrack { throw error }
                    // Layouts requiring payload conversion retain the copy path.
                }
            }
            let copy = try PlaybackCopy(route: route)
            playbackCopy = copy
            let source = try await route.prepare(url, copy: copy, videoOnly: videoOnly) { [weak self] kind in
                await self?.startPreview(copy, original: url, source: kind, videoOnly: videoOnly)
            }
            try Task.checkCancellation()
            let asset = try await SystemPlaybackEngine.playableAsset(copy.url, audioOnly: false)
            try Task.checkCancellation()
            guard playbackCopy === copy, sourceUnchanged(url) else { return }
            await finishCopy(asset, original: url, source: source, videoOnly: videoOnly)
        } catch {
            guard !Task.isCancelled, sourceUnchanged(url) else { return }
            cancelPreviewLoad()
            clearPlayer()
            playbackCopy = nil
            preparing = false
            reviewingWithoutAudio = false
            routeReason = nil
            switch error {
            case ASFContainer.Failure.unsupportedAudio, SystemRemux.UnsupportedTrack.audio(_):
                canReviewWithoutAudio = !videoOnly
            default:
                canReviewWithoutAudio = false
            }
            if let failure = error as? CocoaError, failure.code == .fileWriteOutOfSpace {
                phase = .failed("There is not enough space for a temporary playback copy. Free some disk space and reopen the file.")
            } else if videoOnly {
                phase = .failed("The picture could not play even without audio. Try an MP4 copy with H.264 video and AAC audio.")
            } else {
                phase = .failed((error as? LocalizedError)?.errorDescription ?? PlaybackError.unsupported.localizedDescription)
            }
        }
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

    private func finishCopy(_ asset: AVURLAsset, original: URL, source: ItemSource, videoOnly: Bool) async {
        cancelPreviewLoad()
        var handoff: Handoff?
        if let preview = player.currentItem {
            if phase == .ready {
                let position = skipTarget ?? preview.currentTime()
                let speed = reachedEndTime != nil && isAtEnd(preview) ? player.defaultRate : player.rate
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
        if localMovie != nil { item.preferredForwardBufferDuration = 1.0 }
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
            .sink { @Sendable [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item else { return }
                    self.handleFailure(item, originalURL: originalURL, source: source)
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
                    if let handoff {
                        if handoff.rate != 0 { self.player.playImmediately(atRate: handoff.rate) }
                    } else if resume == nil && self.shouldAutoplay() && !UserDefaults.standard.bool(forKey: PlayerPreferences.startPaused) {
                        self.player.play()
                    }
                case .failed:
                    self.handleFailure(item, originalURL: originalURL, source: source)
                default: break
                }
            }
        }
        let isVideo = !MediaQueue.isAudio(originalURL)
        player.replaceCurrentItem(with: item)
        if isVideo {
            videoTimeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.subtitles.refresh()
                }
            }
            subtitles.observeTimeJumps(of: item)
        }
    }

    private func handleFailure(_ item: AVPlayerItem, originalURL: URL, source: ItemSource) {
        guard player.currentItem === item, sourceUnchanged(originalURL) else { return }
        if preparing, source != .original {
            // A prefix that the system cannot display must not cancel the full copy.
            clearPlayer()
            phase = .converting
            return
        }
        stop()
        if source == .original {
            loadTask = Task { await tryRepackaging(originalURL) }
        } else {
            phase = .failed(PlaybackError.unsupported.localizedDescription)
        }
    }
}
