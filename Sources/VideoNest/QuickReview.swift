// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine
import SwiftUI

struct QuickReviewPlan {
    let count: Int
    let seconds: Int
    let minimum: Int
    let sound: Bool
    let advance: Bool

    init(count: Int = 5, seconds: Int = 5, minimum: Int = 30, sound: Bool = true, advance: Bool = false) {
        self.count = min(20, max(1, count))
        self.seconds = min(60, max(1, seconds))
        self.minimum = min(3600, max(0, minimum))
        self.sound = sound
        self.advance = advance
    }

    static var current: Self {
        let defaults = UserDefaults.standard
        return Self(count: defaults.object(forKey: "quickCount") as? Int ?? 5,
                    seconds: defaults.object(forKey: "quickSeconds") as? Int ?? 5,
                    minimum: defaults.object(forKey: "quickMinimum") as? Int ?? 30,
                    sound: defaults.object(forKey: "quickSound") as? Bool ?? true,
                    advance: defaults.bool(forKey: "quickAdvance"))
    }

    // Center one clip in each equal interval. Reduce the count for shorter
    // files instead of playing overlapping material or seeking past the end.
    func clips(duration: Double) -> [Range<Double>] {
        guard duration.isFinite, duration > 0, duration >= Double(minimum) else { return [] }
        let length = min(Double(seconds), duration)
        let n = Int(min(Double(count), floor(duration / length)))
        let stride = duration / Double(n)
        return (0..<n).map { i in
            let start = max(0, Double(i) * stride + (stride - length) / 2)
            return start..<min(duration, start + length)
        }
    }
}

@MainActor
final class QuickReview: ObservableObject {
    @Published private(set) var progress: String?
    var isRunning: Bool { progress != nil }
    var menuTitle: String { isRunning ? "Stop Quick Review" : "Quick Review" }

    private weak var player: AVPlayer?
    private weak var seeking: AVPlayerItem?
    private var previousMute = false
    private var task: Task<Void, Never>?
    private var advancing = false
    private var scrub: AnyCancellable?
    private var clipID = UUID()

    func toggle(_ playback: Playback) {
        if isRunning { cancel() } else { start(playback, plan: .current) }
    }

    func start(_ playback: Playback, plan: QuickReviewPlan) {
        guard !isRunning, playback.hasVideo, playback.visiblePosition != nil else { return }
        player = playback.player
        previousMute = playback.player.isMuted
        progress = "Quick Review"
        task = Task { [weak self, weak playback] in
            guard let self, let playback else { return }
            defer { if !Task.isCancelled { self.cancel() } }
            do {
                repeat {
                    guard try await self.review(playback, plan: plan), !Task.isCancelled else { return }
                } while plan.advance && self.advancePlayback(playback)
            } catch {
                if !Task.isCancelled { playback.openError = error.localizedDescription }
            }
        }
    }

    func cancel() {
        guard !advancing, isRunning else { return }
        task?.cancel()
        task = nil
        scrub = nil
        clipID = UUID()
        seeking?.cancelPendingSeeks()
        seeking = nil
        player?.isMuted = previousMute
        progress = nil
    }

    private func advancePlayback(_ playback: Playback) -> Bool {
        guard let position = playback.visiblePosition,
              let next = playback.visibleFiles.dropFirst(position).first(where: { !MediaQueue.isAudio($0) })
        else { return false }
        advancing = true
        defer { advancing = false }
        progress = "Quick Review"
        playback.select(next)
        return playback.activeFile == next
    }

    private func readyItem(_ playback: Playback) async throws -> AVPlayerItem? {
        while playback.preparing || playback.phase == .loading || playback.phase == .converting {
            try await Task.sleep(for: .milliseconds(80))
        }
        try Task.checkCancellation()
        return playback.hasVideo ? playback.player.currentItem : nil
    }

    private func review(_ playback: Playback, plan: QuickReviewPlan) async throws -> Bool {
        guard let item = try await readyItem(playback) else { return false }
        let duration = playback.mediaInfo?.duration ?? item.duration.seconds
        let clips = plan.clips(duration: duration)
        guard !clips.isEmpty else {
            if duration.isFinite && duration > 0 && plan.advance { playback.player.pause(); return true }
            playback.openError = duration.isFinite && duration > 0
                ? "This video is shorter than the minimum duration in Quick Review settings."
                : "Quick Review needs a known video duration."
            return false
        }
        playback.player.isMuted = previousMute || !plan.sound
        for (index, clip) in clips.enumerated() {
            progress = "Quick Review · \(index + 1) of \(clips.count)"
            var start = clip.lowerBound
            // The seekable stream can be replaced during a seek or during a
            // clip. Continue from the last observed media time on the new item.
            while start < clip.upperBound {
                guard let current = try await readyItem(playback) else { return false }
                let target = CMTime(seconds: start, preferredTimescale: 90_000)
                let ranges = current.seekableTimeRanges.map(\.timeRangeValue)
                if !ranges.contains(where: { $0.containsTime(target) }),
                   !ranges.isEmpty {
                    playback.openError = "This part of the video is not yet seekable."
                    return false
                }
                seeking = current
                let success = await current.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                try Task.checkCancellation()
                seeking = nil
                guard current === playback.player.currentItem else { continue }
                guard success else { return false }
                playback.player.play()
                observeScrubbing(current, start: start)
                while current === playback.player.currentItem {
                    try await Task.sleep(for: .milliseconds(70))
                    guard current === playback.player.currentItem else { break }
                    let time = current.currentTime().seconds
                    if time >= clip.upperBound - 0.035 {
                        start = clip.upperBound
                        break
                    }
                    guard playback.player.timeControlStatus != .paused, current.status != .failed else { return false }
                    if time.isFinite { start = max(start, time) }
                }
                scrub = nil
                clipID = UUID()
            }
        }
        playback.player.pause()
        return true
    }

    private func observeScrubbing(_ item: AVPlayerItem, start: Double) {
        let id = UUID()
        clipID = id
        scrub = NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification, object: item)
            .sink { @Sendable [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, self.clipID == id, let item, item === self.player?.currentItem else { return }
                    // A local AVPlayerItem can deliver our own jump notification
                    // just after its seek completion handler has returned.
                    if abs(item.currentTime().seconds - start) < 0.20 { return }
                    self.cancel()
                }
            }
    }
}

struct QuickReviewSettings: View {
    @AppStorage("quickCount") private var count = 5
    @AppStorage("quickSeconds") private var seconds = 5
    @AppStorage("quickMinimum") private var minimum = 30
    @AppStorage("quickSound") private var sound = true
    @AppStorage("quickAdvance") private var advance = false

    var body: some View {
        Section("Quick Review") {
            Stepper("Clips per video: \(count)", value: $count, in: 1...20)
            Stepper("Clip length: \(seconds) s", value: $seconds, in: 1...60)
            Stepper("Minimum video length: \(minimum) s", value: $minimum, in: 0...3600, step: 5)
            Toggle("Play sound", isOn: $sound)
            Toggle("Continue to the next video", isOn: $advance)
        }
    }
}

struct QuickReviewBadge: View {
    @ObservedObject var controller: QuickReview

    var body: some View {
        if let progress = controller.progress {
            HStack(spacing: 8) {
                Text(progress).monospacedDigit()
                Button(action: controller.cancel) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .help("Stop Quick Review")
                .accessibilityLabel("Stop Quick Review")
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
        }
    }
}
