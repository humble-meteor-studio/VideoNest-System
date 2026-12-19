// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation
#if SWIFT_PACKAGE
import Nest360
#endif

/// Bind a control panel to one item. A slider release or menu command can
/// arrive after a file switch, or after a preview hands off to the full file.
@MainActor
struct PlayerTransport {
    private let playback: Playback
    private let item: AVPlayerItem?
    private let hevc: HEVCPlayback?
    private let camera: Player?
    let identity: AnyHashable

    init(playback: Playback) {
        self.playback = playback
        item = playback.player.currentItem
        hevc = playback.engine.hevc
        camera = playback.camera
        if let camera { identity = camera.generation }
        else if let hevc { identity = ObjectIdentifier(hevc) }
        else { identity = AnyHashable(item.map(ObjectIdentifier.init)) }
    }

    var isReady: Bool {
        guard playback.phase == .ready else { return false }
        if let camera { return playback.camera === camera && identity == AnyHashable(camera.generation) }
        if let hevc { return playback.engine.hevc === hevc }
        return item != nil && playback.player.currentItem === item
    }

    var isPlaying: Bool { isReady && !playback.isPaused }
    var duration: Double {
        guard isReady else { return 0 }
        if let camera { return camera.duration }
        if let hevc { return hevc.duration }
        guard let item else { return 0 }
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 { return seconds }
        let end = item.seekableTimeRanges.last?.timeRangeValue.end.seconds ?? 0
        return end.isFinite ? max(0, end) : 0
    }

    var currentTime: Double {
        guard isReady else { return 0 }
        if let camera { return Double(camera.position) / frameRate }
        let seconds = hevc?.currentTime ?? item?.currentTime().seconds ?? 0
        return seconds.isFinite ? max(0, seconds) : 0
    }

    var damage: [ClosedRange<Double>] {
        guard isReady, let file = playback.activeFile else { return [] }
        return playback.repairSummary?.damage ?? playback.health.result(file)?.damage ?? []
    }

    var canSeek: Bool { duration > 0 }
    var isAudioOnly: Bool { isReady && playback.activeFile.map(MediaQueue.isAudio) == true }
    var usesTimedSkip: Bool { isPlaying || isAudioOnly }
    var canSkip: Bool { usesTimedSkip && canSeek }

    func togglePlaying() {
        guard isReady else { return }
        playback.togglePlaying()
    }

    func canStep(_ direction: Int) -> Bool {
        isReady && (direction == 1 || direction == -1) && playback.canStepFrame(direction)
    }

    func step(_ direction: Int) {
        guard canStep(direction) else { return }
        playback.stepFrame(direction)
    }

    func skip(_ seconds: Double) {
        guard canSkip, seconds.isFinite, seconds != 0 else { return }
        playback.skip(seconds)
    }

    // Scrub the actual picture while dragging. Only the final seek restarts audio.
    // Resolve the current item's bounds once per event. Return the clamped
    // target so a trackpad reversal starts at the edge, without another read.
    @discardableResult
    func previewSeek(to seconds: Double) -> Double? {
        let length = duration
        guard length > 0, seconds.isFinite else { return nil }
        let target = min(length, max(0, seconds))
        if let camera {
            camera.scrub(Int((target * frameRate).rounded()), final: false)
            playback.quickReview.cancel()
        } else {
            playback.quickReview.cancel()
            playback.engine.previewSeek(to: target)
        }
        return target
    }

    func seek(to seconds: Double) {
        let length = duration
        guard length > 0, seconds.isFinite else { return }
        let target = min(length, max(0, seconds))
        if let camera {
            // End the tour through the camera first to keep its resume state.
            camera.scrub(Int((target * frameRate).rounded()), final: true)
            playback.quickReview.cancel()
        } else {
            playback.quickReview.cancel()
            playback.engine.seek(to: target)
        }
    }

    var hasAudio: Bool {
        guard isReady else { return false }
        if let camera { return camera.audio != nil && !camera.audioUnavailable }
        if let hevc { return hevc.hasAudio }
        return !playback.engine.reviewingWithoutAudio && !playback.audioTracks.options.isEmpty
    }

    var supportsVolume: Bool { hasAudio }
    var muted: Bool { camera?.muted ?? hevc?.muted ?? playback.player.isMuted }
    var volume: Float { camera?.volume ?? hevc?.volume ?? playback.player.volume }

    func toggleMute() {
        guard hasAudio else { return }
        if let camera {
            camera.toggleMute()
        } else {
            let value = !muted
            hevc?.muted = value
            playback.player.isMuted = value
            playback.quickReview.updateMutePreference(value)
        }
    }

    func setVolume(_ value: Float) {
        guard supportsVolume, value.isFinite else { return }
        let level = min(1, max(0, value))
        playback.player.volume = level
        hevc?.volume = level
        camera?.volume = level
        if level > 0, muted { toggleMute() }
    }

    private var usesAVPlayer: Bool { isReady && item != nil && camera == nil && hevc == nil }
    var supportsSystemControls: Bool { usesAVPlayer }
    var supportsRate: Bool { usesAVPlayer }
    var rate: Float { supportsRate ? playback.player.defaultRate : 1 }

    func setRate(_ value: Float) {
        guard supportsRate, (0.5...2).contains(value) else { return }
        let running = isPlaying
        playback.player.defaultRate = value
        if running { playback.player.rate = value }
    }
}

/// One horizontal gesture owns one media item until lift-off. A vertical
/// scroll, a zoom pan or a sidebar scroll must never turn into a seek.
@MainActor
final class TrackpadScrubber {
    private var transport: PlayerTransport?
    private var target = 0.0
    private var phased = false
    private var ignored = false
    private var suppressMomentum = false
    private var timeout: Task<Void, Never>?
    private let footer: FullScreenFooter

    init(footer: FullScreenFooter) { self.footer = footer }

    func scroll(_ event: NSEvent, playback: Playback, allowed: Bool) -> Bool {
        guard event.hasPreciseScrollingDeltas else { return false }
        let dx = event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? 1 : -1)
        return update(playback, dx: dx, dy: event.scrollingDeltaY, phase: event.phase,
                      momentum: !event.momentumPhase.isEmpty, allowed: allowed)
    }

    func update(_ playback: Playback, dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase,
                momentum: Bool = false, allowed: Bool = true) -> Bool {
        if momentum {
            finish()
            return suppressMomentum
        }
        if phase.contains(.began) || (phase.isEmpty && phased) {
            finish()
            ignored = false
            suppressMomentum = false
        }
        phased = !phase.isEmpty
        if phase.contains(.ended) || phase.contains(.cancelled) {
            let handled = transport != nil
            finish()
            ignored = false
            return handled
        }
        guard !ignored, dx.isFinite, dy.isFinite else { return false }
        if transport == nil {
            if allowed && dx == 0 && dy == 0 { return false }
            guard allowed, abs(dx) > abs(dy) else {
                ignored = !phase.isEmpty
                suppressMomentum = false
                return false
            }
            let panel = PlayerTransport(playback: playback)
            guard panel.canSeek else {
                ignored = phased
                return false
            }
            transport = panel
            target = panel.currentTime
            suppressMomentum = true
            footer.setInteraction(.trackpad, active: true)
        }
        // Twenty points per second, independent of the movie's duration.
        guard let position = transport?.previewSeek(to: target + dx / 20) else {
            finish()
            return true
        }
        target = position
        // Some precise scroll devices report deltas without a lift-off event.
        timeout?.cancel()
        if phase.isEmpty {
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                self?.finish()
            }
        }
        return true
    }

    func finish() {
        timeout?.cancel()
        timeout = nil
        guard let current = transport else { return }
        transport = nil
        // A key press or file change can interrupt a gesture before lift-off.
        ignored = phased
        current.seek(to: target)
        footer.setInteraction(.trackpad, active: false)
    }
}
