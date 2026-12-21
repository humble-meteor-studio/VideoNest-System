// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The graph edits a local draft. Apply is one history entry for the selection.
struct SequenceRateCurve: View {
    @ObservedObject var model: SequenceEditor
    let scope: SequenceInspectorScope
    let initial: NLEClip
    private enum Shape: String, CaseIterable {
        case multi = "Multi-point", flat = "Constant", up = "Accelerate", down = "Decelerate"
        case peak = "Slow → fast → slow", dip = "Fast → slow → fast", custom = "Custom"
    }
    @State private var curve: NLESpeedCurve = 0
    @State private var reverse = false
    @State private var pitch = false
    @State private var show = false
    @State private var dragging: Int?
    private var target: SequenceInspectorModel {
        SequenceInspectorModel(model.sequence, selection: model.selection, scope: scope)
    }
    private var shape: Shape {
        switch curve {
        case .multi: .multi
        case .linear(let n): n == 0 ? .flat : n > 0 ? .up : .down
        case .bend(let b): b.first != b.last || abs(b.first + b.middle - 2) > 1e-8
            ? .custom : b.middle > b.first ? .peak : .dip
        }
    }
    private var levels: NLESpeedCurve.Bend {
        switch curve {
        case .linear(let n): .init(first: 1 - n, middle: 1, last: 1 + n, position: 0.5)
        case .multi: .init(first: 1,middle: 1,last: 1,position: 0.5)
        case .bend(let b): b
        }
    }
    private var strength: Double { abs(levels.first - 1) }
    private var rates: String {
        let average = Double(initial.sourceOut - initial.sourceIn) / Double(initial.duration)
        let points = curve == 0 ? [0.0] : [0, levels.position, 1]
        return points.map { String(format: "%.2f×", average * curve.rate(at: $0)) }.joined(separator: " → ")
    }

    private func preset(_ kind: Shape, amount: Double) {
        let n = min(0.95, max(0.05, amount))
        switch kind {
        case .multi: curve = .multi(Ramp77())
        case .flat: curve = 0
        case .up: curve = .linear(n)
        case .down: curve = .linear(-n)
        case .peak, .dip:
            let delta = kind == .peak ? n : -n
            curve = .bend(.init(first: 1 - delta, middle: 1 + delta, last: 1 - delta, position: levels.position))
        case .custom: break
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            let clips = target.clips()
            if InspectorValue(clips, read: { $0.ramp ?? 0 }) == .mixed ||
                InspectorValue(clips, read: { $0.reverse == true }) == .mixed ||
                InspectorValue(target.clips(.audio), read: { $0.preservePitch == true }) == .mixed {
                Text("Mixed timing · first clip shown").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Ramp", selection: Binding(get: { shape }, set: { preset($0, amount: strength > 0.04 ? strength : 0.6) })) {
                ForEach(Shape.allCases, id: \.self) { kind in
                    if kind != .custom || shape == .custom { Text(kind.rawValue).tag(kind) }
                }
            }.amberControl()
            if case .multi(let r) = curve {
                RampEditor77(value: r, clip: initial, reverse: reverse) { curve = .multi($0) }
            } else {
            graph
            Text(rates).font(.caption.monospacedDigit()).foregroundStyle(EditSurfaceStyle.accent)
            if shape != .flat && shape != .custom {
                row("Strength", Binding(get: { strength }, set: { preset(shape, amount: $0) }), 0.05...0.95)
            }
            if case .bend = curve {
                row("Turn", level(\.position), 0.05...0.95)
            }
            DisclosureGroup("Adjust points") {
                row("Start", level(\.first), 0.05...1.95)
                row("Middle", level(\.middle), 0.05...1.95)
                row("End", level(\.last), 0.05...1.95)
                Text("Relative weights. Speeds are scaled to keep the same duration.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            }
            Toggle("Reverse • silent", isOn: $reverse).amberControl()
            let audio = target.clips(.audio)
            let pitchAllowed = !reverse && curve == 0 && !audio.isEmpty && audio.allSatisfy {
                (0.5...2).contains(Double($0.sourceOut - $0.sourceIn) / Double($0.duration))
            }
            Toggle("Preserve Pitch", isOn: Binding(get: { pitch && pitchAllowed }, set: { pitch = $0 }))
                .amberControl().disabled(!pitchAllowed)
            Text("Pitch lock requires constant forward audio at 0.5–2×. Ramps change pitch.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Reset Curve") { curve = 0; reverse = false; pitch = false }
                Spacer()
                Button("Apply…") { show = true }.amberPrimary()
            }
        }
        .onChange(of: initial, initial: true) { load() }
        .onChange(of: target.clips(.audio).first?.preservePitch) { load() }
        .confirmationDialog("Change playback of \(target.ids.count) clips?", isPresented: $show) {
            Button("Apply Timing") {
                do {
                    var next = model.project
                    next.sequences[model.sequenceIndex] = try target.timed(curve: curve, reverse: reverse, pitch: pitch)
                    try model.commit(next)
                } catch { model.report(error) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Linked clips change together. Duration stays fixed. Picture keys follow the source. Check captions and timeline markers." + compatibility)
        }
    }

    private var compatibility: String {
        if case .multi = curve { return " Multi-point curves need VideoNest 10. Save a new copy." }
        if case .bend = curve {
            return " Multi-stage ramps require build 56 or later. Save a copy and finish queued exports before returning to an older build."
        }
        return ""
    }

    private func load() {
        reverse = initial.reverse == true
        curve = initial.ramp ?? 0
        pitch = target.clips(.audio).first?.preservePitch == true
    }

    private func row(_ name: String, _ value: Binding<Double>, _ bounds: ClosedRange<Double>) -> some View {
        HStack {
            Text(name).font(.caption)
            // Trimming can bring the turn within 5% of an edge. Show its
            // precise value and preserve it until this control is edited.
            let limited = Binding<Double>(
                get: { min(bounds.upperBound, max(bounds.lowerBound, value.wrappedValue)) },
                set: { value.wrappedValue = min(bounds.upperBound, max(bounds.lowerBound, $0)) }
            )
            Slider(value: limited, in: bounds, step: 0.01).accessibilityLabel(name).amberControl()
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit()).frame(minWidth: 34, alignment: .trailing)
        }
    }

    private func level(_ key: WritableKeyPath<NLESpeedCurve.Bend, Double>) -> Binding<Double> {
        Binding(get: { levels[keyPath: key] }, set: { value in
            var b = levels
            b[keyPath: key] = value
            curve = .bend(b)
        })
    }

    private var graph: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width - 18), h = max(1, geo.size.height - 18)
            let b = levels
            let points = [CGPoint(x: 9, y: 9 + h * (1 - b.first / 2)),
                          CGPoint(x: 9 + w * b.position, y: 9 + h * (1 - b.middle / 2)),
                          CGPoint(x: 9 + w, y: 9 + h * (1 - b.last / 2))]
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(EditSurfaceStyle.base)
                Path { path in
                    let y = 9 + h * (1 - b.mean / 2)
                    path.move(to: CGPoint(x: 9, y: y))
                    path.addLine(to: CGPoint(x: 9 + w, y: y))
                }.stroke(EditSurfaceStyle.secondary, style: .init(lineWidth: 1, dash: [3, 4]))
                Path { $0.addLines(points) }.stroke(EditSurfaceStyle.accent, lineWidth: 2)
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(EditSurfaceStyle.accent).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(EditSurfaceStyle.base, lineWidth: 1))
                        .position(points[i])
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                let selected = dragging ?? points.indices.min { points[$0].distance(to: drag.startLocation) < points[$1].distance(to: drag.startLocation) } ?? 1
                dragging = selected
                var next = levels
                let y = min(1.95, max(0.05, 2 * (1 - (drag.location.y - 9) / h)))
                if selected == 0 { next.first = y }
                else if selected == 2 { next.last = y }
                else {
                    next.middle = y
                    next.position = min(0.95, max(0.05, (drag.location.x - 9) / w))
                }
                curve = .bend(next)
            }.onEnded { _ in dragging = nil })
        }
        .frame(height: 86)
        .help("Drag any point. Move the middle point sideways to set the turn. The dotted line is the average speed.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Speed ramp")
        .accessibilityValue(rates)
        .accessibilityHint("Use Adjust points to edit the curve.")
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}
