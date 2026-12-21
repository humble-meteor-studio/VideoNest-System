// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import Vision

/// One sequence handler per direction. A correction starts a new track so
/// drift on one side of a pin cannot move the pinned frame or the other side.
struct SubjectTracker78 {
    typealias Sample = StudioMotion77.Sample
    struct Frame {
        let gray: [UInt8]
        let image: CGImage?
        init(_ input: CIImage, context: CIContext) throws {
            gray = try Analysis77.raster(input, context: context)
            let b = input.extent
            let factor = min(1, 640 / max(b.width, b.height))
            let rect = CGRect(x: 0, y: 0, width: max(1, round(b.width * factor)),
                              height: max(1, round(b.height * factor)))
            let transform = CGAffineTransform(translationX: -b.minX, y: -b.minY)
                .concatenating(.init(scaleX: rect.width / b.width, y: rect.height / b.height))
            image = context.createCGImage(input.transformed(by: transform), from: rect,
                                         format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }

    private var sequence = VNSequenceRequestHandler()
    private var observation: VNDetectedObjectObservation?
    private var patch = Analysis77.Tracker()
    private var previous: Sample?
    private var offset = CGPoint.zero
    private var misses = 0

    mutating func next(_ frame: Frame, time: Int64, lock: Sample?) -> Sample {
        let fallback = patch.next(frame.gray, time: time, lock: lock)
        var sample = fallback
        defer { previous = sample }
        guard let image = frame.image else { observation = nil; return sample }
        if let lock {
            sequence = VNSequenceRequestHandler()
            misses = 0
            let aspect = Double(image.width) / Double(image.height)
            let w = min(0.30, max(0.075, 0.18 / aspect))
            let h = min(0.30, max(0.075, w * aspect * 0.8))
            let x = min(1-w, max(0, lock.x-w/2)), y = min(1-h, max(0, 1-lock.y-h/2))
            offset = CGPoint(x: lock.x-x-w/2, y: lock.y-(1-y-h/2))
            observation = VNDetectedObjectObservation(boundingBox: CGRect(x:x,y:y,width:w,height:h))
        }
        guard let input = observation else { return sample }
        let request = VNTrackObjectRequest(detectedObjectObservation: input)
        request.trackingLevel = .accurate
        do { try sequence.perform([request], on: image) }
        catch { observation = nil; return sample }
        guard let found = request.results?.first as? VNDetectedObjectObservation else {
            observation = nil
            return sample
        }
        observation = found
        guard lock == nil, let previous else { return sample }
        let box = found.boundingBox
        let x = box.midX + offset.x, y = 1 - box.midY + offset.y
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            observation = nil
            sample.lost = true
            return sample
        }
        // Retain the exact small-target matcher for crisp marks and graphics.
        // On textured subjects prefer the object track over a deforming patch.
        let px = Int(x * Double(Analysis77.w)), py = Int(y * Double(Analysis77.h))
        let detail = Analysis77.Patch(frame.gray, px, py, 7)
        let jump = hypot(x-previous.x, y-previous.y)
        let original = patch.anchor?.find(frame.gray, near: px, py, search: 2).2 ?? 255
        if !fallback.lost && original < 6 { misses = 0; return sample }
        if found.confidence >= 0.58 && detail.textured && jump < 0.105 && misses < 6 {
            sample = Sample(time:time, x:x, y:y)
            misses = 0
        } else {
            misses += 1
            if !fallback.lost && hypot(fallback.x-previous.x, fallback.y-previous.y) < 0.1 {
                misses = 0
            } else {
                sample = Sample(time:time, x:previous.x, y:previous.y, lost:true)
            }
        }
        return sample
    }
}
