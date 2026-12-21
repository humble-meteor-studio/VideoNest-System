// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The clip rail is distinct from the yellow export range. Widen small
/// items enough to keep both source handles reachable at any timeline zoom.
struct EditStripLayout {
    enum Part { case start, middle, end }
    let frames: [CGRect]
    static let spacing = 4.0
    static let handle = 14.0
    static let height = 34.0

    init(_ clips: [EditTimeline.Clip], width: Double) {
        let duration = clips.reduce(0) { $0 + ($1.endSeconds - $1.startSeconds) }
        let space = max(0, width - Double(clips.count - 1) * Self.spacing)
        let minimum = 108.0
        let extra = max(0, space - minimum * Double(clips.count))
        var x = 0.0
        frames = clips.map { clip in
            let length = clip.endSeconds - clip.startSeconds
            let w = minimum + extra * (length / max(0.000001, duration))
            defer { x += w + Self.spacing }
            return CGRect(x: x, y: 0, width: w, height: Self.height)
        }
    }

    func target(_ index: Int, translation: Double) -> Int {
        let x = frames[index].midX + translation
        let nearest = frames.indices.min { abs(frames[$0].midX - x) < abs(frames[$1].midX - x) }
        return nearest ?? index
    }

    static func removing(_ i: Int, from clips: [EditTimeline.Clip]) -> [EditTimeline.Clip]? {
        guard clips.count > 1, clips.indices.contains(i) else { return nil }
        var result = clips
        result.remove(at: i)
        return result
    }

    static func part(at x: Double, width: Double) -> Part {
        if x < handle { return .start }
        if x > width - handle { return .end }
        return .middle
    }

    static func trimmed(_ clip: EditTimeline.Clip, part: Part, delta: Double, duration: Double) -> EditTimeline.Clip {
        guard part != .middle, delta.isFinite, duration.isFinite, duration >= clip.endSeconds else { return clip }
        let minimum = min(0.01, clip.endSeconds - clip.startSeconds)
        let start = part == .start ? max(0, min(clip.endSeconds - minimum, clip.startSeconds + delta)) : clip.startSeconds
        let end = part == .end ? min(duration, max(clip.startSeconds + minimum, clip.endSeconds + delta)) : clip.endSeconds
        return .init(url: clip.url, stamp: clip.stamp, startSeconds: start, endSeconds: end)
    }
}

struct EditStripClips: View {
    @ObservedObject var editor: ClipEditor
    let state: EditTimeline
    @State private var gesture: Interaction?
    @State private var removal: Int?
    @State private var position = ScrollPosition(idType: Int.self)

    private struct Interaction {
        let index: Int
        let part: EditStripLayout.Part
        let clip: EditTimeline.Clip
        let target: Int
        let translation: Double
    }

    private var selected: Int { editor.editStripSelection(state) }

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { area in
                let layout = EditStripLayout(state.clips, width: area.size.width)
                ScrollView(.horizontal) {
                    HStack(spacing: EditStripLayout.spacing) {
                        ForEach(state.clips.indices, id: \.self) { i in
                            tile(i, layout)
                        }
                    }.scrollTargetLayout()
                }
                .previewScrub {
                    guard (layout.frames.last?.maxX ?? 0) <= area.size.width + 0.5 else { return nil }
                    return editor.beginScrub()
                }
                .scrollPosition($position)
                .scrollIndicators(.hidden)
                .onChange(of: selected, initial: true) { position.scrollTo(id: selected) }
            }
            controls
        }
        .frame(height: EditStripLayout.height)
        .alert("Remove clip from sequence?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { i in
            Button("Remove Clip") { remove(i) }
            Button("Cancel", role: .cancel) {}
        } message: { i in
            if state.clips.indices.contains(i) {
                Text("Clip \(i + 1) · \(state.clips[i].url.lastPathComponent)\nThe original file stays in place. Undo restores this clip.")
            }
        }
    }

    private var controls: some View {
        Menu {
            Button("Previous Clip") { select(selected - 1) }
                .keyboardShortcut(.leftArrow, modifiers: .option).disabled(selected == 0)
            Button("Next Clip") { select(selected + 1) }
                .keyboardShortcut(.rightArrow, modifiers: .option).disabled(selected + 1 == state.clips.count)
            Divider()
            actions(selected)
        } label: {
            Text("Clip \(selected + 1)").monospacedDigit()
        }
        .fixedSize().controlSize(.small)
        .help("Select, move or trim the clip. Option-arrows select. Shift-Option-arrows move.")
    }

    @ViewBuilder private func actions(_ i: Int) -> some View {
        let clip = state.clips[i]
        let t = state.time - offset(i)
        let length = clip.endSeconds - clip.startSeconds
        Button("Move Earlier") { move(i, to: i - 1) }
            .keyboardShortcut(.leftArrow, modifiers: [.shift, .option]).disabled(i == 0)
        Button("Move Later") { move(i, to: i + 1) }
            .keyboardShortcut(.rightArrow, modifiers: [.shift, .option]).disabled(i + 1 == state.clips.count)
        Divider()
        Button("Trim Start to Playhead") { trim(i, .start, by: t) }.disabled(t <= 0 || t >= length)
        Button("Trim End to Playhead") { trim(i, .end, by: t - length) }.disabled(t <= 0 || t >= length)
        Button("Restore Source Start") { trim(i, .start, by: -clip.startSeconds) }.disabled(clip.startSeconds <= 0)
        let duration = editor.sourceDurations[clip.url] ?? clip.endSeconds
        Button("Restore Source End") { trim(i, .end, by: duration - clip.endSeconds) }.disabled(duration <= clip.endSeconds)
        Divider()
        Button("Remove from Sequence…") { requestRemoval(i) }.disabled(state.clips.count <= 1)
    }

    private func tile(_ i: Int, _ layout: EditStripLayout) -> some View {
        let active = gesture?.index == i
        let clip = active ? (gesture?.clip ?? state.clips[i]) : state.clips[i]
        let width = layout.frames[i].width
        let selected = active || (gesture == nil && i == self.selected)
        let detail = editTime(clip.startSeconds) + " – " + editTime(clip.endSeconds)
        let name = "\(i + 1) · " + clip.url.lastPathComponent
        return tileLabel(i, width: width, name: name, detail: detail, selected: selected)
        .contentShape(Rectangle())
        .overlay {
            EditStripPointer { start, delta, finished in
                interaction(i, layout, start: start.x, translation: delta.width, finished: finished)
            }.accessibilityHidden(true)
        }
        .contextMenu { actions(i) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clip " + name).accessibilityValue(detail)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select(i) }
        .accessibilityActions { actions(i) }
        .help(name + " · " + detail + "\nDrag the center to reorder or the edges to trim this clip.")
    }

    private func tileLabel(_ i: Int, width: Double, name: String, detail: String, selected: Bool) -> some View {
        let active = gesture?.index == i
        let moving = active && gesture?.part == .middle
        let drop = gesture?.target == i && !active
        let clip = gesture?.clip ?? state.clips[i]
        return HStack(spacing: 0) {
            grip(first: true, active: selected)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.caption.weight(.medium)).truncationMode(.middle)
                if width > 166 {
                    Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(EditSurfaceStyle.text)
                }
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            grip(first: false, active: selected)
        }
        .frame(width: width, height: EditStripLayout.height)
        .background(selected ? EditSurfaceStyle.overlayAccent.opacity(0.18) : Color.white.opacity(0.09), in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(drop || selected ? EditSurfaceStyle.overlayAccent : Color.clear, lineWidth: 2)
        }
        .overlay {
            if drop, let gesture {
                Capsule().fill(EditSurfaceStyle.overlayAccent).frame(width: 4)
                    .frame(maxWidth: .infinity, alignment: i < gesture.index ? .leading : .trailing)
            }
            if active, let gesture, gesture.part != .middle {
                let left = gesture.part == .start
                let pixels = min(width, abs(gesture.translation))
                let extending = left ? gesture.translation < 0 : gesture.translation > 0
                Rectangle().fill(extending ? Color.green.opacity(0.25) : Color.orange.opacity(0.28))
                    .frame(width: pixels).frame(maxWidth: .infinity, alignment: left ? .leading : .trailing)
            }
            if moving, let gesture {
                Text("Move to \(gesture.target + 1)").font(.caption.bold()).padding(4).background(.black, in: .capsule)
            } else if active, width <= 166 {
                Text(editTime(gesture?.part == .start ? clip.startSeconds : clip.endSeconds))
                    .font(.caption.monospacedDigit()).padding(3).background(.black, in: .capsule)
            }
        }
    }

    private func grip(first: Bool, active: Bool) -> some View {
        Image(systemName: first ? "chevron.compact.left" : "chevron.compact.right")
            .font(.body.bold()).foregroundStyle(active ? EditSurfaceStyle.overlayAccent : Color.secondary)
            .frame(width: EditStripLayout.handle, height: EditStripLayout.height)
    }

    private func interaction(_ i: Int, _ layout: EditStripLayout, start: Double, translation dx: Double, finished: Bool) {
        guard editor.busy == nil, editor.timeline?.clips == state.clips else { gesture = nil; return }
        if gesture == nil { editor.stop() }
        let width = layout.frames[i].width
        let part = EditStripLayout.part(at: start, width: width)
        let clip = state.clips[i]
        let delta = dx * (clip.endSeconds - clip.startSeconds) / width
        let value = EditStripLayout.trimmed(clip, part: part, delta: delta,
            duration: editor.sourceDurations[clip.url] ?? clip.endSeconds)
        let target = part == .middle ? layout.target(i, translation: dx) : i
        if finished {
            gesture = nil
            if abs(dx) < 3 { select(i) }
            else if part == .middle { move(i, to: target) }
            else { replace(i, with: value, end: part == .end) }
        } else {
            gesture = Interaction(index: i, part: part, clip: value, target: target, translation: dx)
        }
    }

    private func offset(_ i: Int) -> Double {
        state.clips.prefix(i).reduce(0) { $0 + ($1.endSeconds - $1.startSeconds) }
    }

    private func select(_ i: Int) {
        editor.editStripSelect(i)
    }

    private func move(_ i: Int, to destination: Int) {
        editor.editStripMove(i, to: destination)
    }

    private func trim(_ i: Int, _ part: EditStripLayout.Part, by delta: Double) {
        let clip = state.clips[i]
        let value = EditStripLayout.trimmed(clip, part: part, delta: delta,
            duration: editor.sourceDurations[clip.url] ?? clip.endSeconds)
        replace(i, with: value, end: part == .end)
    }

    private func replace(_ i: Int, with clip: EditTimeline.Clip, end: Bool) {
        guard clip != state.clips[i] else { return }
        var clips = state.clips
        clips[i] = clip
        editor.editStripCommit(clips, from: state, selected: i, end: end)
    }

    private func requestRemoval(_ i: Int) {
        guard state.clips.count > 1 else { return }
        editor.stop()
        removal = i
    }

    private func remove(_ i: Int) {
        guard let clips = EditStripLayout.removing(i, from: state.clips) else { return }
        editor.editStripCommit(clips, from: state, selected: min(i, clips.count - 1))
    }

}

@MainActor extension ClipEditor {
    func editStripSelection(_ state: EditTimeline) -> Int {
        if let index = selectedClip, state.clips.indices.contains(index) { return index }
        var end = 0.0
        for (index, clip) in state.clips.enumerated() {
            end += clip.endSeconds - clip.startSeconds
            if state.time < end { return index }
        }
        return max(0, state.clips.count - 1)
    }

    func editStripShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !focus, event.type == .keyDown, let timeline,
              !(event.window?.firstResponder is NSTextView), event.window?.attachedSheet == nil,
              flags == .option || flags == [.shift, .option], event.keyCode == 123 || event.keyCode == 124 else {
            return false
        }
        guard busy == nil, !event.isARepeat else { return true }
        let i = editStripSelection(timeline)
        let next = i + (event.keyCode == 123 ? -1 : 1)
        if flags.contains(.shift) { editStripMove(i, to: next) }
        else { editStripSelect(next) }
        return true
    }

    fileprivate func editStripSelect(_ i: Int) {
        guard let timeline, timeline.clips.indices.contains(i) else { return }
        selectedClip = i
        seek(timeline.clips.prefix(i).reduce(0) { $0 + ($1.endSeconds - $1.startSeconds) })
    }

    fileprivate func editStripMove(_ i: Int, to destination: Int) {
        guard let timeline, timeline.clips.indices.contains(i), timeline.clips.indices.contains(destination) else { return }
        if destination == i { editStripSelect(i); return }
        var clips = timeline.clips
        let clip = clips.remove(at: i)
        clips.insert(clip, at: destination)
        editStripCommit(clips, from: timeline, selected: destination)
    }

    fileprivate func editStripCommit(_ clips: [EditTimeline.Clip], from state: EditTimeline, selected: Int, end: Bool = false) {
        guard timeline?.clips == state.clips, busy == nil else { return }
        let offset = clips.prefix(selected).reduce(0) { $0 + ($1.endSeconds - $1.startSeconds) }
        let clip = clips[selected]
        let target = offset + (end ? max(0, clip.endSeconds - clip.startSeconds - 0.00001) : 0)
        apply { $0.replace(clips, at: target) }
    }
}

/// Own primary mouse drags even when the pointer leaves a short clip or the
/// scroll viewport. The scroll view still handles trackpad scrolling.
struct EditStripPointer: NSViewRepresentable {
    let drag: (CGPoint, CGSize, Bool) -> Void

    final class Surface: NSView {
        var drag: ((CGPoint, CGSize, Bool) -> Void)?
        private var start: CGPoint?
        override var isFlipped: Bool { true }
        private func translation(_ event: NSEvent, since origin: CGPoint) -> CGSize {
            let point = convert(event.locationInWindow, from: nil)
            return CGSize(width: point.x - origin.x, height: point.y - origin.y)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
                return nil
            }
            return super.hitTest(point)
        }
        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            start = point
            drag?(point, .zero, false)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            drag?(start, translation(event, since: start), false)
        }
        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            drag?(start, translation(event, since: start), true)
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ nsView: Surface, context: Context) { nsView.drag = drag }
}
