// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Immutable edit decisions with a small sliding decode cache. Use a separate
/// instance for each preview or export so seeking cannot affect another job.
actor NLEPicture {
    enum Failure: LocalizedError {
        case format, picture, output
        case missingLUT(String)
        case motion(String)
        var errorDescription: String? {
            switch self {
            case .missingLUT(let name): "Relink or remove this missing or changed LUT: \(name)."
            case .motion(let reason): reason
            case .format: "Choose an even-sized Rec.709 or 10-bit HLG sequence with a supported frame rate."
            case .picture: "The requested source picture could not be decoded at its indexed time."
            case .output: "The preview, still or movie could not be rendered completely."
            }
        }
    }

    let sequence: NLESequence
    let frameTicks: Int64
    private let duration: Int64
    private let sources: [UUID: NLESource]
    /// Only the editor transport may request missing layers. Writers use the strict default.
    private let previewOffline: Set<UUID>
    private let tracksByTime: [UUID: NLETrackIndex]
    private let bounds: CGRect
    private let space: CGColorSpace
    private let outputSpace: CGColorSpace
    private let context: CIContext
    private var following77 = [UUID: UUID]()
    private var computedFlow77: (UUID, Int64, CIImage)?
    private(set) var flowFallback77 = false
    private var cursors = [UUID: Cursor]()
    private var reverseFrames = [UUID: [Int64: CIImage]]()
    private var stills = [UUID: CIImage]()
    private var curveData = [UUID: Data]()
    private var keyTables = [UUID: ChromaTables]()
    private var verifiedCubes = Set<UUID>()
    private var caption: (String, CIImage)?
    private var titleImages = [UUID: CIImage]()

    init(_ project: NLEProject, sequenceID: UUID, proxies: [UUID: NLESource] = [:],
         previewOffline: Set<UUID> = []) throws {
        self.previewOffline = previewOffline
        try project.validate()
        guard let sequence = project.sequences.first(where: { $0.id == sequenceID }),
              sequence.duration > 0 else { throw Failure.format }
        let format = sequence.settings
        guard format.colorSpace == "Rec.709" || format.isHLG, [8, 10].contains(format.bitDepth),
              let space = CGColorSpace(name: CGColorSpace.itur_709),
              (16...8192).contains(format.width), (16...8192).contains(format.height),
              format.width.isMultiple(of: 2), format.height.isMultiple(of: 2),
              let step = format.frameDuration, step > 0
        else { throw Failure.format }
        if format.isHLG {
            guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020),
                  let hlg = CGColorSpace(name: CGColorSpace.itur_2100_HLG) else { throw Failure.format }
            outputSpace = hlg
            context = CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAh,
                                          .cacheIntermediates: false])
        } else {
            outputSpace = space
            context = CIContext(options: [.cacheIntermediates: false])
        }
        self.sequence = sequence
        duration = sequence.duration
        tracksByTime = Dictionary(uniqueKeysWithValues: sequence.tracks.filter { $0.kind == .video }.map { ($0.id, NLETrackIndex($0)) })
        frameTicks = step
        var inputs = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        for (id, proxy) in proxies where !format.isHLG {
            guard let source = inputs[id], proxy.id == id, proxy.duration == source.duration,
                  source.presentationTimes == proxy.presentationTimes,
                  source.variants.contains(where: {
                      $0.kind == .proxy && $0.url == proxy.url && $0.fingerprint == proxy.fingerprint
                  }) else { throw NLEImport.Failure.proxy }
            inputs[id] = proxy
        }
        self.sources = inputs
        bounds = CGRect(x: 0, y: 0, width: format.width, height: format.height)
        self.space = space
    }

    // Monitor and scopes are SDR. Only the display branch compresses HLG
    // headroom; rendering a movie reads directly from the linear composite.
    private func monitor(_ source: CIImage) -> CIImage {
        guard sequence.settings.isHLG else { return source }
        let filter = CIFilter.toneMapHeadroom()
        filter.inputImage = source
        filter.sourceHeadroom = 5
        filter.targetHeadroom = 1
        return filter.outputImage ?? source
    }

    func outputFrame(at tick: Int64, reference: Bool) async throws -> CGImage {
        guard reference && sequence.settings.isHLG else { return try await frame(at: tick) }
        let scene = try await compose(at: tick)
        guard let frame = context.createCGImage(scene, from: bounds, format: .RGBAh, colorSpace: outputSpace),
              let tagged = CGImageCreateCopyWithContentHeadroom(5,frame)
        else { throw Failure.output }
        return tagged
    }

    func frame(at tick: Int64) async throws -> CGImage {
        let scene = try await compose(at: tick)
        guard let image = context.createCGImage(monitor(scene), from: bounds, format: .BGRA8, colorSpace: space)
        else { throw Failure.output }
        return image
    }

    func still(at tick: Int64, to url: URL) async throws {
        guard previewOffline.isEmpty else { throw Failure.picture }
        let result = try MovieDestination(url, extension: "png")
        let image = try await frame(at: tick)
        guard let file = CGImageDestinationCreateWithURL(result.temporary as CFURL,
                                                         UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.output }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw Failure.output }
        try result.seal()
        try result.publish()
    }

    func buffer(at tick: Int64, pool: CVMutablePixelBuffer.Pool) async throws -> CVReadOnlyPixelBuffer {
        let scene = try await compose(at: tick)
        guard previewOffline.isEmpty else { throw Failure.picture }
        let pixels = try pool.makeMutablePixelBuffer()
        let hlg = sequence.settings.isHLG
        pixels.withUnsafeBuffer { buffer in
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey,
                                  hlg ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                                  hlg ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                                  hlg ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            context.render(scene, to: buffer, bounds: bounds, colorSpace: outputSpace)
        }
        return CVReadOnlyPixelBuffer(pixels)
    }

    private func compose(at tick: Int64) async throws -> CIImage {
        try Task.checkCancellation()
        guard tick >= 0, tick < duration else { throw Failure.picture }
        flowFallback77 = false
        let background = sequence.settings.background ?? NLEBackground()
        let color = CGColor(srgbRed: background.red, green: background.green, blue: background.blue, alpha: 1)
        var scene = CIImage(color: CIColor(cgColor: color)).cropped(to: bounds)
        var needsBackdrop = background.blur
        var active = Set<UUID>()
        for track in sequence.tracks where track.kind == .video && track.hidden != true {
            guard let raw = tracksByTime[track.id]?.clip(at: tick) else { continue }
            let clip = raw.animated(at: tick)
            let local = tick - clip.start
            let current = try await prepared(clip, at: tick)
            active.insert(clip.id)
            if let transition = clip.transition, local < transition.duration {
                guard let prior = tracksByTime[track.id]?.clip(at: clip.start - 1), prior.end == clip.start else { throw Failure.picture }
                let previous = prior.animated(at: prior.end - 1)
                let advance = Int128(local) * Int128(previous.sourceOut - previous.sourceIn) / Int128(previous.duration)
                guard let continuation = previous.frozenAt ?? Int64(exactly: Int128(previous.sourceOut) + advance)
                else { throw Failure.picture }
                let tail = try await prepared(previous, at: tick, continuation: continuation)
                active.insert(previous.id)
                let incomingSurface = try surface(current, clip, backdrop: needsBackdrop)
                let outgoingSurface = try surface(tail, previous, backdrop: needsBackdrop)
                let layered = clip.blendMode != nil || previous.blendMode != nil
                let incoming = layered ? (clip.blendMode ?? .normal).mix(incomingSurface, over: scene) : incomingSurface
                let outgoing = layered ? (previous.blendMode ?? .normal).mix(outgoingSurface, over: scene) : outgoingSurface
                let samePanel = !needsBackdrop && previous.transform?.panel == clip.transform?.panel
                let region = samePanel ? panelBounds(clip.transform?.panel) : bounds
                let mix = try blend(outgoing, incoming, transition,
                                progress: Double(local) / Double(transition.duration), region: region)
                scene = mix.composited(over: scene)
                if tail != nil || current != nil { needsBackdrop = false }
            } else if let current, clip.opacity > 0 {
                let image = try surface(current, clip, backdrop: needsBackdrop)
                scene = (clip.blendMode ?? .normal).mix(image, over: scene)
                needsBackdrop = false
            }
        }
        following77 = following77.filter { active.contains($0.key) }
        let readers = active.union(following77.values)
        cursors = cursors.filter { readers.contains($0.key) }
        stills = stills.filter { active.contains($0.key) }
        keyTables = keyTables.filter { active.contains($0.key) }
        reverseFrames = reverseFrames.filter { active.contains($0.key) }
        for layer in sequence.pictureLayers ?? [] where layer.start <= tick && tick < layer.end {
            scene = layer.effect.applied(to: scene.cropped(to: bounds), at: tick)
        }
        let marks = sequence.marks(at: tick).filter { $0.isTitle && !$0.text.isEmpty }
        let legacy = marks.filter { $0.title == nil && $0.subtitle != true }.map(\.text).joined(separator: "  ")
        if !legacy.isEmpty { scene = try label(legacy).composited(over: scene) }
        let styled = marks.filter { $0.title != nil || $0.subtitle == true }
        let visible = Set(styled.map(\.id))
        titleImages = titleImages.filter { visible.contains($0.key) }
        for mark in styled {
            scene = try title(mark, at: tick).composited(over: scene)
        }
        return scene.cropped(to: bounds)
    }

    /// Composition shows the selected layer outside its panel and canvas.
    /// Keep the exact sequence-space extent even when downsampling its preview.
    func extent(at tick: Int64, clipID: UUID) async throws -> CGRect {
        try await unclipped(at: tick, clipID: clipID).extent
    }

    func layer(at tick: Int64, clipID: UUID) async throws -> (image: CGImage, extent: CGRect) {
        let layer = try await unclipped(at: tick, clipID: clipID)
        let box = layer.extent
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { throw Failure.picture }
        let scale = min(1, 1024 / max(box.width, box.height))
        let width = max(1, round(box.width * scale)), height = max(1, round(box.height * scale))
        let sx = width / box.width, sy = height / box.height
        guard sx.isFinite, sy.isFinite, (box.minX * sx).isFinite, (box.minY * sy).isFinite else {
            throw Failure.picture
        }
        let fitted = layer.transformed(by: .init(a: sx, b: 0, c: 0, d: sy, tx: -box.minX*sx, ty: -box.minY*sy))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let image = context.createCGImage(monitor(fitted), from: rect, format: .BGRA8, colorSpace: space) else {
            throw Failure.output
        }
        return (image, box)
    }

    private func unclipped(at tick: Int64, clipID: UUID) async throws -> CIImage {
        try Task.checkCancellation()
        guard let raw = sequence.tracks.lazy.filter({ $0.kind == .video }).flatMap(\.clips)
            .first(where: { $0.id == clipID }) else { throw Failure.picture }
        let clip = raw.animated(at: tick)
        guard let image = try await prepared(clip, at: tick) else { throw Failure.picture }
        return opacity(clip.opacity, of: try positioned(image, clip))
    }

    private func maskedSource(_ clip: NLEClip, at tick: Int64, continuation: Int64? = nil) async throws -> (CIImage, Int64)? {
        guard !previewOffline.contains(clip.sourceID) else { return nil }
        guard let time = continuation ?? clip.sourceTime(at: tick) else { return nil }
        guard let source = sources[clip.sourceID], !source.presentationTimes.isEmpty else { throw Failure.picture }
        guard let pts = source.presentationTime(at: clip.frozenAt ?? time) else { return nil }
        let image: CIImage
        if source.isStill == true {
            if let cached = stills[clip.id] { image = cached }
            else {
                guard let frame = CIImage(contentsOf: source.url, options: [
                    .applyOrientationProperty: true, .toneMapHDRtoSDR: !sequence.settings.isHLG
                ]) else { throw Failure.picture }
                image = frame
                stills[clip.id] = image
            }
        } else if clip.reverse == true && clip.frozenAt == nil {
            image = try await reverseImage(source, clip: clip.id, pts: pts)
        } else {
            image = try await decode(source.url, clip: clip.id, at: pts)
        }
        // Mask before any resampling so the covered source cannot bleed back in
        // through a later transform, stabilization, blur or transition tail.
        var covered = image
        for mask in clip.masks ?? [] { covered = try mask.apply(to: covered, source: clip.frozenAt ?? time) }
        if let ramp = clip.ramp?.multiPoint, source.isStill != true, clip.frozenAt == nil,
           ramp.method != .pick || ramp.blur > 0 {
            let times = source.presentationTimes
            var lo = 0, hi = times.count
            while lo < hi {
                let mid = lo + (hi-lo)/2
                if times[mid] <= pts { lo = mid+1 } else { hi = mid }
            }
            if lo < times.count, times[lo] < clip.sourceOut, time > pts || ramp.blur > 0 {
                let next = times[lo]
                let alternate = following77[clip.id] ?? UUID()
                following77[clip.id] = alternate
                var second = try await decode(source.url, clip: alternate, at: next)
                for mask in clip.masks ?? [] { second = try mask.apply(to: second, source: next) }
                var vectors: CIImage?
                if ramp.method == .flow && clip.masks == nil {
                    if let cache = computedFlow77, cache.0 == clip.id, cache.1 == pts { vectors = cache.2 }
                    else if let result = try? Ramp77.flow(covered,second) {
                        vectors = result
                        computedFlow77 = (clip.id,pts,result)
                    }
                }
                if ramp.method == .flow && vectors == nil { flowFallback77 = true }
                let fraction = Double(time-pts)/Double(next-pts)
                covered = ramp.interpolate(covered,second,fraction,flow:vectors)
            }
        }
        return (covered, pts)
    }

    /// The positioning view uses the full source before timeline transforms.
    func maskPreview(at tick: Int64, clipID: UUID) async throws -> CGImage {
        guard let clip = sequence.tracks.lazy.filter({ $0.kind == .video }).flatMap(\.clips)
                .first(where: { $0.id == clipID }),
              let (image, _) = try await maskedSource(clip, at: tick) else { throw Failure.picture }
        let scale = min(1, 640 / max(image.extent.width, image.extent.height))
        let preview = image.transformed(by: .init(scaleX: scale, y: scale))
        guard let result = context.createCGImage(monitor(preview), from: preview.extent, format: .BGRA8, colorSpace: space)
        else { throw Failure.output }
        return result
    }

    private func prepared(_ clip: NLEClip, at tick: Int64, continuation: Int64? = nil) async throws -> CIImage? {
        guard let (covered, pts) = try await maskedSource(clip, at: tick, continuation: continuation) else { return nil }
        let fixed = clip.stabilization?.correct(covered, at: pts) ?? covered
        let motion = clip.motion77?.process(fixed, at:pts, dest:bounds) ?? fixed
        let cropped = try orientedCrop(motion, clip.transform ?? NLETransform())
        var foreground = cropped
        var matte: CIImage?
        if let key = clip.chromaKey {
            let tables = keyTables[clip.id] ?? ChromaTables(key)
            keyTables[clip.id] = tables
            // Key the original colors. Apply the matte after grading and FX
            // so a LUT or a monochrome look cannot fill in the screen.
            matte = try tables.lookup(cropped, data: tables.matte)
            if let spill = tables.spill { foreground = try tables.lookup(cropped, data: spill) }
        }
        var output = try grade(clip.match77?.apply(foreground) ?? foreground, clip: clip)
        for effect in clip.pictureEffects ?? [] { output = effect.applied(to: output, at: tick) }
        if let matte {
            output = output.applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputMaskImageKey: matte,
                kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: output.extent)
            ]).cropped(to: output.extent)
        }
        return output
    }

    private func positioned(_ image: CIImage, _ clip: NLEClip) throws -> CIImage {
        let t = clip.transform ?? NLETransform()
        return try place(image, in: panelBounds(t.panel), fill: t.fill,
                         width: t.widthScale * clip.scale, height: t.heightScale * clip.scale,
                         x: clip.x, y: clip.y)
    }

    private func panelBounds(_ panel: String?) -> CGRect {
        switch panel {
        case "left": CGRect(x: 0, y: 0, width: bounds.midX, height: bounds.height)
        case "right": CGRect(x: bounds.midX, y: 0, width: bounds.midX, height: bounds.height)
        default: bounds
        }
    }

    /// The decoder has already applied asset orientation. Rotate clockwise,
    /// mirror along displayed axes, then measure crop in the resulting frame.
    /// Exact quarter turns avoid expanding the extent by one rounding pixel.
    private func orientedCrop(_ image: CIImage, _ t: NLETransform) throws -> CIImage {
        var result = image
        if t.rotation != 0 || t.flipX || t.flipY {
            let angle = -t.rotation.truncatingRemainder(dividingBy: 360) * .pi / 180
            let c = abs(cos(angle)) < 1e-12 ? 0 : cos(angle)
            let s = abs(sin(angle)) < 1e-12 ? 0 : sin(angle)
            let x = t.flipX ? -1.0 : 1.0, y = t.flipY ? -1.0 : 1.0
            let matrix = CGAffineTransform(a: c*x, b: s*y, c: -s*x, d: c*y, tx: 0, ty: 0)
            result = image.transformed(by: matrix)
        }
        let box = result.extent
        guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else { throw Failure.picture }
        guard t.left != 0 || t.right != 0 || t.top != 0 || t.bottom != 0 else { return result }
        let crop = CGRect(x: box.minX + t.left * box.width, y: box.minY + t.bottom * box.height,
                          width: box.width * (1 - t.left - t.right), height: box.height * (1 - t.top - t.bottom))
        guard crop.size.width > 0, crop.size.height > 0 else { throw Failure.picture }
        return result.cropped(to: crop)
    }

    private func place(_ image: CIImage, in panel: CGRect, fill: Bool, width: Double = 1,
                       height: Double = 1, x: Double = 0, y: Double = 0) throws -> CIImage {
        let box = image.extent
        let w = panel.width / box.width, h = panel.height / box.height
        let factor = fill ? max(w, h) : min(w, h)
        let sx = factor * width, sy = factor * height
        let tx = panel.midX + x - box.midX * sx
        let ty = panel.midY - y - box.midY * sy
        guard sx > 0, sy > 0, sx.isFinite, sy.isFinite, tx.isFinite, ty.isFinite,
              (box.width * sx).isFinite, (box.height * sy).isFinite else { throw Failure.picture }
        return image.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
    }

    private func opacity(_ value: Double, of image: CIImage) -> CIImage {
        guard value < 1 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: value)
        ])
    }

    private func surface(_ image: CIImage?, _ clip: NLEClip, backdrop: Bool) throws -> CIImage {
        var base = CIImage(color: .clear).cropped(to: bounds)
        guard let image, clip.opacity > 0 else { return base }
        if backdrop {
            let full = try place(image, in: bounds, fill: true)
            let radius = max(4, min(bounds.width, bounds.height) * 0.035)
            let blur = full.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: bounds)
            base = opacity(clip.opacity, of: blur)
        }
        let panel = panelBounds(clip.transform?.panel)
        let layer = try positioned(image, clip)
        guard layer.extent.intersects(panel) else { return base }
        let foreground = opacity(clip.opacity, of: layer.cropped(to: panel))
        return backdrop ? foreground.composited(over: base) : foreground
    }

    /// Downsample after composition so trial edits use the same positions, panel
    /// boundaries, mattes and effects as the delivered movie.
    func motionPreview(at tick: Int64) async throws -> CGImage {
        let scene = try await compose(at: tick)
        try Task.checkCancellation()
        let ratio = min(1, 512 / max(bounds.width, bounds.height))
        let target = CGRect(x: 0, y: 0, width: max(1, round(bounds.width * ratio)),
                            height: max(1, round(bounds.height * ratio)))
        let transform = CGAffineTransform(scaleX: target.width / bounds.width, y: target.height / bounds.height)
        guard let image = context.createCGImage(monitor(scene.transformed(by: transform)), from: target,
                                                 format: .BGRA8, colorSpace: space) else { throw Failure.output }
        return image
    }

    /// Blend transformed layers in their own track. Only then composite over
    /// lower tracks. Transparent pixels remain transparent throughout a blend.
    private func blend(_ a: CIImage, _ b: CIImage, _ transition: NLETransition,
                       progress t: Double, region: CGRect) throws -> CIImage {
        let clear = CIImage(color: .clear).cropped(to: region)
        let first = a.composited(over: clear).cropped(to: region)
        let second = b.composited(over: clear).cropped(to: region)
        func mix(_ source: CIImage, _ target: CIImage, _ time: Double) -> CIImage {
            source.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: target, kCIInputTimeKey: time
            ]).cropped(to: region)
        }
        if t <= 0 { return first }
        if t >= 1 { return second }
        // A mask replaces the outgoing pixels, including their alpha. Simply
        // overlaying the incoming image would leak the previous shot through.
        func reveal(_ mask: CIImage) -> CIImage {
            second.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: first, kCIInputMaskImageKey: mask
            ]).cropped(to: region)
        }
        let eased = t * t * (3 - 2 * t)
        switch transition.kind {
        case .curtain, .blinds:
            let count = transition.kind == .curtain ? 1 : 8
            let band = region.width / CGFloat(count)
            var matte = CIImage(color: .black).cropped(to: region)
            for i in 0..<count {
                let x = region.minX + CGFloat(i) * band
                let rect = CGRect(x: x, y: region.minY, width: band, height: region.height)
                let reveal = rect.insetBy(dx: band * (1 - eased) / 2, dy: 0)
                matte = CIImage(color: .white).cropped(to: reveal).composited(over: matte)
            }
            return reveal(matte)
        case .pushDown, .whipPan:
            let horizontal = transition.kind == .whipPan
            let extent = horizontal ? region.width : region.height
            let split = region.divided(atDistance: extent * eased, from: horizontal ? .maxXEdge : .maxYEdge)
            func shifted(_ image: CIImage, _ amount: Double) -> CIImage {
                image.transformed(by: .init(translationX: horizontal ? amount : 0, y: horizontal ? 0 : amount))
            }
            let incoming = shifted(second, extent * (1 - eased)).cropped(to: split.slice)
            let outgoing = shifted(first, -extent * eased).cropped(to: split.remainder)
            let joined = incoming.composited(over: outgoing).cropped(to: region)
            guard horizontal else { return joined }
            return joined.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                kCIInputAngleKey: 0, kCIInputRadiusKey: min(96, extent * 0.075) * sin(.pi * t)
            ]).cropped(to: region)
        case .spinFade:
            func spin(_ image: CIImage, _ amount: Double) -> CIImage {
                let angle = amount * 0.17
                let ratio = max(region.width / region.height, region.height / region.width)
                let scale = cos(angle) + ratio * abs(sin(angle))
                let xf = CGAffineTransform(translationX: region.midX, y: region.midY)
                    .rotated(by: angle).scaledBy(x: scale, y: scale)
                    .translatedBy(x: -region.midX, y: -region.midY)
                return image.transformed(by: xf).cropped(to: region)
            }
            return mix(spin(first, eased), spin(second, eased - 1), eased)
        case .iris, .irisClose:
            let feather = min(region.width, region.height) * 0.06
            let closing = transition.kind == .irisClose
            let outer = (hypot(region.width, region.height) / 2 + feather) * (closing ? 1 - eased : eased)
            guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: region.midX, y: region.midY),
                "inputRadius0": max(0, outer - feather), "inputRadius1": outer,
                "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ])?.outputImage else { throw Failure.output }
            return reveal(closing ? gradient.applyingFilter("CIColorInvert") : gradient)
        case .softSweep, .diagonal:
            let dx = region.width, dy = transition.kind == .diagonal ? -region.height : 0
            let edge: CGFloat = transition.kind == .diagonal ? 0.012 : 0.15
            let p = (1 + 2 * edge) * eased - edge
            func point(_ amount: CGFloat) -> CIVector {
                CIVector(x: region.minX + amount * dx, y: region.maxY + amount * dy)
            }
            guard let gradient = CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": point(p - edge), "inputPoint1": point(p + edge),
                "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ])?.outputImage else { throw Failure.output }
            return reveal(gradient)
        case .splitOpen:
            let shift = region.width * eased / 2
            let side = region.width / 2 - shift
            let left = first.transformed(by: .init(translationX: -shift, y: 0))
                .cropped(to: region.divided(atDistance: side, from: .minXEdge).slice)
            let right = first.transformed(by: .init(translationX: shift, y: 0))
                .cropped(to: region.divided(atDistance: side, from: .maxXEdge).slice)
            let center = second.cropped(to: region.insetBy(dx: side, dy: 0))
            return center.composited(over: left).composited(over: right).cropped(to: region)
        case .pushUp:
            let shift = region.height * eased
            let split = region.divided(atDistance: shift, from: .minYEdge)
            let outgoing = first.transformed(by: .init(translationX: 0, y: shift))
            let incoming = second.transformed(by: .init(translationX: 0, y: shift - region.height))
            return incoming.cropped(to: split.slice).composited(over: outgoing.cropped(to: split.remainder))
        case .zoomDissolve:
            func zoom(_ image: CIImage, by scale: CGFloat, around x: CGFloat) -> CIImage {
                image.transformed(by: .init(a: scale, b: 0, c: 0, d: scale,
                                             tx: x * (1 - scale), ty: region.midY * (1 - scale)))
                    .cropped(to: region)
            }
            return mix(zoom(first, by: 1 + 0.4 * eased, around: region.midX - region.width / 6),
                       zoom(second, by: 1 + 0.4 * (1 - eased), around: region.midX + region.width / 6), eased)
        case .dissolve: return mix(first, second, t)
        case .black, .white, .dip:
            let color: CIColor
            switch transition.kind {
            case .white: color = .white
            case .black: color = .black
            default: color = CIColor(cgColor: rgb(transition.color))
            }
            let matte = CIImage(color: color).cropped(to: region)
            return t < 0.5 ? mix(first, matte, 2*t) : mix(matte, second, 2*t - 1)
        case .wipe, .slide, .push:
            let split = region.divided(atDistance: region.width * t, from: .minXEdge)
            let outgoing = transition.kind == .push
                ? first.transformed(by: .init(translationX: t * region.width, y: 0)) : first
            let incoming = transition.kind == .wipe
                ? second : second.transformed(by: .init(translationX: (t - 1) * region.width, y: 0))
            return incoming.cropped(to: split.slice).composited(over: outgoing.cropped(to: split.remainder))
        case .blur:
            let radius = min(region.width, region.height) * 0.06 * sin(.pi * t)
            return mix(first, second, t).clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: region)
        }
    }

    private func rgb(_ hex: String, alpha: Double = 1) -> CGColor {
        let value = UInt32(hex.hasPrefix("#") ? String(hex.dropFirst()) : hex, radix: 16) ?? 0
        return CGColor(srgbRed: Double((value >> 16) & 255) / 255,
                       green: Double((value >> 8) & 255) / 255,
                       blue: Double(value & 255) / 255, alpha: alpha)
    }

    /// Input has already been oriented, cropped and converted from HDR when
    /// necessary. Work in linear light except for display-referred sequence
    /// curves and a user-supplied Rec.709 lookup table. Mix before track alpha.
    private func grade(_ source: CIImage, clip: NLEClip) throws -> CIImage {
        guard let a = clip.adjustments, a.intensity > 0 else { return source }
        var image = source
        if a.exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a.exposure]) }
        if a.temperature != 6500 || a.tint != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: a.temperature, y: a.tint),
                "inputTargetNeutral": CIVector(x: 6500, y: 0)
            ])
        }
        if a.contrast != 1 || a.brightness != 0 || a.saturation != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: a.brightness, kCIInputContrastKey: a.contrast, kCIInputSaturationKey: a.saturation
            ])
        }
        let neutral = NLEAdjustments()
        if a.wheels != nil || a.highlights != 0 || a.shadows != 0 || a.blacks != 0 ||
            a.red != neutral.red || a.green != neutral.green || a.blue != neutral.blue {
            let curves: Data
            if let cached = curveData[clip.id] { curves = cached }
            else {
                curves = try toneCurves(a)
                curveData[clip.id] = curves
            }
            image = image.applyingFilter("CIColorCurves", parameters: [
                "inputCurvesData": curves, "inputCurvesDomain": CIVector(x: 0, y: 1), "inputColorSpace": outputSpace
            ])
        }
        if let cube = a.cube {
            guard let data = cube.rgba else { throw Failure.missingLUT(cube.name) }
            if !verifiedCubes.contains(clip.id) {
                guard (2...33).contains(cube.dimension),
                      data.count == cube.dimension * cube.dimension * cube.dimension * 16,
                      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == cube.digest,
                      data.withUnsafeBytes({ bytes in
                          for i in stride(from: 0, to: bytes.count, by: 4) {
                              let value = bytes.loadUnaligned(fromByteOffset: i, as: Float.self)
                              if !(0...1).contains(value) || (i % 16 == 12 && value != 1) { return false }
                          }
                          return true
                      }) else { throw Failure.missingLUT(cube.name) }
                verifiedCubes.insert(clip.id)
            }
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": cube.dimension, "inputCubeData": data, "inputColorSpace": space
            ])
        }
        if a.sharpness > 0 {
            image = image.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: a.sharpness
            ]).cropped(to: source.extent)
        }
        if a.intensity < 1 {
            image = source.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: image, kCIInputTimeKey: a.intensity
            ])
        }
        return image.cropped(to: source.extent)
    }

    /// The black control peaks at 0. Shadows and highlights peak at 1/3 and
    /// 2/3 respectively and vanish at both end points. Apply each channel's
    /// five equally spaced control points to the resulting signal.
    private func toneCurves(_ adjustments: NLEAdjustments) throws -> Data {
        let channels = [adjustments.red, adjustments.green, adjustments.blue]
        guard channels.allSatisfy({ $0.count == 5 && $0.allSatisfy { (0...1).contains($0) } }) else {
            throw Failure.output
        }
        var values = [Float]()
        values.reserveCapacity(257 * 3)
        for i in 0...256 {
            let x = Double(i)/256
            let inverse = 1 - x
            let dark = adjustments.blacks * 0.25 * pow(inverse, 4)
            let tone = x * inverse * 2 * (adjustments.shadows * inverse + adjustments.highlights * x)
            let position = min(1,max(0,x + dark + tone)) * 4
            let left = min(3,Int(position))
            let u = position - Double(left)
            for (index, points) in channels.enumerated() {
                var value = points[left] + (points[left+1] - points[left])*u
                if let wheels = adjustments.wheels {
                    // Three overlapping, smooth tonal ranges. Project the color
                    // wheel vector onto the three RGB primaries 120° apart.
                    let weights = [inverse*inverse, 4*x*inverse, x*x]
                    for (n, wheel) in wheels.enumerated() {
                        let shift = [wheel.x, -0.5*wheel.x + 0.8660254*wheel.y, -0.5*wheel.x - 0.8660254*wheel.y]
                        value += weights[n] * shift[index] * 0.16
                    }
                    value = min(1, max(0, value))
                }
                values.append(Float(value))
            }
        }
        return values.withUnsafeBytes { Data($0) }
    }

    /// Analyze a bounded Rec.709 rendition of the displayed frame. The
    /// histogram reports sampled pixels (at most 1024 on the long side).
    nonisolated static func histogram(_ image: CGImage) -> [[Int]] {
        var channels = Array(repeating: Array(repeating: 0, count: 256), count: 3)
        let ratio = min(1,1024 / Double(max(image.width, image.height)))
        let width = max(1,Int(round(Double(image.width)*ratio)))
        let height = max(1,Int(round(Double(image.height)*ratio)))
        guard let space = CGColorSpace(name: CGColorSpace.itur_709),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width*4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return channels }
        bitmap.draw(image, in: CGRect(x: 0,y: 0,width: width,height: height))
        for p in stride(from: 0, to: width*height*4, by: 4) {
            let alpha = Int(bytes[p+3])
            if alpha == 0 { continue }
            for channel in 0..<3 {
                let value = min(255, Int(bytes[p+channel])*255/alpha)
                channels[channel][value] += 1
            }
        }
        return channels
    }

    /// Freeze one conservative exposure and contrast estimate for the clip.
    /// No per-frame adaptation, so a change of scene will not pump brightness.
    nonisolated static func automatic(_ image: CGImage) -> NLEAdjustments {
        let rgb = histogram(image)
        let count = rgb[0].reduce(0,+)
        var a = NLEAdjustments()
        guard count > 0 else { return a }
        let weights = [0.2126,0.7152,0.0722]
        func quantile(_ q: Double) -> Double {
            var result = 0.0
            for c in 0..<3 {
                var sum = 0
                for i in 0..<256 {
                    sum += rgb[c][i]
                    if Double(sum) >= Double(count)*q {
                        result += weights[c]*Double(i)/255
                        break
                    }
                }
            }
            return result
        }
        let low = quantile(0.02), mid = quantile(0.5), high = quantile(0.98)
        guard high > 0.01 else { return a }
        let ev = 1.8*log2(0.45/max(0.04,mid))
        a.exposure = min(1.5, max(-1.5,min(ev,1.8*log2(1/high))))
        if high-low > 0.12 { a.contrast = min(1.12,max(1,0.80/(high-low))) }
        return a
    }

    /// The reader decodes forward. For reverse playback, amortize seeks
    /// across a small group of actual VFR samples. Leave 4K unbatched when
    /// a conservative BGRA estimate would exceed 24 MiB per active clip.
    private func reverseImage(_ source: NLESource, clip: UUID, pts: Int64) async throws -> CIImage {
        if let frame = reverseFrames[clip]?[pts] { return frame }
        guard let prior = cursors[clip]?.image else { return try await decode(source.url, clip: clip, at: pts) }
        let bytes = max(1, prior.extent.width * prior.extent.height * 4)
        let count = min(12, max(1, Int(24*1024*1024 / bytes)))
        guard count > 1 else { return try await decode(source.url, clip: clip, at: pts) }
        let stamps = source.presentationTimes
        var lower = 0, upper = stamps.count
        while lower < upper {
            let mid = lower + (upper-lower)/2
            if stamps[mid] < pts { lower = mid + 1 } else { upper = mid }
        }
        guard lower < stamps.count, stamps[lower] == pts else { throw Failure.picture }
        reverseFrames[clip] = nil
        var frames = [Int64: CIImage]()
        for stamp in stamps[max(0,lower-count+1)...lower] {
            frames[stamp] = try await decode(source.url, clip: clip, at: stamp)
        }
        guard let result = frames[pts] else { throw Failure.picture }
        reverseFrames[clip] = frames
        return result
    }

    private struct Cursor {
        let reader: AVAssetReader
        let frames: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        let orientation: CGAffineTransform
        let rec709: Bool
        var tick: Int64
        var image: CIImage?
    }

    // One forward reader per active occurrence. Remove it before awaiting so
    // concurrent seeks cannot advance a reader already in use by another request.
    private func decode(_ url: URL, clip: UUID, at pts: Int64) async throws -> CIImage {
        let scale = CMTimeScale(NLETime.scale)
        var cursor: Cursor
        if let prior = cursors.removeValue(forKey: clip), prior.tick <= pts, pts - prior.tick < NLETime.scale {
            cursor = prior
        } else {
            let asset = NLEImport.restrictedAsset(url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.picture }
            // Convert the track's top-left display coordinates to Core Image's
            // bottom-left coordinates. Centering below absorbs the translation.
            let matrix = try await track.load(.preferredTransform)
            let transform = CGAffineTransform(a: matrix.a, b: -matrix.b, c: -matrix.c, d: matrix.d, tx: 0, ty: 0)
            let info = NLEImport.ColorInfo(try await track.load(.formatDescriptions))
            let pixelFormat: OSType
            if info.alpha { pixelFormat = sequence.settings.isHLG ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA }
            else if info.hdr || info.highDepth { pixelFormat = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange }
            else if info.nativeYUV { pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange }
            else { pixelFormat = kCVPixelFormatType_32BGRA }
            let reader = try AVAssetReader(asset: asset)
            // Back up one tick to cover half-tick rounding during VFR indexing.
            reader.timeRange = CMTimeRange(start: CMTime(value: max(0, pts - 1), timescale: scale),
                                           duration: .positiveInfinity)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ])
            guard reader.canAdd(output) else { throw Failure.picture }
            cursor = Cursor(reader: reader, frames: reader.outputProvider(for: output),
                            orientation: transform, rec709: info.rec709, tick: -1)
            try reader.start()
        }
        while cursor.tick < pts {
            try Task.checkCancellation()
            guard let sample = try await cursor.frames.next() else { throw cursor.reader.error ?? Failure.picture }
            let stamp = sample.presentationTimeStamp.convertScale(scale, method: .roundHalfAwayFromZero)
            guard stamp.isNumeric, stamp.value <= pts else { throw Failure.picture }
            cursor.tick = stamp.value
            if stamp.value == pts {
                // Use the sequence's exact transfer curve for explicitly tagged
                // Rec.709 input. An inferred profile can brighten near-black on
                // each export/reimport cycle. Keep other sources color managed.
                let options: [CIImageOption: Any] = cursor.rec709 ? [.colorSpace: space] : [.toneMapHDRtoSDR: !sequence.settings.isHLG]
                cursor.image = sample.withUnsafeSampleBuffer { buffer in
                    buffer.imageBuffer.map { CIImage(cvPixelBuffer: $0, options: options) }
                }
            }
        }
        guard let image = cursor.image else { throw Failure.picture }
        cursors[clip] = cursor
        return image.transformed(by: cursor.orientation)
    }

    private func title(_ mark: NLEMark, at tick: Int64) throws -> CIImage {
        let style = mark.title ?? NLETitle(size: max(12, bounds.height * 0.06),
                                           y: bounds.height * 0.32, backgroundOpacity: 0.75)
        let image: CIImage
        if let prior = titleImages[mark.id] { image = prior }
        else {
            image = try typeset(mark.text, style)
            titleImages[mark.id] = image
        }
        let time: Int64
        switch mark.anchor {
        case .sequence: time = tick
        case .clip(let id):
            time = sequence.tracks.lazy.flatMap(\.clips).first { $0.id == id }?.localTime(at: tick) ?? mark.start
        case .source(let id):
            time = sequence.tracks.lazy.flatMap(\.clips).compactMap { clip in
                guard clip.sourceID == id, let t = clip.sourceTime(at: tick), t >= mark.start, t < mark.end
                else { return nil as Int64? }
                return t
            }.first ?? mark.start
        }
        let local = time - mark.start
        var position = style.sample(.position, at: local)
        if style.follows77 == true, case .clip(let id) = mark.anchor,
           let clip = sequence.tracks.lazy.flatMap(\.clips).first(where: { $0.id == id }),
           let motion = clip.motion77, let source = clip.sourceTime(at:tick) {
            let offset = motion.offset(source,bounds)
            position.value += offset.x
            position.y += offset.y
        }
        let u = Double(local) / Double(mark.end - mark.start)
        let fraction = style.transitionFraction ?? 0.2
        let arrival = u < fraction
        let transition = arrival ? style.entrance : style.exit
        let edgeProgress = NLETitle.Curve.ease.sample(min(1, (arrival ? u : 1 - u) / fraction))
        let scale = style.sample(.scale, at: local).value * (transition == .iris ? 0.72 + 0.28 * edgeProgress : 1)
        let layer = scale == 1 ? image : image.transformed(by: .init(scaleX: scale, y: scale))
        let edge = min(1, max(0, 5 * min(u, 1-u)))
        var y = bounds.midY - layer.extent.midY
        var alpha = 1.0
        switch style.animation {
        case "fade": alpha = edge
        case "rise":
            let t = min(1, 4*u)
            y -= (1-t)*(1-t)*style.size*1.5
            alpha = t
        case "roll": y = -layer.extent.height + u*(bounds.height + layer.extent.height)
        default: break
        }
        var x = bounds.midX - layer.extent.midX + position.value
        var output = layer
        switch transition ?? .none {
        case .none: break
        case .fade, .iris: alpha *= edgeProgress
        case .lift:
            y += (arrival ? -1 : 1) * (1 - edgeProgress) * style.size
            alpha *= edgeProgress
        case .slide:
            x += (arrival ? -1 : 1) * (1 - edgeProgress) * style.size * 2
            alpha *= edgeProgress
        case .wipe:
            if edgeProgress <= 0 { return CIImage(color: .clear).cropped(to: bounds) }
            let w = layer.extent.width * edgeProgress
            output = layer.cropped(to: CGRect(x: arrival ? layer.extent.minX : layer.extent.maxX - w,
                                            y: layer.extent.minY, width: w, height: layer.extent.height))
        }
        let move = CGAffineTransform(translationX: round(x), y: round(y - position.y))
        return opacity(alpha * style.sample(.opacity, at: local).value, of: output).transformed(by: move)
    }

    /// Cache one glyph image per active title. Position and opacity remain
    /// separate, so rolling text does not need new glyphs at every frame.
    private func typeset(_ text: String, _ style: NLETitle) throws -> CIImage {
        guard style.size.isFinite, style.size > 0, style.size <= 4096,
              style.stroke.isFinite, style.stroke >= 0, style.stroke <= 512,
              text.utf8.count <= 256 * 1024 else { throw Failure.output }
        let font = CTFontCreateWithName(style.font as CFString, style.size, nil)
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): rgb(style.color)
        ]
        if style.stroke > 0 {
            attributes[.init(kCTStrokeWidthAttributeName as String)] = -100 * style.stroke / style.size
            attributes[.init(kCTStrokeColorAttributeName as String)] = CGColor(gray: 0, alpha: 1)
        }
        let layout = try GraphicLayout77(text, style: style, canvas: bounds.size, font: font, attributes: attributes)
        let lines = layout.lines, widths = layout.widths
        let lineHeight = layout.lineHeight, padding = layout.padding
        let width = layout.width, height = layout.height, scale = layout.scale
        let w = ceil(width * scale), h = ceil(height * scale)
        guard w.isFinite, h.isFinite, w > 0, h > 0, h <= 16384, w*h <= 16_777_216,
              let bitmap = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.output }
        bitmap.scaleBy(x: scale, y: scale)
        if style.backgroundOpacity > 0 {
            bitmap.setFillColor(rgb(style.background, alpha: style.backgroundOpacity))
            bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        if style.shadow {
            let amount = max(1, style.size*0.055)
            bitmap.setShadow(offset: .init(width: amount, height: -amount), blur: amount,
                             color: CGColor(gray: 0, alpha: 0.8))
        }
        for i in lines.indices {
            let x: Double
            switch style.align {
            case "left": x = padding
            case "right": x = width - padding - widths[i]
            default: x = (width - widths[i]) * 0.5
            }
            let y = height - padding - CTFontGetAscent(font) - Double(i)*lineHeight
            bitmap.textPosition = .init(x: x, y: y)
            CTLineDraw(lines[i], bitmap)
        }
        guard let rendered = bitmap.makeImage() else { throw Failure.output }
        return CIImage(cgImage: rendered)
    }

    private func label(_ text: String) throws -> CIImage {
        if let caption, caption.0 == text { return caption.1 }
        let size = max(12, round(bounds.height / 10))
        let string = NSAttributedString(string: text, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(string)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let height = ceil(size * 1.5)
        guard let bitmap = CGContext(data: nil, width: Int(bounds.width), height: Int(height),
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.output }
        bitmap.setFillColor(gray: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: bounds.width, height: height))
        let shrink = min(1, bounds.width * 0.94 / max(1, width))
        bitmap.translateBy(x: (bounds.width - width * shrink) / 2, y: (height - size * shrink * 0.7) / 2)
        bitmap.scaleBy(x: shrink, y: shrink)
        CTLineDraw(line, bitmap)
        guard let rendered = bitmap.makeImage() else { throw Failure.output }
        let label = CIImage(cgImage: rendered).transformed(by: .init(translationX: 0, y: round(bounds.height * 0.03)))
        caption = (text, label)
        return label
    }
}

extension PictureEffect.Blend {
    func mix(_ image: CIImage, over base: CIImage) -> CIImage {
        if self == .normal { return image.composited(over: base) }
        let filter = "CI" + rawValue.replacingOccurrences(of: " ", with: "") + "BlendMode"
        return image.applyingFilter(filter, parameters: [kCIInputBackgroundImageKey: base]).cropped(to: base.extent)
    }
}

extension PictureEffect {
    // A repeatable tile gives the same grain for a frame regardless of seek
    // order, playback rate or when an export leaves the queue.
    private static let grainTile: CIImage = {
        var seed: UInt32 = 0x37a292
        var data = Data()
        for _ in 0..<(192 * 192) {
            seed = 1664525 &* seed &+ 1013904223
            data.append(96 + UInt8(seed >> 26))
        }
        return CIImage(bitmapData: data, bytesPerRow: 192, size: CGSize(width: 192, height: 192),
                       format: .L8, colorSpace: nil)
    }()

    func applied(to source: CIImage, at tick: Int64 = 0) -> CIImage {
        guard enabled, intensity > 0 else { return source }
        let box = source.extent
        let radius = min(box.width, box.height)
        let result: CIImage
        switch kind {
        case .noir: result = source.applyingFilter("CIPhotoEffectNoir")
        case .instant: result = source.applyingFilter("CIPhotoEffectInstant")
        case .silver: result = source.applyingFilter("CIPhotoEffectTonal")
        case .ink: result = source.clampedToExtent().applyingFilter("CIComicEffect")
        case .poster: result = source.applyingFilter("CIColorPosterize", parameters: ["inputLevels": 5])
        case .sharp:
            result = source.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: min(8, radius * 0.0045), kCIInputIntensityKey: 1.65
            ])
        case .halation, .rays:
            let highlights = source.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0, kCIInputContrastKey: 2, kCIInputBrightnessKey: -0.22
            ]).applyingFilter("CIColorClamp")
            let light: CIImage
            if kind == .halation {
                light = highlights.applyingFilter("CIColorMatrix", parameters: [
                    "inputGVector": CIVector(x: 0, y: 0.22, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0.055, w: 0)
                ]).applyingGaussianBlur(sigma: min(38, radius * 0.021))
            } else {
                light = highlights.applyingFilter("CIMotionBlur", parameters: [
                    kCIInputAngleKey: 0, kCIInputRadiusKey: min(128, radius * 0.16)
                ])
            }
            result = PictureEffect.Blend.screen.mix(light.cropped(to: box), over: source)
        case .splitTone, .dusk:
            let cool = kind == .dusk
            result = source.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: cool ? 0.69 : 1.12, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: cool ? 0.81 : 0.94, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: cool ? 1.05 : 0.72, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0.023, z: cool ? 0.085 : 0.057, w: 0)
            ])
        case .mono: result = source.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        case .sepia: result = source.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 1])
        case .warm, .cool:
            result = source.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: kind == .warm ? 4400 : 9400, y: 0)
            ])
        case .mist:
            result = source.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.65, kCIInputContrastKey: 0.78, kCIInputBrightnessKey: 0.05
            ])
        case .grain:
            let frame = tick / (NLETime.scale / 120) % 192
            let noise = Self.grainTile.applyingFilter("CIAffineTile").transformed(by: CGAffineTransform(
                translationX: CGFloat((frame * 67) % 192), y: CGFloat((frame * 101) % 192)
            )).cropped(to: box)
            result = PictureEffect.Blend.softLight.mix(noise, over: source)
        case .leak, .flare:
            let seconds = Double(tick) / Double(NLETime.scale)
            let x = kind == .leak ? -0.07 + 0.13 * sin(seconds) : 0.75 + 0.07 * sin(seconds * 0.8)
            let y = kind == .leak ? 0.52 + 0.25 * cos(seconds) : 0.75 + 0.05 * cos(seconds)
            func spot(_ factor: Double, _ size: Double, _ color: CIColor) -> CIImage {
                let center = CIVector(x: box.midX + box.width * (x - 0.5) * factor,
                                      y: box.midY + box.height * (y - 0.5) * factor)
                return CIFilter(name: "CIRadialGradient", parameters: [
                    kCIInputCenterKey: center, "inputRadius0": 0, "inputRadius1": radius * size,
                    "inputColor0": color, "inputColor1": CIColor.clear
                ])?.outputImage?.cropped(to: box) ?? CIImage(color: .clear).cropped(to: box)
            }
            if kind == .leak {
                let wash = spot(1, 0.94, CIColor(red: 1, green: 0.12, blue: 0.025, alpha: 0.78))
                let core = spot(1, 0.38, CIColor(red: 1, green: 0.79, blue: 0.37, alpha: 0.84))
                result = PictureEffect.Blend.screen.mix(core.composited(over: wash), over: source)
            } else {
                let glow = spot(1, 0.32, CIColor(red: 1, green: 0.65, blue: 0.25, alpha: 0.55))
                let core = spot(1, 0.09, .white)
                let ghost = spot(-0.75, 0.13, CIColor(red: 0.15, green: 0.76, blue: 1, alpha: 0.48))
                let flare = core.composited(over: glow).composited(over: ghost)
                result = PictureEffect.Blend.screen.mix(flare, over: source)
            }
        case .directional:
            result = source.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: min(94, radius * 0.047), kCIInputAngleKey: (degrees ?? 30) * .pi / 180
            ])
        case .shadow:
            // Inset the foreground so the full cast shadow fits even on
            // opaque full-frame media. Transparent pixels retain their shape.
            let shrink = CGAffineTransform(translationX: box.midX * 0.1, y: box.midY * 0.1).scaledBy(x: 0.9, y: 0.9)
            let small = source.transformed(by: shrink)
            let black = CIFilter(name: "CIColorMatrix", parameters: [kCIInputImageKey: small,
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])?.outputImage ?? small
            let shadow = black.transformed(by: .init(translationX: radius*0.018, y: -radius*0.024))
                .applyingGaussianBlur(sigma: radius * 0.013)
            result = small.composited(over: shadow).composited(over: source)
        case .chrome: result = source.applyingFilter("CIPhotoEffectChrome")
        case .fade: result = source.applyingFilter("CIPhotoEffectFade")
        case .vignette:
            result = source.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: box.midX, y: box.midY),
                kCIInputRadiusKey: radius * 0.6, kCIInputIntensityKey: 0.95
            ])
        case .glow:
            result = source.clampedToExtent().applyingFilter("CIBloom", parameters: [
                kCIInputRadiusKey: min(60, radius * 0.045), kCIInputIntensityKey: 0.8
            ])
        case .blur: result = source.clampedToExtent().applyingGaussianBlur(sigma: min(40, radius * 0.018))
        case .mosaic:
            result = source.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: max(2, radius / 28), kCIInputCenterKey: CIVector(x: box.midX, y: box.midY)
            ])
        }
        let filtered = result.cropped(to: box)
        let image = blendMode?.mix(filtered, over: source) ?? filtered
        guard intensity < 1 else { return image }
        return source.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: image, kCIInputTimeKey: intensity
        ]).cropped(to: box)
    }
}

extension PictureMotion {
    func correct(_ image: CIImage, at time: Int64) -> CIImage {
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time < time { lo = mid + 1 } else { hi = mid }
        }
        let a = samples[max(0, lo-1)], b = samples[min(lo, samples.count-1)]
        let t = a.time == b.time ? 0 : Double(time-a.time) / Double(b.time-a.time)
        let box = image.extent
        let dx = box.width * (a.x + t*(b.x-a.x))
        let dy = box.height * (a.y + t*(b.y-a.y))
        let zoom = 1 / (1 - 2*margin)
        return image.clampedToExtent().transformed(by: CGAffineTransform(
            a: zoom, b: 0, c: 0, d: zoom, tx: box.midX*(1-zoom) + dx*zoom,
            ty: box.midY*(1-zoom) + dy*zoom)).cropped(to: box)
    }
}

extension NLEPicture {
    /// Estimate frame-to-frame translation on the oriented original. A
    /// trimmed or retimed clip still uses the original presentation times.
    func analyzeMotion(_ clip: NLEClip) async throws -> PictureMotion {
        guard let source = sources[clip.sourceID], source.isStill != true, clip.frozenAt == nil,
              let stamp = NLEImport.identity(source.url) else { throw Failure.picture }
        let start = source.presentationTime(at: clip.sourceIn) ?? clip.sourceIn
        let stamps = source.presentationTimes.filter { $0 >= start && $0 < clip.sourceOut }
        guard (5...1800).contains(stamps.count) else {
            throw Failure.motion("Choose a shot with 5–1,800 source frames. Split longer shots first.")
        }
        try await NLEMedia.verify(source)
        let w = 128, h = 96
        var prev = [UInt8]()
        var path = [CGPoint]()
        var pos = CGPoint.zero
        for time in stamps {
            try Task.checkCancellation()
            let image = try await decode(source.url, clip: clip.id, at: time)
            let box = image.extent
            let transform = CGAffineTransform(translationX: -box.minX, y: -box.minY)
                .concatenating(.init(scaleX: Double(w) / box.width, y: Double(h) / box.height))
            let small = image.transformed(by: transform)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            var pixels = [UInt8](repeating: 0, count: w*h*4)
            pixels.withUnsafeMutableBytes { data in
                context.render(small, toBitmap: data.baseAddress!, rowBytes: 4*w,
                               bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: space)
            }
            if !prev.isEmpty {
                let delta = Self.translation(from: prev, to: pixels, width: w, height: h)
                pos.x += delta.x
                // Bitmap rows increase downwards. CIImage translation uses a bottom-left origin.
                pos.y -= delta.y
            }
            path.append(pos)
            prev = pixels
        }
        guard NLEImport.identity(source.url) == stamp else { throw NLEImport.Failure.changed }
        var result = PictureMotion(samples: [], margin: 0)
        // Smooth local jitter while retaining sustained pans. A common
        // safety crop avoids borders and frame-by-frame zoom changes.
        for i in stamps.indices {
            let range = max(0, i-6)...min(i+6, path.count-1)
            let sum = range.reduce(CGPoint.zero) { CGPoint(x: $0.x+path[$1].x, y: $0.y+path[$1].y) }
            let x = min(0.06, max(-0.06, (sum.x / Double(range.count) - path[i].x) / Double(w)))
            let y = min(0.06, max(-0.06, (sum.y / Double(range.count) - path[i].y) / Double(h)))
            result.margin = max(result.margin, abs(x), abs(y))
            result.samples.append(.init(time: stamps[i], x: x, y: y))
        }
        guard result.margin > 0.0001 else { throw Failure.motion("No correctable shake was detected.") }
        return result
    }

    private static func translation(from a: [UInt8], to b: [UInt8], width w: Int, height h: Int) -> CGPoint {
        // Saturate large differences to reduce the effect of moving objects.
        // Prefer no correction for flat images, hard cuts and weak matches.
        func score(_ dx: Int, _ dy: Int) -> Int {
            var sum = 0
            let offset = 4 * (dy*w + dx)
            for y in stride(from: 8, to: h-8, by: 4) {
                for x in stride(from: 8, to: w-8, by: 4) {
                    let i = (y*w+x)*4
                    sum += min(48, abs(Int(a[i])-Int(b[i+offset])))
                }
            }
            return sum
        }
        let base = score(0,0)
        guard base > 560 else { return .zero }
        var best = base
        var point = CGPoint.zero
        for y in -5...5 {
            for x in -6...6 {
                let cost = score(x,y) + 32*(abs(x)+abs(y))
                if cost < best {
                    best = cost
                    point = CGPoint(x: x, y: y)
                }
            }
        }
        return best < 560*25 && best < base*9/10 ? point : .zero
    }
}

/// Compute the key in sRGB hue space. The cube is built once per active
/// occurrence, never serialized. Its alpha carries the matte independently
/// of the output color transfer function.
private struct ChromaTables {
    static let dimension = 33
    let matte: Data
    let spill: Data?

    init(_ key: PictureChromaKey) {
        let n = Self.dimension
        let count = n * n * n * 4
        var alpha = [Float](repeating: 0, count: count)
        var rgb = [Float](repeating: 1, count: key.spill == 0 ? 0 : count)
        let low = min(key.red,key.green,key.blue)
        let span = max(key.red,key.green,key.blue) - low
        let rKey = (key.red-low)/span, gKey = (key.green-low)/span, bKey = (key.blue-low)/span
        let values = (0..<n).map { Double($0) / Double(n-1) }
        var i = 0
        for b in values {
            for g in values {
                for r in values {
                    let floor = min(r,g,b), chroma = max(r,g,b) - floor
                    let divisor = max(0.001,chroma)
                    let dr = (r-floor)/divisor - rKey
                    let dg = (g-floor)/divisor - gKey
                    let db = (b-floor)/divisor - bKey
                    let distance = sqrt(dr*dr + dg*dg + db*db)
                    let t = min(1, max(0, (distance - key.tolerance) / max(0.001,key.softness)))
                    let saturation = min(1, max(0, (chroma - 0.045) / 0.15))
                    alpha[i+3] = Float(1 - (1 - t*t*(3-2*t))*saturation)
                    if !rgb.isEmpty {
                        let amount = key.spill * saturation * max(0, 1 - distance / (key.tolerance + key.softness + 0.45))
                        let luminance = 0.2126*r + 0.7152*g + 0.0722*b
                        rgb[i] = Float(r + (luminance-r)*amount)
                        rgb[i+1] = Float(g + (luminance-g)*amount)
                        rgb[i+2] = Float(b + (luminance-b)*amount)
                    }
                    i += 4
                }
            }
        }
        matte = alpha.withUnsafeBytes { Data($0) }
        spill = rgb.isEmpty ? nil : rgb.withUnsafeBytes { Data($0) }
    }

    func lookup(_ image: CIImage, data: Data) throws -> CIImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw NLEPicture.Failure.output }
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": Self.dimension, "inputCubeData": data, "inputColorSpace": space
        ])
    }
}

extension PictureMask {
    func apply(to image: CIImage, source: Int64) throws -> CIImage {
        let frame = image.extent
        let placement = sample(at: source)
        let x = frame.minX + placement.x * frame.width, y = frame.maxY - placement.y * frame.height
        let w = placement.width * frame.width, h = placement.height * frame.height
        let rect = CGRect(x: x-w/2, y: y-h/2, width: w, height: h)
        let size = min(w,h)
        let result: CIImage
        switch effect {
        case .blur:
            result = image.clampedToExtent().applyingGaussianBlur(sigma: min(120, max(1, size * (0.025 + strength*0.22))))
        case .pixelate:
            result = image.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: max(2, size * (0.04 + strength*0.36)),
                kCIInputCenterKey: CIVector(x: x, y: y)
            ])
        case .cover: result = CIImage(color: .black)
        case .saturation77: result = image.applyingFilter("CIColorControls",parameters:[kCIInputSaturationKey:strength*2])
        case .mono: result = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        }
        var matte: CIImage
        switch shape {
        case .object79:
            if let outline = placement.contour79 {
                matte = try outline.alpha(in:rect)
            } else {
                // Flagged frames retain a protective box, never a clear matte.
                matte = CIImage(color:.white).cropped(to:rect).composited(over:CIImage(color:.clear))
            }
        case .rectangle:
            matte = CIImage(color: .white).cropped(to: rect).composited(over: CIImage(color: .clear))
        case .oval:
            // A circular gradient in local coordinates scales to an ellipse.
            let radius = max(1, size/2)
            guard let circle = CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(x: 0, y: 0),
                "inputRadius0": radius - 0.5, "inputRadius1": radius + 0.5,
                "inputColor0": CIColor.white, "inputColor1": CIColor.clear
            ])?.outputImage else { throw NLEPicture.Failure.output }
            matte = circle.transformed(by: .init(a: w/(2*radius), b: 0, c: 0, d: h/(2*radius), tx: x, ty: y))
        }
        if let angle = placement.rotation79, angle != 0 {
            matte = matte.transformed(by: CGAffineTransform(translationX:x,y:y)
                .rotated(by:-angle * .pi / 180).translatedBy(x:-x,y:-y))
        }
        if feather > 0 { matte = matte.applyingGaussianBlur(sigma: min(100, size*0.14*feather)) }
        return result.cropped(to: frame).applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputMaskImageKey: matte.cropped(to: frame), kCIInputBackgroundImageKey: image
        ]).cropped(to: frame)
    }
}

/// One typesetting pass for renderer and inspector. Hard line breaks are
/// preserved. Word wrapping and fitting apply only when opted into by the style.
struct GraphicLayout77 {
    let lines: [CTLine]
    let widths: [Double]
    let lineHeight, padding, width, height, scale: Double
    init(_ text: String, style: NLETitle, canvas: CGSize, font: CTFont,
         attributes: [NSAttributedString.Key: Any]) throws {
        padding = ceil(max(3, style.size * 0.22 + style.stroke))
        lineHeight = ceil(max(style.size * 1.2, CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)))
        let safeWidth = max(1, canvas.width * 0.8 - abs(style.x) * 2)
        let safeHeight = max(1, canvas.height * 0.8 - abs(style.y) * 2)
        let maxWidth = max(style.size * 3, safeWidth - padding * 2)
        var output = [CTLine]()
        for row in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let string = NSAttributedString(string: String(row), attributes: attributes)
            if style.wrap == true && string.length > 0 {
                let setter = CTTypesetterCreateWithAttributedString(string)
                var start = 0
                while start < string.length {
                    var n = CTTypesetterSuggestLineBreak(setter, start, maxWidth)
                    if n == 0 { n = CTTypesetterSuggestClusterBreak(setter, start, maxWidth) }
                    guard n > 0, output.count < 4096 else { throw NLEPicture.Failure.output }
                    output.append(CTTypesetterCreateLine(setter, CFRange(location: start, length: n)))
                    start += n
                }
            } else {
                guard output.count < 4096 else { throw NLEPicture.Failure.output }
                output.append(CTLineCreateWithAttributedString(string))
            }
        }
        guard !output.isEmpty else { throw NLEPicture.Failure.output }
        lines = output
        widths = output.map { CTLineGetTypographicBounds($0, nil, nil, nil) }
        width = ceil((widths.max() ?? 0) + padding * 2)
        height = ceil(lineHeight * Double(lines.count) + padding * 2)
        if style.wrap == true {
            let w = safeWidth > 1 ? safeWidth : canvas.width * 0.8
            let h = safeHeight > 1 ? safeHeight : canvas.height * 0.8
            scale = min(1, w / width, style.animation == "roll" ? 1 : h / height)
        } else {
            scale = min(1, canvas.width * 0.96 / width)
        }
    }

    static func warning(_ text: String, style: NLETitle, settings: NLESettings) -> String? {
        guard style.valid, text.utf8.count <= 32768 else { return "Check text length and style values." }
        let font = CTFontCreateWithName(style.font as CFString, style.size, nil)
        let canvas = CGSize(width: settings.width, height: settings.height)
        let attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font]
        guard let layout = try? GraphicLayout77(text, style: style, canvas: canvas, font: font, attributes: attributes)
        else { return "Too many lines to render." }
        var x = abs(style.x), y = abs(style.y), factor = style.scale ?? 1
        for key in style.keys ?? [] {
            if key.channel == .position {
                x = max(x, abs(key.value))
                y = max(y, abs(key.y))
            }
            if key.channel == .scale { factor = max(factor, key.value) }
        }
        let w = ceil(layout.width * layout.scale), h = ceil(layout.height * layout.scale)
        if h > 16384 || w * h > 16_777_216 { return "Text exceeds the render limit. Shorten it or reduce its size." }
        let dx = x + w * factor / 2
        let dy = style.animation == "roll" ? 0 : y + h * factor / 2
        if dx > canvas.width / 2 || dy > canvas.height / 2 { return "Text may extend outside the picture." }
        if dx > canvas.width * 0.4 + 1 || dy > canvas.height * 0.4 + 1 { return "Text may cross the 10% safe margin." }
        if layout.scale < 0.6 { return "Text is reduced to fit. Shorten it or split it into more titles." }
        return nil
    }
}

extension NLEPicture {
    func analyze77(_ clip:NLEClip, draft:StudioMotion77, camera:Bool, anchor:Int64, range:ClosedRange<Int64>) async throws -> StudioMotion77 {
        guard let source = sources[clip.sourceID], source.isStill != true, clip.frozenAt == nil,
              let stamp = NLEImport.identity(source.url) else { throw Failure.motion("Choose a moving clip with available media.") }
        try await NLEMedia.verify(source)
        let first = source.presentationTime(at:clip.sourceIn) ?? clip.sourceIn
        let times = source.presentationTimes.filter { $0 >= first && $0 < clip.sourceOut }
        guard (2...120000).contains(times.count) else { throw Failure.motion("Select between 2 and 120,000 source frames.") }
        var result = draft
        func read(_ t:Int64) async throws -> [UInt8] {
            try Task.checkCancellation()
            let frame = try await decode(source.url,clip:clip.id,at:t)
            return try Analysis77.raster(frame,context:context)
        }
        let firstImage = try await decode(source.url,clip:clip.id,at:first)
        result.aspect = firstImage.extent.width/firstImage.extent.height
        if camera {
            var solver = Analysis77.Camera()
            result.camera = []
            for t in times {
                let pixels = try await read(t)
                result.camera.append(solver.next(pixels,time:t,aspect:result.aspect))
            }
            if result.camera.dropFirst().allSatisfy(\.lost) { throw Failure.motion("Too little detail. Try another shot.") }
        } else {
            var map = Dictionary(uniqueKeysWithValues:draft.subject.map { ($0.time,$0) })
            let seed = source.presentationTime(at:anchor) ?? anchor
            guard let lock = map[seed], lock.locked else { throw Failure.motion("Click the subject to lock a starting point.") }
            func subjectFrame(_ t: Int64) async throws -> SubjectTracker78.Frame {
                try Task.checkCancellation()
                let frame = try await decode(source.url, clip: clip.id, at: t)
                return try SubjectTracker78.Frame(frame, context: context)
            }
            let start = try await subjectFrame(seed)
            var back = SubjectTracker78()
            _ = back.next(start,time:seed,lock:lock)
            var front = SubjectTracker78()
            _ = front.next(start,time:seed,lock:lock)
            // Decode reverse requests in forward chunks to bound seeks and memory.
            let earlier = times.filter { $0 < seed && range.contains($0) }
            var end = earlier.count
            while end > 0 {
                let begin = max(0,end-12)
                var blocks = [SubjectTracker78.Frame]()
                for time in earlier[begin..<end] { blocks.append(try await subjectFrame(time)) }
                for j in (begin..<end).reversed() {
                    let t = earlier[j]
                    map[t] = back.next(blocks[j-begin],time:t,lock:map[t]?.locked == true ? map[t] : nil)
                }
                end = begin
            }
            for t in times where t > seed && range.contains(t) {
                let pixels = try await subjectFrame(t)
                map[t] = front.next(pixels,time:t,lock:map[t]?.locked == true ? map[t] : nil)
            }
            result.subject = times.map { map[$0] ?? .init(time:$0,x:lock.x,y:lock.y,lost:true) }
            result.analyzedEnd = clip.sourceOut
        }
        try Task.checkCancellation()
        guard NLEImport.identity(source.url) == stamp else { throw NLEImport.Failure.changed }
        return result
    }
}

extension NLEPicture {
    /// Resolve the tracked point against independent, frame-local instance
    /// maps. Instance IDs can be reassigned by Vision between any two frames.
    func outline79(_ clip: NLEClip, motion: StudioMotion77, mask: PictureMask,
                   range: ClosedRange<Int64>) async throws -> (StudioMotion77, PictureMask) {
        guard let source = sources[clip.sourceID], let stamp = NLEImport.identity(source.url),
              !motion.subject.isEmpty, motion.subject.count <= PictureMask.maximumKeys else {
            throw Failure.motion("Use an online shot up to 4,096 frames long for a subject mask.")
        }
        try await NLEMedia.verify(source)
        var path = motion, result = mask
        result.shape = .object79
        result.keys = []
        let existing = Dictionary(uniqueKeysWithValues:mask.keys.map { ($0.source,$0.box) })
        var detected = 0
        var previous: PictureMask.Box?
        for (i,s) in motion.subject.enumerated() {
            try Task.checkCancellation()
            var box: PictureMask.Box?
            if range.contains(s.time) && !s.lost {
                let frame = try await decode(source.url,clip:clip.id,at:s.time)
                box = try autoreleasepool {
                    guard let image = try SubjectTracker78.Frame(frame,context:context).image else { throw Failure.picture }
                    return try ObjectMask79.detect(image,pin:s.point)
                }
                if box != nil { detected += 1 }
            } else if let saved = existing[s.time], saved.contour79?.pinX == s.x, saved.contour79?.pinY == s.y {
                box = saved
            }
            if let found = box {
                if let p = previous, !s.locked {
                    let ratio = (found.width*found.height)/(p.width*p.height)
                    if !(0.5...2).contains(ratio) || hypot(p.x-found.x,p.y-found.y) > 0.15 {
                        path.subject[i].lost = true
                    }
                }
                previous = found
                result.keys.append(.init(source:s.time, box:found))
            } else {
                var fallback = mask.box
                fallback.contour79 = nil
                fallback.x = s.x; fallback.y = s.y
                path.subject[i].lost = true
                result.keys.append(.init(source:s.time,box:fallback))
            }
        }
        try Task.checkCancellation()
        guard detected > 0 else { throw Failure.motion("No foreground shape at this point. Click inside a clear subject or use an oval.") }
        guard NLEImport.identity(source.url) == stamp else { throw NLEImport.Failure.changed }
        return (path,result)
    }
}
