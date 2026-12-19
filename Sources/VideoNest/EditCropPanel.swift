// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import SwiftUI

struct EditCropSource: Equatable {
    let clip: EditTimeline.Clip
    let assetURL: URL
    let time: Double

    struct Picture: Sendable {
        let image: CGImage
        let size: CGSize
    }

    @concurrent func picture() async -> Picture? {
        guard CacheStamp(clip.url) == clip.stamp, let stamp = CacheStamp(assetURL), !Task.isCancelled else { return nil }
        let asset = ClipExport.localAsset(assetURL)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let displayed = CGRect(origin: .zero, size: size).applying(transform).size
        guard displayed.width >= 16, displayed.height >= 16, !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 640)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let t = min(max(clip.startSeconds, time), max(clip.startSeconds, clip.endSeconds - 0.00001))
        guard let image = try? await generator.image(at: ClipExport.presentationTime(t)).image,
              !Task.isCancelled, CacheStamp(assetURL) == stamp, CacheStamp(clip.url) == clip.stamp else { return nil }
        return Picture(image: image, size: displayed)
    }
}

struct EditCropPanel: View {
    let source: EditCropSource
    @Binding var crop: CGRect
    @State private var preset = EditCropGeometry.Preset.free
    @State private var preview: EditCropSource.Picture?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Crop before rotation").bold()
                Spacer()
                Button("Reset Crop") { preset = .free; crop = EditCropGeometry.unit }
            }
            if let preview {
                Picker("Aspect ratio", selection: $preset) {
                    ForEach(EditCropGeometry.Preset.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                            .disabled(EditCropGeometry(size: preview.size, preset: value).fit(crop) == nil)
                    }
                }
                .labelsHidden().pickerStyle(.segmented)
                .onChange(of: preset) {
                    if let box = EditCropGeometry(size: preview.size, preset: preset).fit(crop) { crop = box }
                }
                EditCropCanvas(image: preview.image, geometry: .init(size: preview.size, preset: preset), crop: $crop)
                    .frame(height: 202)
                HStack {
                    Text("Drag the corners to resize or the center to move.")
                    Spacer()
                    Text("\(Int((preview.size.width * crop.width).rounded())) × \(Int((preview.size.height * crop.height).rounded()))")
                        .monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
            } else if loading {
                ProgressView("Loading source picture…").frame(height: 110)
            } else {
                Label("Source preview unavailable. Check the original.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            DisclosureGroup("Adjust margins") {
                VStack(spacing: 5) {
                    margin("Left", axis: .horizontal, fromEnd: false)
                    margin("Right", axis: .horizontal, fromEnd: true)
                    margin("Top", axis: .vertical, fromEnd: false)
                    margin("Bottom", axis: .vertical, fromEnd: true)
                    Text("Adjusting a margin switches to free proportions.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 6)
            }
        }
        .task(id: source) {
            preview = nil
            loading = true
            preset = .free
            let image = await source.picture()
            guard !Task.isCancelled else { return }
            preview = image
            loading = false
        }
    }

    private func margin(_ title: String, axis: Axis, fromEnd: Bool) -> some View {
        let horizontal = axis == .horizontal
        let lo = horizontal ? crop.minX : crop.minY
        let hi = horizontal ? crop.maxX : crop.maxY
        let minimum = preview.map { 16 / (horizontal ? $0.size.width : $0.size.height) } ?? 0.04
        let limit = max(0, (fromEnd ? 1 - lo : hi) - minimum)
        let amount = fromEnd ? 1 - hi : lo
        let value = Binding<Double>(get: { amount }, set: { updated in
            preset = .free
            let start = fromEnd ? lo : min(limit, updated)
            let end = fromEnd ? 1 - min(limit, updated) : hi
            crop = horizontal ? CGRect(x: start, y: crop.minY, width: end - start, height: crop.height)
                : CGRect(x: crop.minX, y: start, width: crop.width, height: end - start)
        })
        return HStack {
            Text(title).frame(width: 55, alignment: .leading)
            Slider(value: value, in: 0...max(limit, amount, 0.00001)).tint(EditSurfaceStyle.accent).accessibilityLabel(title)
                .disabled(limit <= 0)
            Text(Double(amount).formatted(.percent.precision(.fractionLength(1))))
                .monospacedDigit().frame(width: 60)
        }
    }
}

struct EditCropCanvas: View {
    let image: CGImage
    let geometry: EditCropGeometry
    @Binding var crop: CGRect
    @State private var drag: (handle: EditCropGeometry.Handle, box: CGRect)?

    var body: some View {
        GeometryReader { proxy in
            let size = geometry.viewport(in: proxy.size)
            let box = CGRect(x: crop.minX * size.width, y: crop.minY * size.height,
                             width: crop.width * size.width, height: crop.height * size.height)
            ZStack {
                Image(decorative: image, scale: 1).resizable()
                SwiftUI.Canvas { context, area in
                    var shade = Path(CGRect(origin: .zero, size: area))
                    shade.addRect(box)
                    context.fill(shade, with: .color(.black.opacity(0.65)), style: .init(eoFill: true))
                    context.stroke(Path(box), with: .color(EditSurfaceStyle.ink), lineWidth: 4)
                    context.stroke(Path(box), with: .color(EditSurfaceStyle.overlayAccent), lineWidth: 2)
                    for corner in [box.origin, CGPoint(x: box.maxX, y: box.minY),
                                   CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)] {
                        let dot = Path(ellipseIn: CGRect(x: corner.x - 5, y: corner.y - 5, width: 10, height: 10))
                        context.fill(dot, with: .color(.white))
                        context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1)
                    }
                }
                EditStripPointer { point, delta, finished in
                    if drag == nil {
                        guard box.insetBy(dx: -10, dy: -10).contains(point) else { return }
                        drag = (handle(point, box: box), crop)
                    }
                    guard let drag, size.width > 0, size.height > 0 else { return }
                    let shift = CGSize(width: delta.width / size.width, height: delta.height / size.height)
                    crop = geometry.drag(drag.handle, original: drag.box, delta: shift)
                    if finished { self.drag = nil }
                }
            }
            .frame(width: size.width, height: size.height)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .background(.black, in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Crop source preview")
        .accessibilityHint("Use Adjust margins to position each edge.")
    }

    private func handle(_ point: CGPoint, box: CGRect) -> EditCropGeometry.Handle {
        let left = point.x < box.midX
        let top = point.y < box.midY
        let dx = abs((left ? box.minX : box.maxX) - point.x)
        let dy = abs((top ? box.minY : box.maxY) - point.y)
        guard dx <= min(14, box.width / 3), dy <= min(14, box.height / 3) else { return .move }
        return top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
    }
}
