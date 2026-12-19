// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Separate gesture mode keeps a keyframe drag distinct from moving or trimming a clip.
/// Preview edits are local. Only a completed gesture can modify the document.
struct TimelineCurve: View {
    let clip: NLEClip
    let property: NLEKeyframe.Property
    let range: Range<Int64>
    let frame: Int64
    let locked: Bool
    let begin: () -> Void
    let commit: (NLEClip, Result<NLEClip, Error>) -> Void

    private struct Draft {
        let clip: NLEClip
        let original: NLEKeyframe?
        let intervalStart: Int64?
        var tick: Int64
        var key: NLEKeyframe

        func result(frame: Int64) throws -> NLEClip {
            if let intervalStart {
                return try TimelineKeys.volumeInterval(clip, from: intervalStart, to: tick,
                                                      gain: key.value, shoulder: frame)
            }
            return try TimelineKeys.replacing(original, with: key, on: clip)
        }
    }
    @State private var draft: Draft?

    private var base: Double {
        switch property {
        case .gain: clip.gain
        case .x: clip.x
        case .y: clip.y
        case .scale: clip.scale
        case .opacity: clip.opacity
        case .rotation: clip.transform?.rotation ?? 0
        case .left: clip.transform?.left ?? 0
        case .right: clip.transform?.right ?? 0
        case .bottom: clip.transform?.bottom ?? 0
        case .top: clip.transform?.top ?? 0
        case .effect: clip.adjustments?.intensity ?? 1
        }
    }
    private var axis: TimelineAxis { TimelineAxis(property, keys: clip.keyframes ?? [], base: base) }
    private var preview: NLEClip {
        guard let draft else { return clip }
        return (try? draft.result(frame: frame)) ?? clip
    }

    private func tick(_ x: CGFloat, _ width: CGFloat, aligned: Bool) -> Int64 {
        let progress = min(1, max(0, x / max(1, width)))
        let distance = Double(range.upperBound - range.lowerBound) * progress
        let value = Int128(range.lowerBound) + Int128(Int64(exactly: distance.rounded()) ?? .max)
        let result = aligned ? (value + Int128(frame / 2)) / Int128(frame) * Int128(frame) : value
        return min(range.upperBound - 1, max(range.lowerBound, Int64(clamping: result)))
    }

    private func point(_ key: NLEKeyframe, _ size: CGSize, _ axis: TimelineAxis) -> CGPoint? {
        guard key.property == property, let t = clip.sequenceTime(for: key), range.contains(t) else { return nil }
        let x = Double(t - range.lowerBound) / Double(range.upperBound - range.lowerBound) * size.width
        let y = 6 + (1 - axis.fraction(key.value)) * max(1, size.height - 12)
        return CGPoint(x: x, y: y)
    }

    private func label(_ key: NLEKeyframe) -> String {
        if property == .gain {
            return key.value == 0 ? "Silence" : String(format: "%+.1f dB", 20 * log10(key.value))
        }
        return property.rawValue.capitalized + String(format: " %.3f", key.value)
    }

    var body: some View {
        let axis = axis
        let shown = preview
        GeometryReader { geo in
            SwiftUI.Canvas { context, size in
                let samples = shown.keyframes?.isEmpty == false ? Int(max(2, min(600, size.width/2))) : 1
                var path = Path()
                for i in 0...samples {
                    let x = size.width * CGFloat(i) / CGFloat(samples)
                    let time = tick(x, size.width, aligned: false)
                    let value = shown.animatedValue(property, at: time) ?? base
                    let p = CGPoint(x: x, y: 6 + (1 - axis.fraction(value)) * max(1, size.height - 12))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 3)
                context.stroke(path, with: .color(.white), lineWidth: 1.5)
                for key in shown.keyframes ?? [] {
                    guard let point = point(key, size, axis) else { continue }
                    var dot = Path()
                    dot.move(to: CGPoint(x: point.x, y: point.y - 5))
                    dot.addLine(to: CGPoint(x: point.x + 5, y: point.y))
                    dot.addLine(to: CGPoint(x: point.x, y: point.y + 5))
                    dot.addLine(to: CGPoint(x: point.x - 5, y: point.y))
                    dot.closeSubpath()
                    context.fill(dot, with: .color(EditSurfaceStyle.key))
                    context.stroke(dot, with: .color(.black), lineWidth: 1)
                }
            }
            .background(.black.opacity(0.36))
            .overlay(alignment: .topTrailing) {
                if let draft, let t = clip.sequenceTime(for: draft.key) {
                    Text((draft.intervalStart == nil ? "" : "Range · ") + label(draft.key) + String(format: " · %.3fs", Double(t) / Double(NLETime.scale)))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white).padding(2)
                        .background(.black.opacity(0.8)).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                guard !locked else { return }
                if draft == nil { begin() }
                let size = geo.size
                let key: NLEKeyframe?
                if let draft { key = draft.original }
                else {
                    key = (clip.keyframes ?? []).first { candidate in
                        guard let point = point(candidate, size, axis) else { return false }
                        return hypot(point.x - event.startLocation.x, point.y - event.startLocation.y) <= 8
                    }
                }
                let time = tick(event.location.x, size.width, aligned: true)
                guard var source = clip.sourceTime(at: time) else { return }
                var value = axis.value(1 - (event.location.y - 6) / max(1, size.height - 12))
                let interval = draft.map { $0.intervalStart != nil } ??
                    (property == .gain && NSEvent.modifierFlags.contains(.shift))
                let start = interval ? tick(event.startLocation.x, size.width, aligned: true) : nil
                if let key, !interval {
                    if abs(event.translation.width) < 3 { source = key.source }
                    if abs(event.translation.height) < 3 { value = key.value }
                }
                let next = NLEKeyframe(property: property, source: source, value: value, smooth: key?.smooth ?? false)
                draft = Draft(clip: draft?.clip ?? clip, original: key, intervalStart: start, tick: time, key: next)
            }.onEnded { _ in
                defer { draft = nil }
                guard let draft, draft.key.property == property else { return }
                if let start = draft.intervalStart {
                    guard draft.tick != start else { return }
                } else if draft.key == draft.original { return }
                commit(draft.clip, Result { try draft.result(frame: frame) })
            })
        }
        .onChange(of: property) { draft = nil }
        .onDisappear { draft = nil }
        .accessibilityLabel("Edit " + property.rawValue + " keyframes in Motion inspector")
    }
}
