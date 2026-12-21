// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine

/// An independent, read-only transport. Neither preview participates in the
/// playback queue, resume history, automatic advancement or recovery pipeline.
@MainActor
final class DuplicateComparisonPlayer: ObservableObject {
    struct Side {
        let url: URL
        let stamp: CacheStamp
        let info: MediaInfo
        let player: AVPlayer
        let track: AVAssetTrack?
        let duration: Double
        var start: Double

        func time(_ seconds: Double) -> CMTime {
            CMTime(seconds: start + seconds, preferredTimescale: 1_000_000_000)
        }
    }

    @Published private(set) var sides: [Side] = []
    @Published private(set) var loading = false
    @Published private(set) var failure: String?
    @Published private(set) var duration = 0.0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var audio: URL?
    @Published private(set) var focus: URL?
    @Published private(set) var solo = false
    private(set) var stamps = [URL: CacheStamp]()
    private var urls: [URL] = []
    // Side slots follow the requested pair, even when A failed to decode.
    func displaySlot(for url: URL) -> Int? { urls.firstIndex(of: url) }
    private var generation = UUID()
    private var request = UUID()
    private var pending = 0
    private var dragging = false
    private var monitor: Task<Void, Never>?
    private var lastCorrection: ContinuousClock.Instant?
    private var failures = Set<AnyCancellable>()

    var ready: Bool { duration > 0 && failure == nil }

    func presents(_ file: URL, in pair: [DuplicateFile]) -> Bool {
        !loading && pair.map(\.url) == urls && stamps[file] != nil && (!solo || focus == file)
    }

    func stop() {
        generation = UUID()
        pause()
        failures.removeAll()
        for side in sides { side.player.replaceCurrentItem(with: nil) }
        sides = []
        stamps = [:]
        urls = []
        focus = nil
        audio = nil
        solo = false
        loading = false
        dragging = false
        position = 0
        duration = 0
        failure = nil
    }

    func load(_ files: [DuplicateFile], offsets: [URL: Double], selected: URL?) async {
        guard !Task.isCancelled else { return }
        // Cycling through a group of three or more replaces only B. Keep
        // the same frame of A if it falls in the new shared interval.
        let sameGroup = files.count == 2 && urls.count == 2 && files.first?.url == urls.first
        let single = sameGroup && solo
        let muted = sameGroup && audio == nil && sides.contains { !$0.info.audioTracks.isEmpty }
        let anchor = sameGroup ? sides.first { $0.url == urls.first }.map { $0.start + current } : nil
        stop()
        let id = generation
        urls = files.map(\.url)
        focus = selected.flatMap { urls.contains($0) ? $0 : nil } ?? urls.first
        solo = single
        loading = true
        var prepared = [Side]()
        var validated = [URL: CacheStamp]()
        for file in files {
            if let stamp = await Self.snapshot(file) {
                validated[file.url] = stamp
                if let side = try? await Self.prepare(file, stamp: stamp, offset: offsets[file.url] ?? 0) {
                    prepared.append(side)
                }
            }
            guard !Task.isCancelled, generation == id else { return }
        }
        stamps = validated
        loading = false
        guard !prepared.isEmpty else { return }

        // File time = reference time + offset. Rebase the intersection to
        // zero, including when neither side is the original reference file.
        let origin = -(prepared.map(\.start).min() ?? 0)
        for i in prepared.indices { prepared[i].start += origin }
        sides = prepared
        let length = prepared.map { $0.duration - $0.start }.min() ?? 0
        guard length > 0 else { failure = "No shared playback interval."; return }
        duration = length
        for side in prepared {
            guard let item = side.player.currentItem else { continue }
            item.forwardPlaybackEndTime = side.time(length)
            NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.fail()
                    }
                }
                .store(in: &failures)
        }
        let audible = prepared.filter { !$0.info.audioTracks.isEmpty }
        if !muted { listen(to: (audible.first { $0.url == focus } ?? audible.first)?.url) }
        if let anchor, let reference = prepared.first(where: { $0.url == urls.first }) {
            seek(to: anchor - reference.start)
        } else {
            seek(to: 0)
        }
    }

    @concurrent private static func snapshot(_ file: DuplicateFile) async -> CacheStamp? {
        file.unchanged ? CacheStamp(file.url) : nil
    }

    private static func prepare(_ file: DuplicateFile, stamp: CacheStamp, offset: Double) async throws -> Side? {
        let info = try await SystemInspector.inspect(file.url)
        let header = try await SystemInspector.playbackHeader(file.url).header
        guard await snapshot(file) == stamp else { return nil }
        let asset = SystemInspector.asset(file.url, header: header)
        _ = try await SystemPlaybackEngine.validate(asset, audioOnly: false)
        guard abs(offset) < Double(Int32.max), let duration = info.duration, duration < Double(Int32.max),
              let video = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let canStep = (try? await video.load(.canProvideSampleCursors)) == true
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        player.allowsExternalPlayback = false
        player.isMuted = true
        // A decoder may never finish preparing a damaged clip. Keep the
        // other preview usable and let navigation cancel this wait promptly.
        let deadline = ContinuousClock.now + .seconds(5)
        while item.status == .unknown && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard item.status == .readyToPlay, await snapshot(file) == stamp else { return nil }
        return Side(url: file.url, stamp: stamp, info: info, player: player, track: canStep ? video : nil,
                    duration: duration, start: offset)
    }

    func select(_ url: URL) {
        if urls.contains(url) { focus = url }
    }

    func show(_ url: URL?) {
        solo = url != nil
        if let url { select(url) }
    }

    func switchSide() {
        guard urls.count == 2 else { return }
        show(urls.first { $0 != focus })
    }

    func listen(to url: URL?) {
        let source = sides.first { $0.url == url && !$0.info.audioTracks.isEmpty }
        for side in sides { side.player.isMuted = true }
        source?.player.isMuted = false
        audio = source?.url
    }

    private func pause() {
        playing = false
        lastCorrection = nil
        monitor?.cancel()
        monitor = nil
        request = UUID()
        pending = 0
        for side in sides { side.player.pause() }
    }

    private func fail() {
        pause()
        failure = "Preview interrupted. Open in Player to review."
    }

    func togglePlayback() {
        guard ready, !dragging else { return }
        if playing {
            let time = current
            pause()
            seek(to: time)
        } else {
            playing = true
            seek(to: position >= duration ? 0 : position)
        }
    }

    private var current: Double {
        guard monitor != nil, let first = sides.first else { return position }
        let seconds = first.player.currentTime().seconds - first.start
        return seconds.isFinite ? min(duration, max(0, seconds)) : position
    }

    func skip(_ seconds: Double) {
        guard seconds.isFinite else { return }
        seek(to: current + seconds)
    }

    func step(_ count: Int) {
        guard ready, let side = sides.first(where: { $0.url == focus }) ?? sides.first else { return }
        let time = current
        pause()
        if let cursor = side.track?.makeSampleCursor(presentationTimeStamp: side.time(time)),
           cursor.stepInPresentationOrder(byCount: Int64(count)) == Int64(count) {
            seek(to: cursor.presentationTimeStamp.seconds - side.start)
        } else {
            let fps = side.info.videoTracks.first?.frameRate ?? 30
            seek(to: time + Double(count) / fps)
        }
    }

    func beginScrub() -> PreviewScrub? {
        guard ready, !dragging else { return nil }
        let id = generation
        let session = PreviewScrub(current,bounds:0...duration,present:{ [weak self] time, final in
            guard let self, self.generation == id, self.dragging else { return }
            if final { self.position = time }
            else if self.pending == 0 { self.seek(to:time) }
        }, end:{ [weak self] allow in
            guard let self, self.generation == id else { return }
            if !allow { self.playing = false }
            self.scrub(false)
        })
        if session != nil { scrub(true) }
        return session
    }

    func scrub(_ active: Bool) {
        guard ready, active != dragging else { return }
        dragging = active
        seek(to: current)
    }

    func seek(to seconds: Double) {
        guard ready, seconds.isFinite else { return }
        monitor?.cancel()
        monitor = nil
        position = min(duration, max(0, seconds))
        let id = UUID()
        request = id
        pending = sides.count
        let tolerance = dragging ? CMTime(value: 1, timescale: 15) : .zero
        for side in sides {
            side.player.pause()
            side.player.seek(to: side.time(position), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] ok in
                Task { @MainActor in
                    guard let self, self.request == id else { return }
                    guard ok else { self.fail(); return }
                    self.pending -= 1
                    if self.pending == 0 && self.playing && !self.dragging { self.start() }
                }
            }
        }
    }

    // Sample both timebases at one instant. Sequential currentTime() calls
    // also measure any time the main thread spent waiting between reads.
    private func correctDrift() {
        guard sides.count == 2, let a = sides[0].player.currentItem?.timebase,
              let b = sides[1].player.currentItem?.timebase else { return }
        let clock = CMClockGetHostTimeClock()
        let now = CMClockGetTime(clock)
        let left = CMSyncConvertTime(now, from: clock, to: a).seconds - sides[0].start
        let right = CMSyncConvertTime(now, from: clock, to: b).seconds - sides[1].start
        guard abs(left - right) > 0.020 else { return }
        // If a decoder cannot keep up, leave both pictures aligned and
        // paused instead of repeatedly restarting and interrupting audio.
        let repeated = lastCorrection.map { $0.duration(to: .now) < .seconds(1) } ?? false
        if repeated { pause() } else { lastCorrection = .now }
        seek(to: left)
    }

    // Only the most recent seek can restart playback. Both clocks are
    // anchored to one host time, even while a side is visually hidden.
    private func start() {
        guard position < duration else { pause(); return }
        let host = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(value: 1, timescale: 16)
        for side in sides {
            side.player.setRate(1, time: side.time(position), atHostTime: host)
        }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(66)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.position = self.current
                if self.sides.contains(where: { $0.player.currentItem?.status == .failed }) {
                    self.fail()
                } else if self.position >= self.duration || self.sides.contains(where: { $0.player.rate == 0 }) {
                    let end = self.duration - self.position < 0.1
                    self.pause()
                    self.seek(to: end ? self.duration : self.position)
                } else {
                    self.correctDrift()
                }
            }
        }
    }
}
