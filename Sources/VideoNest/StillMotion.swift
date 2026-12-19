// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A temporary framing choice. Only ordinary scale and position keys enter the project.
struct StillMotion: Equatable, Sendable {
    struct Pose: Equatable, Sendable {
        var zoom = 100.0
        var x = 0.0
        var y = 0.0

        var valid: Bool {
            NLEKeyframe.Property.scale.bounds.contains(zoom / 100) &&
            NLEKeyframe.Property.x.bounds.contains(x) && NLEKeyframe.Property.y.bounds.contains(y)
        }
    }

    enum Preset: String, CaseIterable {
        case closer = "Zoom In", wider = "Zoom Out", left = "Pan Left", right = "Pan Right"
    }

    enum Issue: LocalizedError {
        case short, bounds
        var errorDescription: String? {
            switch self {
            case .short: "Extend this still to include at least two distinct frames."
            case .bounds: "Use 0.1–10,000% zoom and offsets within ±32,768 pixels."
            }
        }
    }

    var start: Pose
    var end: Pose
    var smooth = true

    init(preset: Preset, panelWidth: Double) {
        let travel = (panelWidth * 0.08).rounded()
        switch preset {
        case .closer: start = Pose(); end = Pose(zoom: 120)
        case .wider: start = Pose(zoom: 120); end = Pose()
        case .left: start = Pose(zoom: 120, x: -travel); end = Pose(zoom: 120, x: travel)
        case .right: start = Pose(zoom: 120, x: travel); end = Pose(zoom: 120, x: -travel)
        }
    }

    static func controls(_ key: NLEKeyframe, in clip: NLEClip) -> Bool {
        (key.property == .x || key.property == .y || key.property == .scale) &&
        (clip.sourceIn..<clip.sourceOut).contains(key.source)
    }

    /// Clip edits can fall between frames. Align both poses to the actual
    /// sequence sample grid and keep Out exclusive.
    static func firstFrame(_ clip: NLEClip, step: Int64) -> Int64 {
        guard step > 0 else { return clip.start }
        let adjustment = (step - clip.start % step) % step
        return clip.start + min(clip.duration - 1, adjustment)
    }

    static func lastFrame(_ clip: NLEClip, step: Int64) -> Int64 {
        guard step > 0 else { return clip.start }
        return max(clip.start, (clip.end - 1) / step * step)
    }

    init(reading clip: NLEClip, step: Int64) {
        func pose(_ time: Int64) -> Pose {
            let frame = clip.animated(at: time)
            return Pose(zoom: frame.scale * 100, x: frame.x, y: frame.y)
        }
        start = pose(Self.firstFrame(clip, step: step))
        end = pose(Self.lastFrame(clip, step: step))
        if let key = clip.keyframes?.first(where: { Self.controls($0, in: clip) }) {
            smooth = key.smooth
        }
    }

    func applying(to clip: NLEClip, step: Int64) throws -> NLEClip {
        guard start.valid, end.valid else { throw Issue.bounds }
        guard step > 0 else { throw Issue.short }
        let first = Self.firstFrame(clip, step: step), last = Self.lastFrame(clip, step: step)
        guard last > first,
              let a = clip.sourceTime(at: first), let b = clip.sourceTime(at: last),
              a != b else { throw Issue.short }
        var result = clip
        var keys = (clip.keyframes ?? []).filter { !Self.controls($0, in: clip) }
        for (pose, source) in [(start, a), (end, b)] {
            keys.append(.init(property: .scale, source: source, value: pose.zoom / 100, smooth: smooth))
            keys.append(.init(property: .x, source: source, value: pose.x, smooth: smooth))
            keys.append(.init(property: .y, source: source, value: pose.y, smooth: smooth))
        }
        result.keyframes = keys
        return result
    }
}
