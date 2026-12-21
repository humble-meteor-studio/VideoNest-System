// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import Combine

@MainActor final class SourceMonitor: ObservableObject {
    @Published private(set) var source: NLESource?
    @Published private(set) var input: Int64 = 0
    @Published private(set) var output: Int64 = 0
    @Published private(set) var position: Int64 = 0
    @Published private(set) var hasAudio = false
    @Published private(set) var ready = false
    @Published private(set) var playing = false
    @Published private(set) var error: String?
    @Published private(set) var image: NSImage?
    @Published private(set) var openID = UUID()
    @Published private(set) var shot: NLEShot?
    @Published private(set) var comparing = false
    @Published private(set) var proposal: Result<Range<Int64>, Error>?
    let player = AVPlayer()
    private var loader: Task<Void, Never>?
    private var verifiedIdentity: [Int64]?

    func beginComparison(_ target: NLEShot) {
        close()
        shot = target
        comparing = true
        openID = UUID()
    }

    /// The caller checks the revision and selection again after each suspension.
    /// A superseded load must never seek the new player's item, even if the
    /// same original is being used by two different edits.
    func open(_ item: NLESource, target: NLEShot? = nil, match: Int64? = nil,
              marks: Range<Int64>? = nil, current: @escaping @MainActor () -> Bool = { true }) {
        close()
        let request = UUID()
        openID = request
        source = item
        shot = target
        comparing = target != nil && match == nil
        input = marks?.lowerBound ?? 0
        output = marks?.upperBound ?? limit
        loader = Task {
            @MainActor func check() throws {
                try Task.checkCancellation()
                guard openID == request, source == item else { throw CancellationError() }
                guard current() else { throw NLEShot.Issue("Project changed. Select the shot again.") }
            }
            do {
                guard let identity = NLEImport.identity(item.url) else {
                    throw NLEShot.Issue("Original unavailable. Relink it in Media.")
                }
                try await NLEMedia.verify(item)
                try check()
                if item.isStill == true {
                    guard let still = NSImage(contentsOf: item.url) else { throw NLEImport.Failure.invalidMedia }
                    image = still
                } else {
                    let asset = NLEImport.restrictedAsset(item.url)
                    let audio = try await asset.loadTracks(withMediaType: .audio)
                    try check()
                    hasAudio = !audio.isEmpty
                    let playback = AVPlayerItem(asset: asset)
                    player.replaceCurrentItem(with: playback)
                    if let pts = match ?? item.presentationTime(at: input) ?? item.presentationTimes.first ?? (item.audioOnly == true && input > 0 ? input : nil) {
                        let time = CMTime(value: pts, timescale: CMTimeScale(NLETime.scale))
                        let sought = await playback.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                        try check()
                        guard sought, player.currentItem === playback, match == nil || item.id == target?.original.id
                        else { throw NLEImport.Failure.invalidMedia }
                        position = pts
                        // Ordinary Source playback can use AVPlayer if a
                        // separate poster cannot be decoded. Shot comparison
                        // and Match Frame require a verifiable picture.
                        let frame: CGImage?
                        if target == nil { frame = try? await Self.picture(item.url, at: time) }
                        else { frame = try await Self.picture(item.url, at: time) }
                        try check()
                        if let frame { image = NSImage(cgImage: frame, size: .zero) }
                    }
                }
                guard NLEImport.identity(item.url) == identity else { throw NLEImport.Failure.changed }
                verifiedIdentity = identity
                ready = true
                updateProposal()
            } catch is CancellationError {} catch {
                if !Task.isCancelled, openID == request {
                    self.image = nil
                    self.error = error.localizedDescription
                }
            }
        }
    }

    // A completed player seek alone cannot identify the displayed sample.
    // Pin an independently dated frame whenever a movie is paused.
    @concurrent private static func picture(_ url: URL, at time: CMTime) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: NLEImport.restrictedAsset(url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: time)
        let actual = frame.actualTime.convertScale(time.timescale, method: .roundHalfAwayFromZero)
        guard actual.isNumeric, actual.value == time.value else {
            throw NLEShot.Issue("Could not verify this frame. Return to Sequence and try another position.")
        }
        return frame.image
    }

    private func preview() {
        guard ready, let playback = player.currentItem, let source, let identity = verifiedIdentity,
              let pts = source.presentationTime(at: min(limit - 1, position)) else { return }
        loader?.cancel()
        let time = CMTime(value: pts, timescale: CMTimeScale(NLETime.scale))
        loader = Task {
            // Let the player handle continuous scrubbing, decode once at rest.
            try? await Task.sleep(for: .milliseconds(65))
            guard !Task.isCancelled else { return }
            let frame = try? await Self.picture(source.url, at: time)
            guard !Task.isCancelled, !playing, player.currentItem === playback else { return }
            guard NLEImport.identity(source.url) == identity else {
                ready = false
                error = "Original changed. Relink it in Media."
                return
            }
            if let frame { image = NSImage(cgImage: frame, size: .zero) }
        }
    }

    var matched: Bool {
        guard !comparing, image != nil, let shot else { return false }
        return position == (try? shot.matchedTime())
    }

    var limit: Int64 {
        guard let source else { return 0 }
        return source.isStill == true ? min(source.duration, NLETime.scale * 5) : source.duration
    }

    func selectionChanged() {
        if shot != nil { close() }
    }

    func close() {
        loader?.cancel()
        loader = nil
        verifiedIdentity = nil
        player.pause()
        playing = false
        player.replaceCurrentItem(with: nil)
        image = nil
        source = nil
        error = nil
        hasAudio = false
        ready = false
        shot = nil
        comparing = false
        proposal = nil
        position = 0
        input = 0
        output = 0
    }

    func pause() {
        let wasPlaying = playing
        player.pause()
        playing = false
        if wasPlaying { preview() }
    }

    func toggle() {
        guard ready, source?.isStill != true else { return }
        if playing { update(); pause(); return }
        image = nil
        if position == limit { seek(0) }
        loader?.cancel()
        player.play()
        playing = true
    }

    func seek(_ tick: Int64) {
        guard ready else { return }
        pause()
        let t = max(0, min(limit, tick))
        guard let source, source.isStill != true else { position = t; return }
        position = source.presentationTime(at: min(limit - 1, t)) ?? t
        image = nil
        player.seek(to: CMTime(value: position, timescale: CMTimeScale(NLETime.scale)),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        preview()
    }

    func moveByPicture(forward: Bool) {
        guard ready, let source, !source.presentationTimes.isEmpty else { return }
        update()
        let index = forward ? source.pictureIndex(atOrAfter: min(limit - 1, position) + 1)
                            : source.pictureIndex(atOrAfter: position) - 1
        guard source.presentationTimes.indices.contains(index) else { pause(); return }
        seek(source.presentationTimes[index])
    }

    func update() {
        guard playing else { return }
        let time = player.currentTime().convertScale(CMTimeScale(NLETime.scale), method: .roundHalfAwayFromZero)
        if time.isNumeric { position = min(limit, max(0, time.value)) }
        if player.timeControlStatus == .paused { pause() }
    }

    func setMark(start: Bool, step: Int64) {
        guard ready, limit > 0 else { return }
        update()
        pause()
        let time = min(limit - 1, position)
        let pts = source?.isStill == true ? time : source?.presentationTime(at: time) ?? time
        if start {
            input = pts
        } else if let source, source.isStill != true, !source.presentationTimes.isEmpty {
            let next = source.pictureIndex(atOrAfter: pts + 1)
            output = source.presentationTimes.indices.contains(next) ? source.presentationTimes[next] : limit
        } else {
            output = pts + min(limit - pts, step)
        }
        updateProposal()
    }

    private func updateProposal() {
        guard comparing, let source, let shot else { return }
        proposal = Result { try shot.proposedRange(source: source, input: input, output: output) }
    }
}
