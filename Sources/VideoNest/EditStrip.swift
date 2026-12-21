// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later


import AVFoundation
import SwiftUI

struct EditStill: View {
    let item: AVPlayerItem
    let seconds: Double
    var exact = false
    private struct Request: Equatable {
        let item: ObjectIdentifier
        let seconds: Double
        let exact: Bool
    }
    @State private var displayed: (item: ObjectIdentifier, image: CGImage)?
    @State private var failed: Request?

    var body: some View {
        let request = Request(item:ObjectIdentifier(item),seconds:seconds,exact:exact)
        ZStack {
            Color.black
            if failed == request && exact {
                Text("Frame unavailable").foregroundStyle(.secondary)
            } else if let displayed, displayed.item == request.item {
                Image(decorative: displayed.image, scale: 1).resizable().aspectRatio(contentMode: exact ? .fit : .fill)
            }
        }
        .clipped()
        .task(id: request) {
            // Keep the last decoded frame of this same item until its replacement arrives.
            // A cancelled decode must never erase or overwrite a newer frame.
            failed = nil
            let generator = AVAssetImageGenerator(asset: item.asset)
            generator.videoComposition = item.videoComposition
            generator.appliesPreferredTrackTransform = item.videoComposition == nil
            generator.maximumSize = exact ? CGSize(width: 960, height: 600) : CGSize(width: 192, height: 120)
            let tolerance = CMTime(seconds: exact ? 0 : 0.4, preferredTimescale: 600_000)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            let result = try? await generator.image(at: ClipExport.presentationTime(seconds))
            guard !Task.isCancelled else { return }
            if let result { displayed = (request.item, result.image) }
            else { displayed = nil; failed = request }
        }
    }
}

struct EditStrip: View {
    @ObservedObject var editor: ClipEditor
    let state: EditTimeline
    @State private var peaks: [Double] = []
    @State private var drag: Handle?
    private enum Handle { case start, end, playhead }

    var body: some View {
        VStack(spacing: 5) {
            samples
                .previewScrub { editor.expanded && editor.zoom > 1 ? nil : editor.beginScrub() }
            EditStripClips(editor: editor, state: state)
        }
    }

    private var samples: some View {
        GeometryReader { area in
            let width = max(1, area.size.width * (editor.expanded ? editor.zoom : 1))
            ScrollView(.horizontal) {
                VStack(spacing: 3) {
                    if editor.expanded { ruler }
                    strip(width).frame(width: width, height: editor.expanded ? 68 : 46)
                    if editor.expanded, !peaks.isEmpty { waveform.frame(height: 32) }
                }.frame(width: width)
            }.scrollIndicators(editor.expanded && editor.zoom > 1 ? .visible : .hidden)
        }
        .frame(height: editor.expanded ? (peaks.isEmpty ? 103 : 140) : 46)
        .task(id: editor.expanded) {
            peaks = []
            guard editor.expanded, let plan = editor.prepared else { return }
            if let data = try? await plan.peaks(), !Task.isCancelled { peaks = data }
        }
    }

    private var ruler: some View {
        HStack(spacing: 0) {
            let count = Int(6 * editor.zoom)
            ForEach(0..<count, id: \.self) { i in
                Text(editTime(state.duration * Double(i) / Double(count)))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(EditSurfaceStyle.secondary)
    }

    private var waveform: some View {
        SwiftUI.Canvas { context, size in
            var lines = Path()
            let step = size.width / Double(peaks.count)
            for (i, peak) in peaks.enumerated() {
                let x = Double(i) * step
                lines.move(to: CGPoint(x: x, y: 16 - peak * 15))
                lines.addLine(to: CGPoint(x: x, y: 16 + peak * 15))
            }
            context.stroke(lines, with: .color(.cyan.opacity(0.75)), lineWidth: max(1, step * 0.8))
        }.accessibilityLabel("Audio waveform")
    }

    private func strip(_ width: CGFloat) -> some View {
        let factor = width / state.duration
        let a = state.start * factor
        let b = state.end * factor
        let count = editor.expanded ? 20 : 12
        return ZStack(alignment: .leading) {
            if let item = editor.player.currentItem {
                HStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in
                        EditStill(item: item, seconds: (Double(index) + 0.5) * state.duration / Double(count))
                            .frame(width: width / Double(count), height: editor.expanded ? 68 : 46).clipped()
                    }
                }
            }
            Color.black.opacity(0.68).frame(width: a)
            Color.black.opacity(0.68).frame(width: max(0, width - b)).offset(x: b)
            SwiftUI.Canvas { context, size in
                var offset = 0.0
                for clip in state.clips.dropLast() {
                    offset += clip.endSeconds - clip.startSeconds
                    let x = offset * factor
                    context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.cyan))
                }
            }
            ForEach(state.ranges.indices, id: \.self) { i in
                let range = state.ranges[i]
                let length = max(1, (range.end - range.start) * factor)
                Capsule().fill(EditSurfaceStyle.overlayAccent).frame(width: length, height: 5)
                    .background { Capsule().fill(EditSurfaceStyle.ink).padding(-1) }
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 4)
                    .offset(x: range.start * factor)
                    .accessibilityLabel("Range \(i + 1)")
                    .accessibilityValue(editTime(range.start) + " to " + editTime(range.end))
            }
            RoundedRectangle(cornerRadius: 5).strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: 2)
                .background { RoundedRectangle(cornerRadius: 5).strokeBorder(EditSurfaceStyle.ink, lineWidth: 3) }
                .frame(width: max(1, b - a)).offset(x: a)
            handle(true).offset(x: min(width - 13, a))
            handle(false).offset(x: max(0, b - 13))
            playhead.offset(x: min(width - 2, state.time * factor))
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { event in
            if drag == nil {
                let x = event.startLocation.x
                let l = abs(x - a), r = abs(x - b)
                drag = min(l, r) > 15 ? .playhead : (l < r ? .start : .end)
            }
            let t = event.location.x / factor
            if drag == .playhead { editor.selectedClip = nil; editor.scrubPlayhead(t) }
            else { editor.boundary(drag == .start, t, dragging: true) }
        }.onEnded { _ in
            editor.finishDrag()
            drag = nil
        })
    }

    private var playhead: some View {
        EditSurfaceStyle.playhead.frame(width: 2)
            .background { Rectangle().fill(EditSurfaceStyle.ink).padding(.horizontal, -1) }
            .overlay(alignment: .top) {
                SwiftUI.Canvas { context, _ in
                    var triangle = Path()
                    triangle.move(to: .init(x: 1, y: 1))
                    triangle.addLine(to: .init(x: 13, y: 1))
                    triangle.addLine(to: .init(x: 7, y: 9))
                    triangle.closeSubpath()
                    context.stroke(triangle, with: .color(EditSurfaceStyle.ink), lineWidth: 2)
                    context.fill(triangle, with: .color(EditSurfaceStyle.playhead))
                }.frame(width: 14, height: 10)
            }
            .allowsHitTesting(false)
    }

    private func handle(_ first: Bool) -> some View {
        EditSurfaceStyle.overlayAccent.frame(width: 13)
            .overlay {
                Rectangle().strokeBorder(EditSurfaceStyle.ink, lineWidth: 1)
                Capsule().fill(EditSurfaceStyle.ink).frame(width: 3, height: drag == (first ? .start : .end) ? 28 : 18)
            }
            .accessibilityElement().accessibilityLabel(first ? "Selection start" : "Selection end")
            .accessibilityValue(editTime(first ? state.start : state.end))
            .accessibilityAdjustableAction { editor.nudge(first, by: $0 == .increment ? 1 : -1) }
    }
}
