// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import Vision

/// Keep the original domain after a cut. Re-fitting smooth curves at the cut
/// would reset their tangent and cause an audible speed change at every split.
struct Ramp77: Codable, Equatable, Sendable {
    enum Method: String, Codable, CaseIterable, Sendable {
        case pick = "Frame sampling", blend = "Frame blending", flow = "Optical flow"
    }
    struct Point: Codable, Equatable, Sendable {
        var t, y: Double
        init(_ t: Double, _ y: Double) { self.t = t; self.y = y }
    }
    var points = [Point(0,1),Point(0.2,0.25),Point(0.5,1.9),Point(0.8,0.25),Point(1,1)]
    var smooth = true
    var method = Method.pick
    var blur = 0.0
    var start = 0.0, end = 1.0
    var valid: Bool {
        (2...24).contains(points.count) && points.first?.t == 0 && points.last?.t == 1 &&
        zip(points,points.dropFirst()).allSatisfy { $1.t > $0.t } &&
        points.allSatisfy { (0.05...1.95).contains($0.y) } &&
        start >= 0 && end <= 1 && end > start && (0...1).contains(blur) && area > 0
    }
    mutating func slice(_ a: Double, _ b: Double) {
        let span = end-start
        end = min(end,start+b*span)
        start += a*span
    }
    func evaluate(_ t: Double) -> (level: Double, sum: Double) {
        var total = 0.0
        for i in 1..<points.count {
            let a = points[i-1], b = points[i], dx = b.t-a.t, dy = b.y-a.y
            if t <= b.t {
                let x = max(0,(t-a.t)/dx)
                let weight = smooth ? x*x*(3-2*x) : x
                let integral = smooth ? x*x*x*(1-x/2) : x*x/2
                return (a.y+dy*weight,total+dx*(a.y*x+dy*integral))
            }
            total += dx*(b.y+a.y)/2
        }
        return (points.last?.y ?? 1,total)
    }
    var area: Double { evaluate(end).sum-evaluate(start).sum }
    func rate(_ t: Double) -> Double { evaluate(start+t*(end-start)).level*(end-start)/area }
    func progress(_ t: Double) -> Double {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        return (evaluate(start+t*(end-start)).sum-evaluate(start).sum)/area
    }
    // Compute one displacement field per source pair. Transparent edges are
    // clamped for sampling. Restrict the analysis resolution for 4K footage.
    static func flow(_ a: CIImage, _ b: CIImage) throws -> CIImage {
        let box = a.extent
        let ratio = min(1,720/max(box.width,box.height))
        let xf = CGAffineTransform(translationX: -box.minX, y: -box.minY).scaledBy(x: 1, y: 1)
            .concatenating(.init(scaleX: ratio,y: ratio))
        let region = CGRect(x: 0,y: 0,width: floor(box.width*ratio),height: floor(box.height*ratio))
        let request = VNGenerateOpticalFlowRequest(targetedCIImage: b.transformed(by: xf).cropped(to: region), options: [:])
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        try VNImageRequestHandler(ciImage: a.transformed(by: xf).cropped(to: region), options: [:]).perform([request])
        guard let result = request.results?.first else { throw CocoaError(.fileReadCorruptFile) }
        return CIImage(cvPixelBuffer: result.pixelBuffer, options: [.colorSpace: NSNull()])
            .transformed(by: xf.inverted()).clampedToExtent()
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1/ratio,y: 0,z: 0,w: 0),
                "inputGVector": CIVector(x: 0,y: -1/ratio,z: 0,w: 0)])
    }
    func interpolate(_ a: CIImage, _ b: CIImage, _ fraction: Double, flow: CIImage?) -> CIImage {
        let rect = a.extent
        func warp(_ image: CIImage, _ t: Double) -> CIImage {
            guard let flow else { return image }
            let v = t/256
            let field = flow.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: v,y: 0,z: 0,w: 0),
                "inputGVector": CIVector(x: 0,y: v,z: 0,w: 0),
                "inputBiasVector": CIVector(x: 0.5,y: 0.5,z: 0,w: 0)])
            return image.clampedToExtent().applyingFilter("CIDisplacementDistortion",parameters: [
                "inputDisplacementImage": field, kCIInputScaleKey: 256]).cropped(to: rect)
        }
        func blend(_ x: CIImage, _ y: CIImage, _ t: Double) -> CIImage {
            x.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey:y,kCIInputTimeKey:t]).cropped(to: rect)
        }
        func sample(_ t: Double) -> CIImage { blend(warp(a,t),warp(b,t-1),t) }
        let center = sample(method == .pick ? 0 : fraction)
        guard blur > 0 else { return center }
        let edges = blend(sample(max(0,fraction-blur/2)),sample(min(1,fraction+blur/2)),0.5)
        return blend(center,edges,blur*2/3)
    }
}
