// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Layout is presentation state. Resizing must not dirty a project or interrupt playback.
enum TimelineLayout {
    static func moved(_ delta: CGSize) -> Bool {
        abs(delta.width) > 3 || abs(delta.height) > 20
    }

    /// The gesture's named space is the full origin row. Measure from the
    /// actual pointer, including the two-point gaps between adjacent rows.
    static func destination(from origin: Int, pointerY: CGFloat, heights: [CGFloat]) -> Int? {
        guard heights.indices.contains(origin), pointerY.isFinite else { return nil }
        var y = pointerY
        var row = origin
        while y < 0 && row > 0 {
            row -= 1
            y += heights[row] + 2
        }
        while y >= heights[row] + 2 && row+1 < heights.count {
            y -= heights[row] + 2
            row += 1
        }
        return (0..<(heights[row] + 2)).contains(y) ? row : nil
    }

    static func height(_ requested: CGFloat?, available: CGFloat, tracks: Int, marks: Bool) -> CGFloat {
        let fit = CGFloat(min(6, max(1, tracks))) * 44 + (marks ? 88 : 70)
        return max(145, min(requested ?? max(202, fit), available - 144))
    }

    static func fitRows(_ tracks: Int, in available: CGFloat) -> CGFloat {
        max(26, min(80, (available + 2) / CGFloat(max(1, tracks)) - 2)).rounded(.down)
    }
}

/// A key's identity is its property and timestamp in source media. Never merge
/// distinct keys just because they occupy the same pixel at a small zoom.
enum TimelineKeys {
    enum Issue: LocalizedError {
        case collision, stale, outOfRange
        var errorDescription: String? {
            switch self {
            case .collision: "A key already exists there. Choose another frame."
            case .stale: "The clip changed. Try the edit again."
            case .outOfRange: "Move the key inside the clip and keep its value in range."
            }
        }
    }

    static func replacing(_ original: NLEKeyframe?, with key: NLEKeyframe, on clip: NLEClip) throws -> NLEClip {
        guard key.property.bounds.contains(key.value), clip.sequenceTime(for: key) != nil else { throw Issue.outOfRange }
        var keys = clip.keyframes ?? []
        if let original {
            guard let index = keys.firstIndex(of: original), key.property == original.property else { throw Issue.stale }
            keys.remove(at: index)
        }
        guard !keys.contains(where: { $0.property == key.property && $0.source == key.source }) else { throw Issue.collision }
        keys.append(key)
        var edited = clip
        edited.keyframes = keys
        return edited
    }

    /// One edit for a whole gain plateau with one frame shoulders. Source
    /// timestamps also handle reverse playback. Keys of other properties stay intact.
    static func volumeInterval(_ clip: NLEClip, from a: Int64, to b: Int64,
                               gain: Double, shoulder: Int64) throws -> NLEClip {
        let start = min(a, b), end = max(a, b)
        guard shoulder > 0, start < end, let lo = clip.sourceTime(at: start), let hi = clip.sourceTime(at: end),
              lo != hi, NLEKeyframe.Property.gain.bounds.contains(gain) else { throw Issue.outOfRange }
        let window = min(lo, hi)...max(lo, hi)
        var keys = (clip.keyframes ?? []).filter { $0.property != .gain || !window.contains($0.source) }
        for tick in [max(clip.start, start - shoulder),
                     min(clip.end - 1, Int64(clamping: Int128(end) + Int128(shoulder)))] {
            guard let source = clip.sourceTime(at: tick), !window.contains(source),
                  !keys.contains(where: { $0.property == .gain && $0.source == source }) else { continue }
            let value = clip.animatedValue(.gain, at: tick) ?? clip.gain
            guard NLEKeyframe.Property.gain.bounds.contains(value) else { throw Issue.outOfRange }
            keys.append(NLEKeyframe(property: .gain, source: source, value: value))
        }
        keys.append(NLEKeyframe(property: .gain, source: lo, value: gain))
        keys.append(NLEKeyframe(property: .gain, source: hi, value: gain))
        var result = clip
        result.keyframes = keys
        return result
    }

    static func apply(_ original: NLEClip, edited: NLEClip, to sequence: inout NLESequence) throws {
        for row in sequence.tracks.indices {
            guard let i = sequence.tracks[row].clips.firstIndex(where: { $0.id == original.id }) else { continue }
            guard sequence.tracks[row].clips[i] == original else { throw Issue.stale }
            if let locked = sequence.lockedMember(of: sequence.tracks[row], clipID: original.id) {
                throw NLEProject.Failure.locked(locked)
            }
            sequence.tracks[row].clips[i].keyframes = edited.keyframes
            return
        }
        throw Issue.stale
    }

    static func translate(_ clip: inout NLEClip, dx: Double, dy: Double, at tick: Int64, whole: Bool) throws {
        guard let source = clip.sourceTime(at: tick) else { throw Issue.outOfRange }
        for (property, delta) in [(NLEKeyframe.Property.x, dx), (.y, dy)] where delta != 0 {
            guard let value = clip.animatedValue(property, at: tick) else {
                if property == .x { clip.x += delta } else { clip.y += delta }
                continue
            }
            if whole {
                var keys = clip.keyframes ?? []
                for i in keys.indices where keys[i].property == property {
                    keys[i].value += delta
                    guard property.bounds.contains(keys[i].value) else { throw Issue.outOfRange }
                }
                clip.keyframes = keys
            } else {
                let key = clip.keyframes?.first { $0.property == property && $0.source == source }
                let replacement = NLEKeyframe(property: property, source: source, value: value + delta,
                                              smooth: key?.smooth ?? false)
                clip = try replacing(key, with: replacement, on: clip)
            }
        }
    }
}

/// Keep unity near the center with extra resolution for quiet sounds.
/// The bottom endpoint is silence, not a negative linear amplitude.
struct TimelineAxis {
    let property: NLEKeyframe.Property
    let range: ClosedRange<Double>
    init(_ property: NLEKeyframe.Property, keys: [NLEKeyframe], base: Double) {
        self.property = property
        switch property {
        case .gain: range = -36...24.1
        case .x, .y, .rotation, .scale:
            let values = keys.filter { $0.property == property }.map(\.value) + [base]
            let initial = property == .rotation ? 180.0 : (property == .scale ? 2 : 960)
            let reach = max(initial, values.map(abs).max() ?? 0)
            range = (property == .scale ? 0.001 : -reach)...reach
        default: range = property.bounds
        }
    }

    func fraction(_ value: Double) -> Double {
        let unit = property == .gain ? 20 * log10(max(0.001, value)) : value
        return max(0, min(1, (unit - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
    func value(_ position: Double) -> Double {
        if property == .gain && position <= 0 { return 0 }
        let unit = range.lowerBound + min(1, max(0, position)) * (range.upperBound - range.lowerBound)
        let raw = property == .gain ? pow(10, unit / 20) : unit
        return min(property.bounds.upperBound, max(property.bounds.lowerBound, raw))
    }
}

extension TimelineLayout {
    /// Track clips are sorted and cannot overlap. Sweep two ordered sets once,
    /// avoiding a quadratic collision test when dragging a large selection.
    static func canMove(_ clips: [NLEClip], ids: Set<UUID>, by delta: Int64, into target: [NLEClip]) -> Bool {
        var index = 0
        for clip in clips where ids.contains(clip.id) {
            let from = Int128(clip.start) + Int128(delta)
            let to = Int128(clip.end) + Int128(delta)
            guard from >= 0, to <= Int128(Int64.max) else { return false }
            while index < target.count && (ids.contains(target[index].id) || Int128(target[index].end) <= from) {
                index += 1
            }
            if index < target.count && Int128(target[index].start) < to { return false }
        }
        return true
    }

    static func bounds(_ clip: NLEClip, from: Int64, to: Int64, source: NLESource) -> Range<Int64>? {
        guard from >= 0 && from < to else { return nil }
        if clip.reverse == true || (clip.ramp ?? 0) != 0 {
            guard let slice = try? clip.speedSlice(from, to) else { return nil }
            return slice.sourceIn..<slice.sourceOut
        }
        func boundary(_ tick: Int64) -> Int64? {
            let value = Int128(tick - clip.start) * Int128(clip.sourceOut - clip.sourceIn)
            guard value.isMultiple(of: Int128(clip.duration)) else { return nil }
            return Int64(exactly: Int128(clip.sourceIn) + value / Int128(clip.duration))
        }
        guard let lower = boundary(from), let upper = boundary(to),
              lower >= 0, lower < upper, upper <= source.duration else { return nil }
        return lower..<upper
    }
}
