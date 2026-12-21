// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension NLEClip {
    // First timeline tick at which a half-open source boundary is reached.
    // Use the renderer's integer rounding, including reversed clips.
    func markerBoundary77(_ tick: Int64) -> Int64 {
        let back = reverse == true
        if tick <= sourceIn { return back ? end : start }
        if tick >= sourceOut { return back ? start : end }
        if ramp == nil || ramp == 0 {
            let amount = back ? sourceOut - tick : tick - sourceIn
            let span = Int128(sourceOut - sourceIn)
            return start + Int64((Int128(amount) * Int128(duration) + span - 1) / span)
        }
        var lo = start, hi = end
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            guard let source = sourceTime(at: mid) else { break }
            if back ? source >= tick : source < tick { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func markerDelta77(from a: Int64, to b: Int64) -> Int64 {
        if ramp != nil, ramp != 0 {
            func boundary(_ tick: Int64) -> Int64 {
                if tick >= end { return reverse == true ? sourceIn : sourceOut }
                let time = sourceTime(at:max(start,tick)) ?? sourceIn
                return reverse == true ? time + 1 : time
            }
            return boundary(b) - boundary(a)
        }
        let diff = Int128(b - a) * Int128(sourceOut - sourceIn) / Int128(duration)
        return Int64(clamping: reverse == true ? -diff : diff)
    }
}

/// A viewport, not a document-sized view. Even at frame zoom a two-hour
/// sequence only asks for thumbnails and waveform columns on screen.
private struct TimelineScale {
    let width: CGFloat
    let frame: Int64
    let length: Int64
    let span: Int64
    let first: Int64
    var last: Int64 { first + span }
    var visible: Range<Int64> { first..<last }
    var maxZoom: Double { max(0, log2(Double(length) / Double(frame))) }

    init(width: CGFloat, duration: Int64, frame: Int64, offset: Int64, zoom: Double) {
        self.width = max(1, width)
        self.frame = max(1, frame)
        length = max(duration, self.frame)
        let fraction = Double(length) / exp2(max(0, zoom))
        span = zoom <= 0 ? length : min(length, max(self.frame, Int64(exactly: fraction.rounded()) ?? length))
        first = min(max(0, offset), length - span)
    }

    func x(_ time: Int64) -> CGFloat { CGFloat(time - first) * width / CGFloat(span) }

    func delta(_ points: CGFloat) -> Int64 {
        let ticks = (Double(points / width) * Double(span)).rounded()
        return Int64(exactly: ticks) ?? (points > 0 ? .max : .min)
    }

    func moved(_ time: Int64, _ points: CGFloat) -> Int64 {
        max(0, Int64(clamping: Int128(time) + Int128(delta(points))))
    }

    func aligned(_ time: Int64) -> Int64 {
        Int64(clamping: (Int128(time) + Int128(frame / 2)) / Int128(frame) * Int128(frame))
    }

    func time(_ x: CGFloat) -> Int64 {
        let tick = min(last - 1, max(first, moved(first, x)))
        return tick / frame * frame
    }
}

struct NLETimelineView: View {
    @ObservedObject var model: SequenceEditor
    let manageTracks: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let project: NLEProject
    let sequence: NLESequence
    @ObservedObject var player: NLEPlayback
    private var position: Int64 { player.position }
    @Binding var selection: Set<UUID>
    let seek: (Int64) -> Void
    let edit: (NLEEdit) -> Void
    let command: (String) -> Void
    let moveMark: (UUID, Int64) -> Void
    var offline: Set<UUID> = []
    var moveClip: ((UUID, UUID, Int64) -> Void)?
    var dropSource: ((URL, Int64, UUID, Bool) -> Void)?

    let trackAction: (UUID, NLETrackChange) -> Void
    let roll: (UUID, Int64) -> Void
    let editKey: (NLEClip, Result<NLEClip, Error>) -> Void
    let resize: (CGFloat?) -> Void
    let beginDrag: () -> Void
    @State private var automation = false
    @State private var property = NLEKeyframe.Property.opacity
    @State private var rowSize: CGFloat?
    @State private var rowSizes: [UUID: CGFloat] = [:]
    @State private var fit = false
    @State private var viewport: CGFloat = 280
    @State private var offset: Int64 = 0
    @State private var zoom: Double = 0
    @State private var gestureWidth: CGFloat?
    @State private var pinch: (level: Double, time: Int64, x: CGFloat)?
    @State private var magnetic = true
    @State private var follow = true
    @State private var drag: Drag?
    @State private var hover: Hover?
    private let gutter: CGFloat = 208

    private var playhead: Color {
        scheme == .dark ? EditSurfaceStyle.playhead : Color(red: 0.89, green: 0.21, blue: 0.15)
    }

    private var displayRows: [TimelineTrackRow] {
        TimelineTrackRow.rows(sequence, routing: model.routing)
    }

    private func height(_ track: NLETrack) -> CGFloat {
        let fitted = TimelineLayout.fitRows(sequence.tracks.count, in: viewport)
        if fit { return fitted }
        if let size = rowSizes[track.id] ?? rowSize { return size }
        return sequence.tracks.count <= 6 ? min(40, fitted) : 40
    }

    private struct Drag {
        enum Edge { case start, end, body }
        let id: UUID
        let edge: Edge
        let origin: Int64
        let time: Int64
        var split = false
        var rolling: UUID?
        var wantsRoll = false
        var partners = Set<UUID>()
        var selection = Set<UUID>()
        var incoming: TrimSample?
        var outgoing: TrimSample?
        var target: UUID?
        var affected = Set<UUID>()
        var guide: Int64?
        var status = ""
        var blocked = false
        func shift(_ scale: TimelineScale) -> CGFloat { scale.x(time) - scale.x(origin) }
    }

    private struct Hover {
        let track: UUID
        let time: Int64
        let overwrite: Bool
    }

    private var frame: Int64 { sequence.settings.frameDuration ?? NLETime.scale / 25 }

    var body: some View {
        GeometryReader { area in
            let scale = TimelineScale(width: (gestureWidth ?? area.size.width) - gutter, duration: model.indexed.duration,
                                      frame: frame, offset: offset, zoom: zoom)
            let rows = displayRows
            VStack(spacing: 0) {
                controls(scale)
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 1) {
                        ruler(scale, rows)
                        if !sequence.marks.isEmpty { markers(scale) }
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 2) {
                                ForEach(sequence.pictureLayers ?? []) { layer in
                                    LayerRow79(model:model,layer:layer,scale:scale,gutter:gutter,sequenceID:sequence.id)
                                }
                                ForEach(rows) { item in row(item, scale) }
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
                    }
                    if scale.visible.contains(position) {
                        Rectangle().fill(.black.opacity(0.85)).frame(width: contrast == .increased ? 5 : 4)
                            .overlay { Rectangle().fill(playhead).padding(.horizontal, 1) }
                            .overlay(alignment: .top) {
                                Image(systemName: "arrowtriangle.down.fill").font(.system(size: 12))
                                    .foregroundStyle(playhead).shadow(color: .black, radius: 1)
                            }
                            .offset(x: gutter + scale.x(position)).allowsHitTesting(false)
                    }
                    if let drag, !model.cancelTimelineDrag {
                        if let guide = drag.guide, !drag.blocked, scale.visible.contains(guide) {
                            Rectangle().fill(EditSurfaceStyle.accent).frame(width: 1.5)
                                .offset(x: gutter + scale.x(guide)).allowsHitTesting(false)
                        }
                        Text(drag.status + "  Δ " + String((drag.time - drag.origin) / max(frame, 1)) + " f  →  " + timeLabel(drag.guide ?? drag.time))
                            .font(.caption2.monospacedDigit()).padding(4).background(.regularMaterial, in: Capsule())
                            .foregroundStyle(drag.blocked ? Color.orange : Color.primary)
                            .offset(x: gutter)
                            .allowsHitTesting(false)
                        if !drag.blocked && (drag.incoming != nil || drag.outgoing != nil) {
                            HStack(spacing: 2) {
                                if let sample = drag.outgoing { TrimStill(sample: sample, label: "Out") }
                                if let sample = drag.incoming { TrimStill(sample: sample, label: "In") }
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.top, 24).allowsHitTesting(false)
                        }
                    } else if let hover, let row = sequence.tracks.first(where: { $0.id == hover.track }) {
                        Text(hoverLabel(hover, row))
                            .font(.caption.monospacedDigit()).lineLimit(1).padding(4)
                            .background(.regularMaterial, in: Capsule()).offset(x: gutter).allowsHitTesting(false)
                    }
                }
                .clipped()
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    let x = min(scale.width, max(0, value.startAnchor.x * area.size.width - gutter))
                    let anchor = pinch ?? (level: zoom, time: scale.moved(scale.first, x), x: x)
                    pinch = anchor
                    changeZoom(anchor.level + log2(value.magnification), scale, time: anchor.time, x: anchor.x)
                }.onEnded { _ in pinch = nil })
                if scale.length > scale.span {
                    Slider(value: Binding(get: { Double(scale.first) }, set: { offset = Int64(exactly: $0.rounded()) ?? 0 }),
                           in: 0...Double(scale.length - scale.span))
                        .amberControl().controlSize(.mini).padding(.leading, gutter).accessibilityLabel("Timeline position")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Timeline")
            .background(EditSurfaceStyle.base)
            .accessibilityValue(model.mode.rawValue + " · " + EditSurfaceStyle.time(position))
            .onChange(of: position) {
                if follow && !scale.visible.contains(position) { offset = max(0, position - scale.span / 4) }
            }
            .onChange(of: sequence.id) { old, new in
                model.studioViewports[old] = (zoom, offset)
                model.studioTrackSizes[old] = (rowSize, rowSizes, fit)
                restoreViewport(new)
            }
        }
        .frame(minHeight: 145)
        .onAppear { restoreViewport(sequence.id) }
        .onChange(of: zoom) { model.studioViewports[sequence.id] = (zoom, offset) }
        .onChange(of: rowSize) { model.studioTrackSizes[sequence.id] = (rowSize, rowSizes, fit) }
        .onChange(of: rowSizes) { model.studioTrackSizes[sequence.id] = (rowSize, rowSizes, fit) }
        .onDisappear {
            model.studioViewports[sequence.id] = (zoom, offset)
            model.studioTrackSizes[sequence.id] = (rowSize, rowSizes, fit)
            finishGesture()
            hover = nil
        }
    }

    private func timeLabel(_ time: Int64) -> String {
        String(format: "%.3f s · %lld f", Double(time) / Double(NLETime.scale), time / frame)
    }

    private func changeZoom(_ level: Double, _ scale: TimelineScale, time: Int64? = nil, x: CGFloat? = nil) {
        let value = min(scale.maxZoom, max(0, level))
        let next = TimelineScale(width: scale.width, duration: scale.length, frame: frame, offset: 0, zoom: value)
        let anchor = time ?? min(scale.length, max(0, position))
        let point = x ?? (scale.visible.contains(anchor) ? scale.x(anchor) : scale.width / 2)
        offset = min(next.length - next.span, max(0, anchor - next.delta(point)))
        zoom = value
    }

    private func restoreViewport(_ id: UUID) {
        let saved = model.studioViewports[id]
        (rowSize, rowSizes, fit) = model.studioTrackSizes[id] ?? (nil, [:], false)
        zoom = saved?.zoom ?? 0
        offset = saved?.offset ?? 0
        finishGesture()
        hover = nil
    }

    private func finishGesture() {
        drag = nil
        gestureWidth = nil
        model.draggingTimeline = false
        if model.cancelTimelineDrag { model.cancelTimelineDrag = false }
        NSCursor.arrow.set()
    }

    private func controls(_ scale: TimelineScale) -> some View {
        let compact = scale.width + gutter < 1_060
        return HStack(spacing: 6) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Editing mode", selection: $model.mode) {
                        ForEach(SequenceEditor.Mode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode).disabled(mode == .trim && model.selected == nil)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Text(model.mode == .quick ? "Cut" : model.mode == .trim ? "Focus Trim" : "Precision")
                        .font(EditSurfaceStyle.command)
                }.accessibilityLabel("Editing mode").accessibilityValue(model.mode.rawValue)
                .help("Editing mode · Select one clip to use Focus Trim")
                if scale.width + gutter >= 1_190 && !automation {
                    Text(sequence.settings.frameRateLabel)
                        .foregroundStyle(.secondary).font(EditSurfaceStyle.metadata)
                }
            }.fixedSize()
            SequenceTimelineTools(model: model, compact: compact || automation)
            Spacer(minLength: 0)
            if model.mode == .precision {
                SequenceCutControls(model: model).frame(width: 135)
            }
            Spacer(minLength: 0)
            navigation(scale, compact: compact)
        }.controlSize(.small).frame(height: 38)
    }

    private func navigation(_ scale: TimelineScale, compact: Bool) -> some View {
        HStack(spacing: 6) {
            Menu {
                Button("Manage Tracks…", action: manageTracks)
                Divider()
                Button("Fit All Tracks") {
                    fit = true
                    resize(CGFloat(sequence.tracks.count) * 44 + 88)
                }
                ForEach([26, 40, 42, 64, 96], id: \.self) { size in
                    Button("All tracks · \(size) pt") {
                        rowSize = CGFloat(size); rowSizes.removeAll(); fit = false
                    }
                }
                Button("Reset Layout") {
                    rowSize = nil; rowSizes.removeAll(); fit = false; resize(nil)
                }
            } label: { Label("Track height", systemImage: "arrow.up.and.down.text.horizontal") }
            .fixedSize().help("Fit all tracks or choose a row height. Right-click a track name for individual height.")
            Toggle("Edit curves", systemImage: "waveform.path.ecg", isOn: $automation)
                .help("Edit curves · Click to add, drag a key to move. Shift-drag to set an audio range. Turn off to trim clips.")
                .onChange(of: automation) { _, on in
                    if on && (rowSize ?? 40) < 64 { rowSize = 64; fit = false }
                }
            if automation {
                Menu {
                    ForEach(NLEKeyframe.Property.allCases.filter { $0 != .gain }, id: \.self) { item in
                        Button(item.rawValue.capitalized) { property = item }
                    }
                } label: {
                    if scale.width + gutter < 970 { Image(systemName: "diamond") }
                    else { Text(property.rawValue.capitalized) }
                }.accessibilityLabel("Keyframe property").accessibilityValue(property.rawValue)
                .fixedSize().help("Video parameter · Audio always shows gain")
            }
            Toggle("Snap", systemImage: "point.topleft.down.to.point.bottomright.curvepath", isOn: $magnetic)
                .help("Snap to cuts, marks and the playhead · Hold Control for free movement")
            Toggle("Follow", systemImage: "scope", isOn: $follow).help("Follow playhead")
            Button("Fit", systemImage: "arrow.left.and.right") { changeZoom(0, scale) }.help("Fit sequence")
            Button("Zoom out", systemImage: "minus.magnifyingglass") { changeZoom(zoom - 1, scale) }
                .disabled(zoom == 0)
            if scale.width + gutter >= (automation ? 1_030 : 940) {
                Slider(value: Binding(get: { min(zoom, scale.maxZoom) }, set: { changeZoom($0, scale) }),
                   in: 0...max(0.001, scale.maxZoom))
                .frame(minWidth: 42, idealWidth: 80, maxWidth: compact ? 65 : 106).disabled(scale.maxZoom == 0)
                .tint(EditSurfaceStyle.icon).accessibilityLabel("Timeline zoom")
            }
            Button("Zoom in", systemImage: "plus.magnifyingglass") { changeZoom(zoom + 1, scale) }
                .disabled(zoom >= scale.maxZoom)
        }
        .labelStyle(.iconOnly).toggleStyle(AmberPanelStyle(compact: true))
    }

    private func ruler(_ scale: TimelineScale, _ rows: [TimelineTrackRow]) -> some View {
        HStack(spacing: 0) {
            SequenceTargetMenu(model: model, rows: rows, manage: manageTracks)
                .frame(width: gutter, alignment: .leading)
            SwiftUI.Canvas { context, size in
                // Choose a readable time grid and keep its origin stable while panning.
                let divisions = max(1, Int(size.width / 104))
                let minimum = max(1, scale.span / Int64(divisions))
                let seconds = NLETime.scale
                let intervals: [Int64] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1_800, 3_600]
                let step = minimum < seconds
                    ? ((minimum - 1) / scale.frame + 1) * scale.frame
                    : intervals.first(where: { $0 * seconds >= minimum }).map { $0 * seconds } ?? minimum
                let start = (scale.first / step) * step
                for i in 0...(divisions * 2 + 1) {
                    let t = Int64(clamping: Int128(start) + Int128(i) * Int128(step))
                    if t >= scale.last { break }
                    let x = scale.x(t)
                    if step >= scale.frame * 5 {
                        let space = CGFloat(step) * scale.width / CGFloat(scale.span) / 5
                        for tick in 1...4 {
                            let mark = x + CGFloat(tick) * space
                            context.fill(Path(CGRect(x: mark, y: 17, width: 1, height: 5)), with: .foreground)
                        }
                    }
                    guard t >= scale.first else { continue }
                    context.fill(Path(CGRect(x: x, y: 10, width: 1, height: 12)), with: .foreground)
                    let label = step < seconds ? String(t / scale.frame) + " f"
                        : String(EditSurfaceStyle.time(t).dropLast(4))
                    if x + 72 <= size.width {
                        context.draw(Text(label).font(EditSurfaceStyle.clock), at: CGPoint(x: x + 6, y: 9), anchor: .leading)
                    }
                }
            }
            .foregroundStyle(.secondary).frame(width: scale.width, height: 22).clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { seek(scale.time($0.location.x)) })
            .accessibilityLabel("Seek in timeline").accessibilityValue(timeLabel(position))
        }.frame(height: 24)
    }

    private func tint(_ kind: NLETrack.Kind, role: NLEAudioSettings.Role?) -> Color {
        if kind == .video { return EditSurfaceStyle.videoTrack }
        switch role {
        case .voice: return Color(red: 0.09, green: 0.36, blue: 0.33)
        case .music: return Color(red: 0.33, green: 0.25, blue: 0.46)
        default: return EditSurfaceStyle.audioTrack
        }
    }

    private func trackLabel(_ row: TimelineTrackRow) -> some View {
        let track = row.track
        return HStack(spacing: 5) {
            HStack(spacing: 2) {
                if row.targeted { Image(systemName: "arrow.right").font(.caption2.bold()).foregroundStyle(EditSurfaceStyle.overlayAccent) }
                Text(row.code).font(EditSurfaceStyle.clock)
            }
            .foregroundStyle(.white).padding(.horizontal, 4)
            .frame(minWidth: 42, minHeight: 21)
            .background(track.kind == .video ? EditSurfaceStyle.videoTrack : EditSurfaceStyle.audioTrack, in: .rect(cornerRadius: 4))
            .overlay {
                if row.targeted {
                    RoundedRectangle(cornerRadius: 5).inset(by: -1).stroke(EditSurfaceStyle.overlayAccent, lineWidth: contrast == .increased ? 3 : 2)
                }
            }
            if track.name != row.code {
                Text(track.name).font(EditSurfaceStyle.metadata).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func trackTarget(_ row: TimelineTrackRow) -> some View {
        let track = row.track
        let locked = track.locked
        return Group {
            if locked {
                trackLabel(row).accessibilityElement(children: .combine)
            } else {
                Button {
                    if track.kind == .video { model.routing.video = .track(track.id) }
                    else { model.routing.audio = .track(track.id) }
                } label: {
                    trackLabel(row)
                }.buttonStyle(.plain).disabled(model.busy != nil)
            }
        }
        .accessibilityLabel("Target " + row.title)
        .accessibilityValue(locked ? "Locked" : row.targeted ? "On" : "Off")
        .accessibilityAddTraits(row.targeted ? .isSelected : [])
        .help(row.title + (locked ? " · Locked" : " · Click to target") + " · Right-click to change height")
        .contextMenu {
            ForEach([26, 40, 42, 64, 96, 128], id: \.self) { h in
                Button("Track height · \(h) pt") { fit = false; rowSizes[track.id] = CGFloat(h) }
            }
            Button("Use Default Height") { rowSizes[track.id] = nil }
        }
    }

    private func trackHeader(_ row: TimelineTrackRow) -> some View {
        let track = row.track
        let locked = track.locked
        return HStack(spacing: 3) {
            trackTarget(row)
            trackButton(track, locked ? "Unlock" : "Lock", locked ? "lock.fill" : "lock.open", locked, .lock(!locked))
            HStack(spacing: 3) {
                trackButton(track, "Sync Lock", "link", track.syncLocked == true, .syncLock(track.syncLocked != true))
                if track.kind == .video {
                    trackButton(track, track.hidden == true ? "Show" : "Hide", track.hidden == true ? "eye.slash" : "eye",
                                track.hidden == true, .hide(track.hidden != true))
                } else {
                    trackButton(track, "Mute", "m.square", track.muted == true, .mute(track.muted != true))
                    trackButton(track, "Solo", "s.square", track.solo == true, .solo(track.solo != true))
                }
            }.disabled(locked)
        }.padding(.horizontal, 4).frame(width: gutter)
    }

    private func trackButton(_ track: NLETrack, _ label: String, _ symbol: String,
                             _ active: Bool, _ change: NLETrackChange) -> some View {
        Button { trackAction(track.id, change) } label: {
            Image(systemName: symbol).frame(width: 20, height: 22)
                .foregroundStyle(active ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
                .background(active ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeControlFill) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    if active { RoundedRectangle(cornerRadius: 4).strokeBorder(EditSurfaceStyle.accent, lineWidth: 1) }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel(label + " · " + track.name)
        .accessibilityValue(active ? "On" : "Off")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(label + " · " + track.name)
    }

    private func row(_ item: TimelineTrackRow, _ scale: TimelineScale) -> some View {
        let track = item.track
        return HStack(spacing: 0) {
            trackHeader(item)
            ZStack(alignment: .leading) {
                Rectangle().fill(scheme == .dark ? EditSurfaceStyle.panel : Color.primary.opacity(0.06))
                    .contentShape(Rectangle())
                    .onTapGesture { location in selection.removeAll(); seek(scale.time(location.x)) }
                ForEach(model.indexed.tracks[track.id]?.visible(scale.visible) ?? []) { clip in
                    tile(clip, track, scale)
                }
            }
            .frame(width: scale.width, height: height(track)).clipped().coordinateSpace(name: track.id)
            .overlay {
                if track.locked {
                    SwiftUI.Canvas { context, size in
                        var stripes = Path()
                        for x in stride(from: CGFloat.zero, to: size.width + size.height, by: 9) {
                            stripes.move(to: CGPoint(x: x, y: 0))
                            stripes.addLine(to: CGPoint(x: x - size.height, y: size.height))
                        }
                        context.stroke(stripes, with: .color(.primary.opacity(0.12)), lineWidth: 3)
                    }.allowsHitTesting(false)
                }
                if hover?.track == track.id || drag?.target == track.id {
                    Rectangle().strokeBorder(track.locked || drag?.blocked == true ? Color.red : EditSurfaceStyle.accent,
                                             lineWidth: 2).allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL, .url], delegate: MediaDrop(
                target: track.id, scale: scale, hover: $hover, drop: dropSource))
        }
    }

    private func title(_ clip: NLEClip) -> String {
        if !clip.name.isEmpty { return clip.name }
        return model.indexed.sources[clip.sourceID]?.url.lastPathComponent ?? "Missing source"
    }

    private func hoverLabel(_ value: Hover, _ track: NLETrack) -> String {
        if track.locked { return "Blocked · \(track.name) is locked" }
        let candidates = track.clips.filter { $0.end > value.time }
        let names = candidates.prefix(3).map(title).joined(separator: ", ")
        let verb = value.overwrite ? "Overwrite · may replace" : "Insert · move or split"
        let tail = candidates.count > 3 ? " +\(candidates.count - 3)" : ""
        return "\(track.name) · \(timeLabel(value.time)) · " +
            (candidates.isEmpty ? "Empty space" : "\(verb) \(names)\(tail)")
    }

    private struct MediaDrop: DropDelegate {
        let target: UUID
        let scale: TimelineScale
        @Binding var hover: Hover?
        let drop: ((URL, Int64, UUID, Bool) -> Void)?

        func dropUpdated(info: DropInfo) -> DropProposal? {
            hover = Hover(track: target, time: scale.time(info.location.x), overwrite: NSEvent.modifierFlags.contains(.option))
            return DropProposal(operation: .copy)
        }

        func dropExited(info: DropInfo) { if hover?.track == target { hover = nil } }

        func performDrop(info: DropInfo) -> Bool {
            let time = scale.time(info.location.x)
            let overwrite = NSEvent.modifierFlags.contains(.option)
            hover = nil
            let providers = info.itemProviders(for: [.fileURL, .url])
            guard let drop, providers.count == 1, let provider = providers.first else { return false }
            let action: @MainActor @Sendable (URL) -> Void = { url in drop(url, time, target, overwrite) }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { Task { @MainActor in action(url) } }
            }
            return true
        }
    }

    @ViewBuilder private func motionOverlay(_ clip: NLEClip, _ scale: TimelineScale, _ start: Int64) -> some View {
            if clip.keyframes != nil || clip.transition != nil || clip.audioCrossfade != nil || clip.audio != nil {
                SwiftUI.Canvas { context, size in
                    if let d = clip.transition?.duration ?? clip.audioCrossfade {
                        let x = scale.x(clip.start) - scale.x(start)
                        let end = scale.x(clip.start + d) - scale.x(start)
                        let y = min(23, size.height - 7)
                        context.fill(Path(CGRect(x: x, y: y, width: end - x, height: 6)), with: .color(.purple))
                        var seam = Path()
                        seam.move(to: CGPoint(x: x, y: y + 6))
                        seam.addLine(to: CGPoint(x: end, y: y))
                        context.stroke(seam, with: .color(.white), lineWidth: 1)
                    }
                    if let audio = clip.audio {
                        for head in [true, false] {
                            let duration = min(clip.duration, head ? audio.fadeIn : audio.fadeOut)
                            guard duration > 0 else { continue }
                            let a = scale.x(head ? clip.start : clip.end) - scale.x(start)
                            let b = scale.x(head ? clip.start + duration : clip.end - duration) - scale.x(start)
                            var path = Path()
                            path.move(to: CGPoint(x: a, y: size.height - 2))
                            let top: CGFloat = size.width < 80 ? 3 : min(23, size.height - 6)
                            path.addQuadCurve(to: CGPoint(x: b, y: top), control: CGPoint(x: (a+b)/2, y: top))
                            context.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: 3)
                            context.stroke(path, with: .color(.white), lineWidth: 1.5)
                        }
                    }
                    for k in clip.keyframes ?? [] {
                        guard let time = clip.sequenceTime(for: k) else { continue }
                        let x = scale.x(time) - scale.x(start)
                        let y = size.height - 7
                        var p = Path()
                        p.move(to: CGPoint(x: x, y: y-5))
                        p.addLine(to: CGPoint(x: x+5, y: y))
                        p.addLine(to: CGPoint(x: x, y: y+5))
                        p.addLine(to: CGPoint(x: x-5, y: y))
                        p.closeSubpath()
                        context.stroke(p, with: .color(.black.opacity(0.85)), lineWidth: 2)
                        context.fill(p, with: .color(EditSurfaceStyle.key))
                    }
                }.allowsHitTesting(false)
            }
    }

    private func tile(_ clip: NLEClip, _ track: NLETrack, _ scale: TimelineScale) -> some View {
        let start = max(scale.first, clip.start)
        let stop = min(scale.last, clip.end)
        let width = max(1, scale.x(stop) - scale.x(start))
        let source = model.indexed.sources[clip.sourceID]
        let name = title(clip)
        let selected = selection.contains(clip.id)
        let tint = tint(track.kind, role: clip.audio?.role)
        let missing = source == nil || offline.contains(clip.sourceID)
        let details = (missing ? " · Offline" : "") + (track.locked ? " · Locked" : "")
        let moving = drag?.affected.contains(clip.id) == true || drag?.partners.contains(clip.id) == true ? drag : nil
        let shift = min(scale.width, max(-scale.width, moving?.shift(scale) ?? 0))
        let edge = moving?.partners.contains(clip.id) == true ? (moving?.edge == .end ? Drag.Edge.start : .end) : moving?.edge
        let left = edge == .end ? 0 : shift
        let right = edge == .start ? 0 : shift
        let h = height(track) - 1
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3).fill(missing ? Color(red: 0.51, green: 0.23, blue: 0.15) : tint)
            if let source, !missing, width >= (track.kind == .video ? 28 : 8) {
                TimelineMedia(source: source, clip: clip, range: start..<stop, width: width, height: h,
                              audio: track.kind == .audio, active: selected || (clip.start..<clip.end).contains(position))
                    .allowsHitTesting(false)
            } else if missing && width > 16 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white).padding(5)
            }
            if !automation { motionOverlay(clip, scale, start) }
            if let motion = clip.motion77 {
                TrackingWarnings77(clip:clip, motion:motion, start:start, stop:stop, width:width)
                    .offset(y:max(0,h-6)).allowsHitTesting(false)
            }
            if width >= 80 {
                let ordinal = model.indexed.tracks[track.id]?.ordinal(at: clip.start) ?? 1
                Text("#\(ordinal) " + (clip.groupID != nil ? "G · " : "") + name)
                    .font(EditSurfaceStyle.metadata.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(contrast == .increased || reduceTransparency ? 1 : 0.8), in: .rect(cornerRadius: 3))
                    .padding(.leading, missing ? 24 : selected ? 9 : 4)
                    .padding(.trailing, selected ? 9 : 4).padding(.top, 3)
                if let delta = sequence.syncDelta(clip), delta != 0 {
                    Text(String(format: "Sync %+.3f s", Double(delta) / Double(NLETime.scale)))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.orange)
                        .padding(2).background(.black.opacity(0.85)).offset(y: 20)
                }
            }
            if selected && width >= 24 {
                HStack {
                    if start == clip.start { Capsule().frame(width: 3) }
                    Spacer()
                    if stop == clip.end { Capsule().frame(width: 3) }
                }.foregroundStyle(.white).padding(.vertical, 6).padding(.horizontal, 4)
                    .shadow(color: .black, radius: 1)
            }
        }
        .frame(width: max(1, width - 1 + right - left), height: h)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.85), lineWidth: contrast == .increased ? 4 : 3)
                RoundedRectangle(cornerRadius: 3).strokeBorder(EditSurfaceStyle.overlayAccent, lineWidth: contrast == .increased ? 3 : 2)
                if scheme == .light {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.8), lineWidth: 0.75)
                }
            } else {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0.2))
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case .active(let point) = phase else { NSCursor.arrow.set(); return }
            if automation { NSCursor.crosshair.set() }
            else if track.locked { NSCursor.operationNotAllowed.set() }
            else if width >= 24 && ((point.x <= 7 && clip.start >= scale.first) || (point.x >= width-7 && clip.end <= scale.last)) {
                NSCursor.resizeLeftRight.set()
            } else if drag == nil { NSCursor.openHand.set() } else { NSCursor.closedHand.set() }
        }
        .gesture(clipGesture(clip, track, scale, width), isEnabled: !automation)
        .overlay {
            if automation {
                TimelineCurve(clip: clip, property: track.kind == .audio ? .gain : property,
                              range: start..<stop, frame: frame, locked: track.locked, begin: {
                                  beginDrag(); selection = [clip.id]
                              }, commit: editKey)
            }
        }
        .contextMenu { clipMenu(clip, locked: track.locked) }
        .accessibilityLabel(name + ", " + track.name + details)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(timeLabel(clip.start) + " – " + timeLabel(clip.end))
        .accessibilityAction { selection = [clip.id]; seek(clip.start) }
        .help(name + " · " + track.name + details + " · " + timeLabel(clip.start) + " – " + timeLabel(clip.end) +
              (automation ? " · Click to add a key, drag to move · ⇧ drag to replace gain across an audio interval" : " · Edge: trim · ⌥ edge: J/L · ⇧ edge: roll"))
        .offset(x: scale.x(start) + left)
    }

    @ViewBuilder private func clipMenu(_ clip: NLEClip, locked: Bool) -> some View {
        ForEach(["split", "copy", "paste", "duplicate", "rename", "group", "ungroup", "link", "unlink",
                 "restore", "delete", "ripple"], id: \.self) { action in
            let names = ["split": "Blade", "restore": "Restore Sync", "delete": "Lift · Leave Gap", "ripple": "Ripple Delete…"]
            Button(names[action] ?? action.capitalized) {
                if !selection.contains(clip.id) { selection = [clip.id] }
                command(action)
            }.disabled(locked && action != "copy")
        }
    }

    private func clipGesture(_ clip: NLEClip, _ track: NLETrack, _ scale: TimelineScale, _ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(track.id)).onChanged { event in
            guard !model.cancelTimelineDrag, drag != nil || TimelineLayout.moved(event.translation) else { return }
            let start = max(scale.first, clip.start)
            let x = scale.x(start)
            // Determine edge from the original point even as the tile moves.
            let local = event.startLocation.x - x
            let edge: Drag.Edge
            if let drag, drag.id == clip.id { edge = drag.edge }
            else if width >= 24, clip.start >= scale.first, (0...7).contains(local) { edge = .start }
            else if width >= 24, clip.end <= scale.last, (width - 7...width).contains(local) { edge = .end }
            else { edge = .body }
            if drag == nil { beginDrag(); gestureWidth = scale.width + gutter; model.draggingTimeline = true }
            drag = preview(clip, track, scale, edge: edge,
                           translation: event.translation, pointerY: event.location.y)
        }.onEnded { event in
            defer { finishGesture() }
            guard !model.cancelTimelineDrag else { return }
            if let prior = drag, prior.id == clip.id {
                guard TimelineLayout.moved(event.translation) else { return }
                let drag = prior
                guard !drag.blocked, drag.time != drag.origin || drag.target != track.id else { return }
                if drag.edge != .body || !selection.contains(clip.id) { selection = [clip.id] }
                if drag.edge == .body {
                    if let id = drag.target, id != track.id { moveClip?(clip.id, id, drag.time) }
                    else if drag.selection.count > 1 {
                        edit(.moveSelection(clip.id, to: drag.time, selection: drag.selection))
                    } else { edit(.move(clip.id, to: drag.time)) }
                } else if let id = drag.rolling {
                    roll(id, drag.time - drag.origin)
                } else {
                    let lo = drag.edge == .start ? drag.time : clip.start
                    let hi = drag.edge == .end ? drag.time : clip.end
                    edit(drag.split ? .splitTrim(clip.id, from: lo, to: hi) : .trim(clip.id, from: lo, to: hi))
                }
            } else if NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
                selection = [clip.id]
                seek(max(clip.start, min(clip.end - 1, scale.time(event.location.x))))
            } else if !selection.insert(clip.id).inserted { selection.remove(clip.id) }
        }
    }

    private func destination(_ track: NLETrack, _ pointerY: CGFloat) -> NLETrack? {
        let rows = displayRows
        guard let origin = rows.firstIndex(where: { $0.id == track.id }),
              let row = TimelineLayout.destination(from: origin, pointerY: pointerY,
                                                   heights: rows.map { height($0.track) }) else { return nil }
        return rows[row].track
    }

    private func preview(_ clip: NLEClip, _ track: NLETrack, _ scale: TimelineScale,
                         edge: Drag.Edge, translation: CGSize, pointerY: CGFloat) -> Drag {
        let moving = edge == .body
        let anchor = edge == .end ? clip.end : clip.start
        let flags = NSEvent.modifierFlags
        let split = !moving && (drag?.split ?? flags.contains(.option))
        let rolling = !moving && !split && (drag?.wantsRoll ?? flags.contains(.shift))
        let nearby = (rolling || split) ? track.clips.first {
            edge == .start ? $0.end == clip.start : $0.start == clip.end
        } : nil
        let picked = moving && selection.contains(clip.id) ? selection : [clip.id]
        let members = drag?.affected ?? (split ? [clip.id] : sequence.related(picked))
        let peers = drag?.partners ?? nearby.map { split ? [$0.id] : sequence.related([$0.id]) } ?? []
        let ignored = members.union(peers)
        let raw = scale.moved(anchor, translation.width)
        let snapped = snap(raw, scale, ignoring: clip.id, extent: moving ? clip.duration : 0, excluding: ignored)
        var time = snapped.time
        let minimum = min(frame, clip.duration)
        if edge == .start { time = min(time, clip.end - minimum) }
        if edge == .end { time = max(clip.start + minimum, time) }
        var value = Drag(id: clip.id, edge: edge, origin: anchor, time: time)
        value.guide = time == snapped.time ? snapped.guide : nil
        value.selection = picked
        value.affected = members
        value.partners = peers
        value.split = split
        value.wantsRoll = rolling
        value.rolling = rolling ? (edge == .end ? clip.id : nearby?.id) : nil
        value.target = track.id
        func blocked(_ why: String) -> Drag {
            var result = value
            result.status = "Blocked · " + why
            result.blocked = true
            return result
        }
        if rolling && nearby == nil { return blocked("no adjacent cut") }
        if split && clip.linkID == nil { return blocked("select a linked clip for J/L") }
        let protected = split ? sequence.related(ignored) : ignored
        if let locked = sequence.tracks.first(where: { row in
            row.locked && row.clips.contains { protected.contains($0.id) }
        }) { return blocked(locked.name + " is locked") }
        if moving {
            guard let target = destination(track, pointerY), target.kind == track.kind else {
                return blocked("choose a matching track")
            }
            value.target = target.id
            if target.locked { return blocked(target.name + " is locked") }
            if target.id != track.id && picked.count > 1 { return blocked("move the selection horizontally") }
            value.status = target.name + " · Move " + String(members.count)
            for original in sequence.tracks where original.clips.contains(where: { members.contains($0.id) }) {
                let row = original.id == track.id ? target : original
                if !TimelineLayout.canMove(original.clips, ids: members, by: time - anchor, into: row.clips) {
                    return blocked(row.name + " · no room")
                }
            }
        } else {
            value.status = split ? "J/L" : rolling ? "Roll" : "Trim"
            value.status += (edge == .start ? " In" : " Out") + " · " + String(ignored.count) + " affected"
            let duration = edge == .start ? clip.end - time : time - clip.start
            value.status += " · " + String(duration / max(1, frame)) + " f"
            for row in sequence.tracks {
                for part in row.clips where ignored.contains(part.id) {
                    let left = (edge == .start) != peers.contains(part.id)
                    let delta = Int128(time) - Int128(anchor)
                    let lo = Int128(part.start) + (left ? delta : 0)
                    let hi = Int128(part.end) + (left ? 0 : delta)
                    guard lo >= 0, hi <= Int128(Int64.max), lo < hi else { return blocked("clip limit") }
                    guard let source = project.sources.first(where: { $0.id == part.sourceID }),
                          let bounds = TimelineLayout.bounds(part, from: Int64(lo), to: Int64(hi), source: source)
                    else { return blocked("source limit") }
                    if row.clips.contains(where: { !ignored.contains($0.id) && $0.start < hi && $0.end > lo }) {
                        return blocked(row.name + " · no room")
                    }
                    if row.id == track.id && row.kind == .video && !offline.contains(source.id),
                       source.isStill != true, let pts = source.presentationTime(at: part.frozenAt ??
                            ((left != (part.reverse == true)) ? bounds.lowerBound : bounds.upperBound-1)) {
                        let item = TrimSample(url: source.url, pts: pts)
                        if left { value.incoming = item } else { value.outgoing = item }
                    }
                }
            }
        }
        return value
    }

    private func snap(_ time: Int64, _ scale: TimelineScale, ignoring id: UUID, extent: Int64 = 0, excluding ids: Set<UUID> = []) -> (time: Int64, guide: Int64?) {
        var result = scale.aligned(time)
        var guide: Int64?
        guard magnetic && !NSEvent.modifierFlags.contains(.control) else { return (result, nil) }
        var best = max(0, scale.delta(7))
        func consider(_ point: Int64) {
            let distance = abs(point - time)
            if distance <= best { result = point; best = distance; guide = point }
            if extent > 0, point >= extent {
                let trailing = abs(point - extent - time)
                if trailing < best { result = point - extent; best = trailing; guide = point }
            }
        }
        for track in sequence.tracks {
            for clip in track.clips where clip.id != id && !ids.contains(clip.id) { consider(clip.start); consider(clip.end) }
        }
        for mark in sequence.marks where mark.anchor == .sequence && mark.id != id {
            consider(mark.start)
            consider(mark.end)
        }
        consider(position)
        return (result, guide)
    }

    private struct Marker: Identifiable {
        let mark: NLEMark
        let clip: NLEClip?
        let start: Int64
        let end: Int64
        var lane = 0
        var id: String { mark.id.uuidString + (clip?.id.uuidString ?? "") }

        var tint: Color {
            switch mark.color {
            case "green": .green
            case "blue": .blue
            case "orange": .orange
            case "pink": .pink
            case "purple": .purple
            default: .yellow
            }
        }

        func localStart(_ tick: Int64, sources: [NLESource]) -> Int64 {
            guard let clip else { return tick }
            let local = max(0, tick - clip.start)
            if case .source(let id) = mark.anchor {
                // A mark may begin before this particular source occurrence.
                // Move its true start by the drag distance at this clip's rate.
                guard let source = sources.first(where: { $0.id == id }) else { return mark.start }
                let delta = Int128(clip.markerDelta77(from: start, to: tick))
                let target = Int64(clamping: Int128(mark.start) + delta)
                return max(0, min(target, source.duration - (mark.end - mark.start)))
            }
            return min(local, max(0, clip.duration - (mark.end - mark.start)))
        }
    }

    private func visibleMarks(_ scale: TimelineScale) -> [Marker] {
        let clips = sequence.tracks.flatMap(\.clips).filter { $0.start < scale.last && $0.end > scale.first }
        var result: [Marker] = []
        func add(_ mark: NLEMark, _ clip: NLEClip?, _ a: Int64, _ b: Int64) {
            if a < b, a < scale.last, b > scale.first {
                result.append(Marker(mark: mark, clip: clip, start: a, end: b))
            }
        }
        let bySource = Dictionary(grouping: clips, by: \.sourceID)
        let byID = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
        for mark in sequence.marks {
            switch mark.anchor {
            case .sequence: add(mark, nil, mark.start, mark.end)
            case .clip(let id):
                if let clip = byID[id] { add(mark, clip, clip.start + mark.start, clip.start + mark.end) }
            case .source(let id):
                for clip in bySource[id] ?? [] {
                    let a = clip.markerBoundary77(mark.start)
                    let b = clip.markerBoundary77(mark.end)
                    add(mark, clip, min(a,b), max(a,b))
                }
            }
        }
        // A linked A/V pair can expose the same source mark twice. Only
        // coalesce exactly coincident instances. Keep other hits draggable.
        result.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.mark.id.uuidString < $1.mark.id.uuidString
        }
        var items = [Marker]()
        for m in result {
            if let last = items.last, last.start == m.start, last.end == m.end, last.mark.id == m.mark.id { continue }
            items.append(m)
        }
        // Sweep by screen position, respecting the minimum interactive width.
        let ends = items.map { max(scale.x(max(scale.first,$0.start)) + 12, scale.x(min(scale.last,$0.end))) }
        let order = ends.indices.sorted { ends[$0] < ends[$1] }
        var release = 0, count = 0, free = [Int]()
        for i in items.indices {
            let x = scale.x(max(scale.first,items[i].start))
            while release < order.count && ends[order[release]] <= x {
                free.append(items[order[release]].lane)
                release += 1
            }
            if let lane = free.popLast() { items[i].lane = lane }
            else { items[i].lane = count; count += 1 }
        }
        return items
    }

    private func markers(_ scale: TimelineScale) -> some View {
        let items = visibleMarks(scale)
        let lanes = (items.map { $0.lane }.max() ?? 0) + 1
        let band = ZStack(alignment: .topLeading) {
                Rectangle().fill(.quaternary.opacity(0.35))
                ForEach(items) { item in
                    let a = scale.x(max(scale.first, item.start))
                    let length = scale.x(min(scale.last, item.end)) - a
                    HStack(spacing: 2) {
                        Image(systemName: item.mark.isTitle ? "textformat" :
                              item.end - item.start <= frame ? "bookmark.fill" : "arrow.left.and.right")
                        if length > 35 { Text(item.mark.text).lineLimit(1) }
                    }
                    .font(.caption2).foregroundStyle(item.tint)
                    .frame(width: max(12, length), height: 18, alignment: .leading).clipped()
                    .background(item.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                    .overlay(alignment: .bottom) { Rectangle().fill(item.tint).frame(height: 2) }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { event in
                        guard !model.cancelTimelineDrag else { return }
                        model.draggingTimeline = true
                        let snapped = snap(scale.moved(item.start, event.translation.width), scale,
                                        ignoring: item.mark.id, extent: item.end - item.start)
                        drag = Drag(id: item.mark.id, edge: .body, origin: item.start, time: snapped.time, guide: snapped.guide)
                    }.onEnded { event in
                        defer { finishGesture() }
                        guard !model.cancelTimelineDrag else { return }
                        if abs(event.translation.width) > 3, let drag {
                            moveMark(item.mark.id, item.localStart(drag.time, sources: project.sources))
                        }
                        else { seek(item.start) }
                    })
                    .help(item.mark.text + " · " + timeLabel(item.start) + " – " + timeLabel(item.end))
                    .offset(x: a + (drag?.id == item.mark.id ? drag?.shift(scale) ?? 0 : 0),
                            y: CGFloat(item.lane * 19))
                }
            }
            .frame(width: scale.width, height: CGFloat(lanes * 19 - 1)).clipped()
        return HStack(spacing: 0) {
            Text("Marks").font(.caption2).frame(width: gutter)
            if lanes > 3 {
                ScrollView(.vertical) { band }.frame(width: scale.width, height: 56)
            } else { band }
        }
    }
}

private struct TrimSample: Equatable {
    let url: URL
    let pts: Int64
}

/// Show the last included outgoing frame and first included incoming frame.
/// Never seek the program monitor while the user is still choosing the edit.
private struct TrimStill: View {
    let sample: TrimSample
    let label: String
    @State private var displayed: (TrimSample, CGImage)?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            if let displayed, displayed.0 == sample {
                Image(decorative: displayed.1, scale: 1).resizable().scaledToFit()
            }
            Text(label + String(format: " %.3fs", Double(sample.pts) / Double(NLETime.scale)))
                .font(.caption2.monospacedDigit()).foregroundStyle(.white).padding(2).background(.black.opacity(0.7))
        }.frame(width: 108, height: 66).task(id: sample) {
            do {
                try await Task.sleep(for: .milliseconds(36))
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: sample.url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 216, height: 132)
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                let t = CMTime(value: sample.pts, timescale: CMTimeScale(NLETime.scale))
                let result = try await generator.image(at: t)
                try Task.checkCancellation()
                displayed = (sample, result.image)
            } catch { /* The source timestamp remains visible if no image can be obtained. */ }
        }
    }
}

private struct TimelineMedia: View {
    let source: NLESource
    let clip: NLEClip
    let range: Range<Int64>
    let width: CGFloat
    let height: CGFloat
    let audio: Bool
    let active: Bool

    @State private var images: [CGImage] = []
    @State private var peaks: [Float] = []
    @State private var status: NLEWaveformCache.Progress?
    @State private var unavailable = false
    @State private var rendered: Request?

    private struct SourceVersion: Equatable {
        let id: UUID
        let url: URL
        let fingerprint: String?
        let duration: Int64
        let audioIndex: Int
        let frozenAt: Int64?
    }

    private struct Request: Equatable {
        let source: SourceVersion
        let clip: NLEClip
        let range: Range<Int64>
        let count: Int
    }

    private enum Work: Equatable {
        case firstScan(SourceVersion)
        case render(Request)
    }

    var body: some View {
        let count = audio ? max(1, Int(width.rounded(.up))) : min(12, max(1, Int(width / 84)))
        let version = SourceVersion(id: source.id, url: source.url, fingerprint: source.fingerprint, duration: source.duration,
                                    audioIndex: audio ? (clip.audioIndex ?? 0) : 0, frozenAt: clip.frozenAt)
        let request = Request(source: version, clip: clip, range: range, count: count)
        // Keep the first scan alive through a pan, edit or zoom. Once the
        // envelope is cached, reproject the newest visible range immediately.
        let work: Work = audio && rendered?.source != version ? .firstScan(version) : .render(request)
        ZStack {
            if unavailable {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.white)
            } else if audio {
                wave
            } else {
                HStack(spacing: 1) {
                    ForEach(images.indices, id: \.self) { i in
                        Image(decorative: images[i], scale: 1).resizable().scaledToFill()
                            .frame(width: max(1, width / CGFloat(count) - 1), height: height).clipped()
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .task(id: work) {
            if rendered == request && (!images.isEmpty || !peaks.isEmpty) { return }
            images = []
            peaks = []
            status = nil
            unavailable = false
            do {
                // Debounce moving viewports and request the active clip first.
                if !active { try await Task.sleep(for: .milliseconds(90)) }
                if audio {
                    let result = try await NLEWaveformCache.shared.peaks(
                        for: source, clip: clip, visible: range, columns: count, active: active
                    ) { progress in status = progress }
                    try Task.checkCancellation()
                    peaks = result
                } else {
                    if source.isStill == true {
                        if let image = await SequenceLibrary.thumbnail(source.url) {
                            try Task.checkCancellation()
                            images = Array(repeating: image, count: count)
                            rendered = request
                        } else { unavailable = !Task.isCancelled }
                        return
                    }
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source.url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 160, height: 96)
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    var result: [CGImage] = []
                    for i in 0..<count {
                        try Task.checkCancellation()
                        let local = Int128(range.upperBound - range.lowerBound) * Int128(i * 2 + 1) / Int128(2 * count)
                        let tick = range.lowerBound + Int64(local)
                        guard let time = clip.sourceTime(at: tick), let pts = source.presentationTime(at: time) else { continue }
                        let frame = try await generator.image(at: CMTime(value: pts, timescale: CMTimeScale(NLETime.scale)))
                        result.append(frame.image)
                    }
                    try Task.checkCancellation()
                    images = result
                }
                rendered = request
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }

    @ViewBuilder private var wave: some View {
        if let status, peaks.isEmpty, width > 86 {
            VStack(spacing: 1) {
                ProgressView(value: status.fraction).progressViewStyle(.linear)
                Text("\(Int(status.fraction * 100))% · " +
                     ByteCountFormatter.string(fromByteCount: Int64(status.estimatedBytes), countStyle: .memory))
                    .font(.caption2)
            }.padding(.horizontal, 4).padding(.top, 14)
        } else {
            SwiftUI.Canvas { context, size in
                var path = Path()
                for (i, peak) in peaks.enumerated() {
                    let x = CGFloat(i)
                    // A fixed square-root display scale reveals quieter peaks.
                    // Neither the cached envelope nor the audible mix is changed.
                    let mid = size.height / 2, extent = CGFloat(peak.squareRoot()) * (mid - 2)
                    path.move(to: CGPoint(x: x, y: mid - extent))
                    path.addLine(to: CGPoint(x: x, y: mid + extent))
                }
                context.stroke(path, with: .color(.white.opacity(0.9)), lineWidth: 1)
            }
        }
    }
}

extension PictureLayer {
    func trimmed79(startEdge: Bool, to tick: Int64, frame: Int64, duration: Int64) -> Self {
        guard duration > 0, frame > 0, start < duration else { return self }
        var copy = self
        if startEdge {
            copy.start = min(max(0,tick),max(0,min(duration,end)-frame))
        } else {
            copy.end = min(duration,max(min(duration, start + min(frame,duration-start)),tick))
        }
        return copy
    }
}

private struct LayerRow79: View {
    @ObservedObject var model: SequenceEditor
    let layer: PictureLayer
    let scale: TimelineScale
    let gutter: CGFloat
    let sequenceID: UUID
    @GestureState private var draft: PictureLayer?
    private var current: PictureLayer { draft ?? layer }
    private var span: String {
        SequenceText.timestamp(current.start) + " – " + SequenceText.timestamp(current.end)
    }
    private func trimmed(_ leading: Bool, _ dx: CGFloat) -> PictureLayer {
        let moved = scale.moved(leading ? layer.start : layer.end,dx)
        return layer.trimmed79(startEdge:leading,to:moved >= scale.length ? scale.length : scale.aligned(moved),
                               frame:scale.frame,duration:scale.length)
    }

    private func apply(_ value: PictureLayer) {
        guard value != layer else { return }
        model.player.pause()
        model.update { doc,index in
            guard doc.sequences[index].id == sequenceID,
                  var stack = doc.sequences[index].pictureLayers,
                  let i = stack.firstIndex(of:layer) else { throw NLEDocument.Failure.conflict }
            stack[i] = value
            doc.sequences[index].pictureLayers = stack
        }
    }

    private func handle(_ leading:Bool, at x:CGFloat) -> some View {
        Image(systemName:leading ? "chevron.compact.left" : "chevron.compact.right")
            .font(.system(size:14,weight:.bold)).foregroundStyle(.black)
            .frame(width:12,height:20)
            .background(EditSurfaceStyle.accent,in:RoundedRectangle(cornerRadius:3))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
                .updating($draft) { event,state,_ in
                    state = trimmed(leading,event.translation.width)
                }
                .onChanged { _ in if model.player.playing { model.player.pause() } }
                .onEnded { event in apply(trimmed(leading,event.translation.width)) })
            .help(leading ? "Drag to trim the start of this adjustment layer" : "Drag to trim the end of this adjustment layer")
            .position(x:x,y:11)
    }

    var body: some View {
        let left = scale.x(current.start), right = scale.x(current.end)
        let a = max(0,left), b = min(scale.width,right)
        let center = min(scale.width-12,max(12,(a+b)/2))
        HStack(spacing:0) {
            Label(draft == nil ? layer.effect.kind.rawValue : span,systemImage:"slider.horizontal.3")
                .font(.caption.monospacedDigit()).lineLimit(1)
                .foregroundStyle(current.enabled ? Color.primary : Color.secondary)
                .padding(.leading,8)
                .frame(width:gutter,alignment:.leading)
                .help("Adjustment layer · " + span)
            ZStack(alignment:.leading) {
                if b > a {
                    RoundedRectangle(cornerRadius:4)
                        .fill(EditSurfaceStyle.accent.opacity(current.enabled ? 0.26 : 0.1))
                        .frame(width:b-a,height:20).offset(x:a)
                    if left >= 0 { handle(true,at:max(6,min(center-6,a+6))) }
                    if right <= scale.width { handle(false,at:min(scale.width-6,max(center+6,b-6))) }
                }
            }.frame(width:scale.width,height:22,alignment:.leading).clipped()
        }
        .contextMenu {
            Button("Trim Start to Playhead") {
                apply(layer.trimmed79(startEdge:true,to:scale.aligned(model.player.position),frame:scale.frame,duration:scale.length))
            }
            Button("Trim End to Playhead") {
                apply(layer.trimmed79(startEdge:false,to:scale.aligned(model.player.position),frame:scale.frame,duration:scale.length))
            }
        }
        .disabled(model.busy != nil || layer.start >= scale.length)
    }
}
