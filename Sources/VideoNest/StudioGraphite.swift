// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StudioPanelGrip: View {
    @Binding var fraction: Double
    let width: CGFloat
    let size: CGFloat
    let limits: ClosedRange<CGFloat>
    let left: Bool
    let label: String
    @State private var anchor: CGFloat?
    @State private var hovering = false

    private func adjust(_ amount: CGFloat) {
        let next = (anchor ?? size) + amount
        fraction = min(limits.upperBound, max(limits.lowerBound, next)) / max(1, width)
    }

    var body: some View {
        Rectangle().fill(hovering || anchor != nil ? EditSurfaceStyle.accent : EditSurfaceStyle.base)
            .frame(width: 3).contentShape(Rectangle().inset(by: -3))
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { d in
                    if anchor == nil { anchor = size }
                    adjust((left ? 1 : -1) * d.translation.width)
                }.onEnded { _ in anchor = nil })
            .accessibilityLabel(label).accessibilityValue("\(Int(size)) points")
            .accessibilityAdjustableAction { adjust($0 == .increment ? 16 : -16) }
    }
}

/// Keep frame notifications local to the Cut desk. Render just once per upcoming scene.
struct StudioCutPair: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    let width: CGFloat
    @State private var still: CGImage?
    @State private var unavailable = false
    private struct Request: Equatable {
        let generation: UInt64
        let sequence: UUID
        let clip: UUID
        let time: Int64
    }

    private func trim(_ clip: NLEClip, outgoing: Bool) {
        player.pause()
        model.selection = [clip.id]
        model.enterTrimAtEnd = outgoing
        model.mode = .trim
    }

    var body: some View {
        let id = model.cutIndex.trackID
        let scenes = model.sequence.tracks.first { $0.id == id }?.clips ?? []
        let next = scenes.partitioningAfter(player.position)
        let current = next > 0 && scenes[next-1].end > player.position ? next-1 : nil
        HStack(spacing: 3) {
            VStack(spacing: 0) {
                if let current {
                    let clip = scenes[current]
                    Text("\(current == 0 ? "First · " : "")Scene \(current+1) of \(scenes.count)  ·  \(model.displayName(clip))  ·  \(EditSurfaceStyle.time(clip.duration))")
                        .lineLimit(1).font(EditSurfaceStyle.command).frame(height: 27)
                }
                SequenceMonitors(model: model, player: player)
                if !scenes.isEmpty && next == scenes.count {
                    Label("End of sequence", systemImage: "flag.checkered")
                        .foregroundStyle(EditSurfaceStyle.secondary).font(EditSurfaceStyle.metadata).frame(height: 22)
                }
            }
            if width >= 820 && scenes.indices.contains(next) {
                VStack(spacing: 8) {
                    if scenes.indices.contains(next) {
                        let clip = scenes[next]
                        let request = Request(generation: model.generation, sequence: model.sequence.id, clip: clip.id, time: clip.start)
                        Text("Next · \(next+1) / \(scenes.count)   \(model.displayName(clip))")
                            .font(EditSurfaceStyle.command).lineLimit(1).help(model.displayName(clip))
                        Color.black.overlay {
                            if let still { Image(decorative: still, scale: 1).resizable().scaledToFit() }
                            else if unavailable { Text("Preview unavailable").foregroundStyle(.secondary) }
                            else { ProgressView().controlSize(.small) }
                        }.task(id: request) {
                            still = nil; unavailable = false
                            do {
                                let renderer = try NLEPicture(model.project, sequenceID: request.sequence)
                                let frame = try await renderer.frame(at: request.time)
                                guard !Task.isCancelled, model.generation == request.generation else { return }
                                still = frame
                            } catch { if !Task.isCancelled { unavailable = true } }
                        }
                        HStack {
                            Text(EditSurfaceStyle.time(clip.duration)).font(EditSurfaceStyle.clock)
                            Button("Go to Cut") {
                                player.pause()
                                model.selection = [clip.id]
                                player.seek(clip.start)
                            }
                            Menu("Trim") {
                                if let current, scenes[current].end == clip.start {
                                    Button("Outgoing Clip") { trim(scenes[current], outgoing: true) }
                                }
                                Button("Incoming Clip") { trim(clip, outgoing: false) }
                            }.fixedSize()
                        }
                    }
                }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(EditSurfaceStyle.panel)
            }
        }
    }
}

private extension Array where Element == NLEClip {
    func partitioningAfter(_ tick: Int64) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = low + (high-low)/2
            if self[mid].start <= tick { low = mid+1 } else { high = mid }
        }
        return low
    }
}
