// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct SelectivePictureTools: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject var player: NLEPlayback
    let clip: NLEClip
    @State private var selected: UUID?
    @State private var showMasks = true
    @State private var showChroma = true
    @State private var invalidColor = false

    private var masks: [PictureMask] { clip.masks ?? [] }
    private var source: Int64? {
        guard let t = clip.sourceTime(at: player.position) else { return nil }
        return clip.frozenAt ?? t
    }

    private func edit(_ change: (inout NLEClip) -> Void) {
        model.player.pause()
        model.update { doc, index in
            try doc.sequences[index].changePicture([clip.id]) { target in
                guard target == clip else { throw NLEDocument.Failure.conflict }
                change(&target)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            if let key = clip.chromaKey {
                DisclosureGroup("Chroma Key", isExpanded: $showChroma) {
                    chroma(key).padding(.top, 6)
                }
            } else {
                Button("Add Chroma Key", systemImage: "eyedropper") {
                    invalidColor = false
                    showChroma = true
                    edit { $0.chromaKey = PictureChromaKey() }
                }
            }
            Divider()
            HStack {
                Label("Masks · \(masks.count)", systemImage: "rectangle.dashed").font(.headline)
                Spacer()
                Menu("Add Mask") {
                    Button("Face · Oval Blur") { add(PictureMask()) }
                    Button("Plate · Pixelate") {
                        add(PictureMask(shape: .rectangle, effect: .pixelate, box: .init(width: 0.26, height: 0.1)))
                    }
                    Button("Blackout") { add(PictureMask(shape: .rectangle, effect: .cover)) }
                    Button("Selective Monochrome") { add(PictureMask(effect: .mono)) }
                }.fixedSize().disabled(masks.count >= PictureMask.maximum)
            }
            if let mask = masks.first(where: { $0.id == selected }) ?? masks.last {
                DisclosureGroup("Position & Effect", isExpanded: $showMasks) {
                    maskTools(mask).id(mask.id).padding(.top, 6)
                }
            }
            Divider()
        }
    }

    private func chroma(_ key: PictureChromaKey) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Place the screen clip above a background track. Pick the screen color before grading.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                ColorPicker("Screen", selection: Binding(get: {
                    Color(.sRGB, red: key.red, green: key.green, blue: key.blue)
                }, set: { color in
                    guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                    replaceColor(key, c.redComponent, c.greenComponent, c.blueComponent)
                }), supportsOpacity: false)
                Spacer()
                Button("Green") { replaceColor(key, 0, 1, 0) }
                Button("Blue") { replaceColor(key, 0, 0, 1) }
            }
            if invalidColor { Text("Choose a more saturated screen color.").foregroundStyle(.orange).font(.caption) }
            keySlider("Tolerance", key, \.tolerance)
            keySlider("Softness", key, \.softness)
            keySlider("Spill suppression", key, \.spill)
            Button("Remove Chroma Key") { edit { $0.chromaKey = nil } }
        }
    }

    private func replaceColor(_ old: PictureChromaKey, _ red: Double, _ green: Double, _ blue: Double) {
        var next = old
        next.red = min(1,max(0,red))
        next.green = min(1,max(0,green))
        next.blue = min(1,max(0,blue))
        invalidColor = !next.valid
        if next.valid && old != next { edit { $0.chromaKey = next } }
    }

    private func keySlider(_ name: String, _ key: PictureChromaKey, _ path: WritableKeyPath<PictureChromaKey, Double>) -> some View {
        PictureSlider(name: name, value: key[keyPath: path], range: 0...1) { value in
            edit { $0.chromaKey?[keyPath: path] = value }
        }
    }

    private func add(_ mask: PictureMask) {
        guard masks.count < PictureMask.maximum else { return }
        showMasks = true
        selected = mask.id
        edit { $0.masks = masks + [mask] }
        if source == nil { player.seek(clip.start) }
    }

    private func change(_ mask: PictureMask, _ update: (inout PictureMask) -> Void) {
        guard let index = masks.firstIndex(of: mask) else { return }
        var values = masks
        update(&values[index])
        if values != masks { edit { $0.masks = values } }
    }

    private func property<T>(_ mask: PictureMask, _ path: WritableKeyPath<PictureMask,T>) -> Binding<T> {
        Binding(get: { mask[keyPath: path] }, set: { value in change(mask) { $0[keyPath: path] = value } })
    }

    private func maskTools(_ mask: PictureMask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if masks.count > 1 {
                Picker("Mask", selection: Binding(get: { mask.id }, set: { selected = $0 })) {
                    ForEach(Array(masks.enumerated()), id: \.element.id) { index, item in
                        Text("\(index+1) · \(item.effect.rawValue)").tag(item.id)
                    }
                }
            }
            Picker("Shape", selection: property(mask, \.shape)) {
                ForEach(PictureMask.Shape.allCases.filter { $0 != .object79 || mask.box.contour79 != nil || mask.keys.contains { $0.box.contour79 != nil } }, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).amberControl()
            Picker("Effect", selection: property(mask, \.effect)) {
                ForEach(PictureMask.Effect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if player.playing {
                Button("Pause to Position") { player.pause() }
            } else if let source {
                positioning(mask, source: source)
            } else {
                Button("Go to Masked Clip") { player.seek(clip.start) }
            }
            if mask.effect == .saturation77 {
                PictureSlider(name: "Saturation", value: mask.strength, range: 0...1) { value in
                    change(mask) { $0.strength = value }
                }
            }
            if mask.effect == .blur || mask.effect == .pixelate {
                PictureSlider(name: mask.effect == .blur ? "Blur radius" : "Block size", value: mask.strength, range: 0...1) { value in
                    change(mask) { $0.strength = value }
                }
            }
            PictureSlider(name: "Feather", value: mask.feather, range: 0...1) { value in
                change(mask) { $0.feather = value }
            }
            Text("Use Motion & Color Match to track or set keys manually. Check the movie and transitions. Originals and project media stay unmasked.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Remove Mask") {
                let left = masks.filter { $0.id != mask.id }
                edit { $0.masks = left.isEmpty ? nil : left }
            }
        }
    }

    private func place(_ box: PictureMask.Box, _ mask: PictureMask, source: Int64) {
        guard self.source == source, !player.playing else { return }
        change(mask) { value in
            if value.keys.isEmpty { value.box = box }
            else { value.setKey(box, at: source) }
        }
    }

    @ViewBuilder private func positioning(_ mask: PictureMask, source: Int64) -> some View {
        let box = mask.sample(at: source)
        let keyed = mask.keys.contains { $0.source == source }
        let full = !keyed && mask.keys.count >= PictureMask.maximumKeys
        if model.offline.contains(clip.sourceID) {
            Text("Reconnect the original to preview this mask.").foregroundStyle(.orange)
        } else {
            MaskPositionPreview(model: model, tick: player.position, clip: clip.id, shape: mask.shape, box: box) {
                place($0, mask, source: source)
            }.disabled(full)
        }
        if clip.frozenAt == nil {
            HStack {
                Button(keyed ? "Remove Key" : "Add Key", systemImage: keyed ? "diamond.fill" : "diamond") {
                    change(mask) {
                        if keyed { $0.removeKey(at: source) }
                        else { $0.setKey(box, at: source) }
                    }
                }.disabled(full)
                Spacer()
                Text("\(mask.keys.count) keys").font(.caption.monospacedDigit())
                if !mask.keys.isEmpty {
                    Button("Clear") { change(mask) { $0.box = box; $0.keys = [] } }
                        .help("Keep this position for the whole clip")
                }
            }
            if full { Text("Remove a key before adding more.").font(.caption).foregroundStyle(.orange) }
            else if !mask.keys.isEmpty {
                Text("Moving or resizing sets a key here.").font(.caption).foregroundStyle(.secondary)
            }
        }
        Group {
            dimension("Center X", \.x, mask, source)
            dimension("Center Y", \.y, mask, source)
            dimension("Width", \.width, mask, source, minimum: 1)
            dimension("Height", \.height, mask, source, minimum: 1)
            PictureSlider(name: "Rotation (°)", value: box.rotation79 ?? 0, range: -180...180) { degrees in
                var next = box
                next.rotation79 = degrees == 0 ? nil : degrees
                place(next,mask,source:source)
            }
        }.disabled(full)
    }

    private func dimension(_ name: String, _ path: WritableKeyPath<PictureMask.Box, Double>,
                           _ mask: PictureMask, _ source: Int64, minimum: Double = 0) -> some View {
        let box = mask.sample(at: source)
        return PictureSlider(name: name + " (%)", value: box[keyPath: path]*100, range: minimum...100) { value in
            var next = box
            next[keyPath: path] = value/100
            place(next, mask, source: source)
        }
    }
}

private struct MaskPositionPreview: View {
    @ObservedObject var model: SequenceEditor
    let tick: Int64, clip: UUID
    let shape: PictureMask.Shape
    let box: PictureMask.Box
    let commit: (PictureMask.Box) -> Void
    private struct Request: Hashable {
        let generation: UInt64, tick: Int64, sequence: UUID, clip: UUID
    }
    @State private var preview: (Request, CGImage)?
    @State private var issue: String?
    @GestureState private var point: CGPoint?

    var body: some View {
        let request = Request(generation: model.generation, tick: tick, sequence: model.sequence.id, clip: clip)
        VStack(alignment: .leading, spacing: 4) {
            Text("Source · Drag to position").font(.caption).foregroundStyle(.secondary)
            if let preview, preview.0 == request {
                Image(decorative: preview.1, scale: 1).resizable().scaledToFit()
                    .overlay { GeometryReader { area in overlay(area.size) } }
                    .id(request)
                    .frame(maxWidth: .infinity, maxHeight: 180)
                    .accessibilityLabel("Mask preview. Adjust Center X and Center Y to position.")
            } else if let issue {
                Text(issue).foregroundStyle(.orange).font(.caption)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 105)
            }
        }.task(id: request) {
            issue = nil
            do {
                try await Task.sleep(for: .milliseconds(90))
                let renderer = try NLEPicture(model.project, sequenceID: request.sequence)
                let image = try await renderer.maskPreview(at: tick, clipID: clip)
                try Task.checkCancellation()
                guard model.generation == request.generation, model.sequence.id == request.sequence,
                      model.player.position == request.tick, !model.closed else { return }
                preview = (request, image)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func overlay(_ size: CGSize) -> some View {
        let center = point ?? CGPoint(x: box.x*size.width, y: box.y*size.height)
        let outline = shape == .oval ? AnyShape(Ellipse()) : AnyShape(Rectangle())
        return ZStack {
            if shape == .object79 && box.contour79 != nil {
                ContourOverlay79(box:box)
            } else {
                outline.stroke(.black, lineWidth: 3)
                outline.stroke(EditSurfaceStyle.overlayAccent, lineWidth: 1.5)
            }
        }
        .frame(width: box.width*size.width, height: box.height*size.height)
        .rotationEffect(.degrees(box.rotation79 ?? 0))
        .position(center).frame(width: size.width, height: size.height).clipped().contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($point) { value, state, _ in state = value.location }
            .onEnded { value in
                var next = box
                next.x = min(1,max(0,value.location.x/max(1,size.width)))
                next.y = min(1,max(0,value.location.y/max(1,size.height)))
                commit(next)
            })
    }
}

struct ContourOverlay79: View {
    let box: PictureMask.Box
    var body: some View {
        SwiftUI.Canvas { context,size in
            guard let matte = box.contour79 else { return }
            let w = size.width / Double(matte.width), h = size.height / Double(matte.height)
            var path = Path()
            _ = matte.visit { y,a,b in
                path.addRect(CGRect(x:Double(a)*w,y:Double(y)*h,width:Double(b-a)*w,height:h))
            }
            context.fill(path, with:.color(EditSurfaceStyle.overlayAccent.opacity(0.42)))
        }.allowsHitTesting(false)
    }
}
