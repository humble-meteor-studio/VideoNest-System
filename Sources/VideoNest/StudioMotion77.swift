// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage

struct StudioMotion77: Equatable, Codable, Sendable {
    struct Sample: Equatable, Codable, Sendable {
        var time: Int64
        var x, y: Double
        var angle = 0.0, zoom = 0.0
        var locked = false, lost = false
        var point: CGPoint { CGPoint(x:x,y:y) }
    }
    var subject = [Sample]()
    var camera = [Sample]()
    var strength = 0.8, crop = 0.14
    var radius = 10
    var pan = true
    var reframe = false, margin = 0.12
    var ease = 5
    var maskID: UUID?
    var aspect = 16.0/9
    func valid(_ duration: Int64) -> Bool {
        guard (analyzedEnd ?? 0) <= duration, (analyzedEnd ?? 0) >= 0, (0.001...1000).contains(aspect), (0...1).contains(strength), (0...0.5).contains(crop),
              (1...60).contains(radius), (0...24).contains(ease), (0...0.4).contains(margin),
              camera.count <= 120000, subject.count <= 120000 else { return false }
        for list in [subject,camera] {
            var last: Int64 = -1
            for s in list {
                guard s.time > last && s.time < duration && abs(s.x) < 1e5 && abs(s.y) < 1e5 &&
                    abs(s.angle) < 1e5 && abs(s.zoom) < 1e5 else { return false }
                last = s.time
            }
        }
        return subject.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
    }
    static func index(_ list: [Sample], _ time: Int64) -> Int {
        var lo = 0, hi = list.count
        while lo < hi {
            let mid = lo + (hi-lo)/2
            if list[mid].time <= time { lo = mid+1 } else { hi = mid }
        }
        return max(0,lo-1)
    }
    func target(_ t: Int64, smooth: Bool = false) -> CGPoint {
        guard !subject.isEmpty else { return CGPoint(x:0.5,y:0.5) }
        let i = Self.index(subject,t)
        if !smooth || subject[i].locked || ease == 0 { return subject[i].point }
        let range = max(0,i-ease)...min(subject.count-1,i+ease)
        var x = 0.0, y = 0.0, n = 0.0
        for k in range where !subject[k].lost {
            let weight = Double(ease+1-abs(k-i))
            x += subject[k].x*weight; y += subject[k].y*weight; n += weight
        }
        return n > 0 ? CGPoint(x:x/n,y:y/n) : subject[i].point
    }
    // Intentional linear replacement between user-locked samples. Do not
    // silently remove a loss warning when only one boundary was identified.
    mutating func bridgeLoss() {
        let stops = subject.indices.filter { subject[$0].locked }
        for (a,b) in zip(stops,stops.dropFirst()) where b > a+1 {
            guard subject[(a+1)..<b].contains(where: { $0.lost }) else { continue }
            let left = subject[a], right = subject[b]
            for i in (a+1)..<b {
                let t = Double(subject[i].time-left.time)/Double(right.time-left.time)
                subject[i].x = left.x+(right.x-left.x)*t
                subject[i].y = left.y+(right.y-left.y)*t
                subject[i].lost = false
            }
        }
    }
    func warnings(_ clip: NLEClip) -> [Range<Int64>] {
        guard !subject.isEmpty else { return [] }
        var ranges = [Range<Int64>]()
        func append(_ a: Int64, _ b: Int64) {
            let lo = max(a,clip.sourceIn), hi = min(clip.sourceOut,b)
            guard lo < hi else { return }
            if let last = ranges.last, last.upperBound >= lo { ranges[ranges.count-1] = last.lowerBound..<hi }
            else { ranges.append(lo..<hi) }
        }
        append(clip.sourceIn,subject[0].time)
        for i in subject.indices where subject[i].lost { append(subject[i].time,i+1 < subject.count ? subject[i+1].time : clip.sourceOut) }
        if let stop = analyzedEnd { append(stop,clip.sourceOut) }
        if let maskID {
            guard let m = clip.masks?.first(where: { $0.id == maskID }),
                  m.keys.count == subject.count,
                  zip(m.keys,subject).allSatisfy({ $0.matches79($1) })
            else { return [clip.sourceIn..<clip.sourceOut] }
        }
        return ranges
    }
    var analyzedEnd: Int64?
    func needsReview(_ clip: NLEClip) -> Bool { !warnings(clip).isEmpty }
    func correction(_ t: Int64,_ box: CGRect) -> CGAffineTransform {
        guard !camera.isEmpty && strength > 0 && crop > 0 else { return .identity }
        let i = Self.index(camera,t), p = camera[i]
        let indices = max(0,i-radius)...min(camera.count-1,i+radius)
        var dx = 0.0, dy = 0.0, a = 0.0, z = 0.0, weight = 0.0
        for k in indices {
            let w = Double(radius+1-abs(k-i))
            dx += w*(camera[k].x-p.x); dy += w*(camera[k].y-p.y)
            a += w*(camera[k].angle-p.angle); z += w*(camera[k].zoom-p.zoom); weight += w
        }
        let s = strength/weight
        dx = pan ? dx*s : -p.x*strength
        dy = pan ? dy*s : -p.y*strength
        a = min(0.15,max(-0.15,a*s))
        let ratio = max(box.width/box.height,box.height/box.width)
        // The inverse of every viewport corner must remain inside the source.
        let need = abs(a)*ratio + 2*hypot(dx*box.width,dy*box.height)/min(box.width,box.height)
        let budget = 1/(1-crop)-1
        let magnify = 1+min(budget,max(0,budget*0.72+z*s))
        let factor = min(1,(magnify-1)/max(0.000001,need))
        return CGAffineTransform(translationX:box.midX+dx*box.width*factor,y:box.midY-dy*box.height*factor)
            .rotated(by:-a*factor).scaledBy(x:magnify,y:magnify).translatedBy(x:-box.midX,y:-box.midY)
    }
    func viewport(_ t: Int64, _ b: CGRect, _ dest: CGRect) -> CGRect {
        guard reframe else { return b }
        let ratio = dest.width/dest.height
        let w = min(b.width,b.height*ratio), h = min(b.height,b.width/ratio)
        let matrix = correction(t,b)
        func center(_ p: CGPoint) -> CGPoint {
            CGPoint(x:b.minX+b.width*p.x,y:b.maxY-b.height*p.y).applying(matrix)
        }
        let wanted = center(target(t,smooth:true)), actual = center(target(t))
        func origin(_ v: Double,_ goal: Double,_ size: Double,_ low: Double,_ high: Double) -> Double {
            let slack = size*(0.5-margin)
            let bounded = max(goal-slack,min(goal+slack,v))
            return min(high-size,max(low,bounded-size/2))
        }
        return CGRect(x:origin(wanted.x,actual.x,w,b.minX,b.maxX),y:origin(wanted.y,actual.y,h,b.minY,b.maxY),width:w,height:h)
    }
    func process(_ image: CIImage, at time: Int64, dest: CGRect) -> CIImage {
        let b = image.extent
        let fixed = camera.isEmpty ? image : image.clampedToExtent().transformed(by:correction(time,b)).cropped(to:b)
        return reframe ? fixed.cropped(to:viewport(time,b,dest)) : fixed
    }
    func offset(_ t: Int64, _ dest: CGRect) -> CGPoint {
        let b = CGRect(x:0,y:0,width:aspect*1000,height:1000)
        let crop = viewport(t,b,dest)
        let p = target(t)
        let pt = CGPoint(x:p.x*b.width,y:(1-p.y)*b.height).applying(correction(t,b))
        let scale = min(dest.width/crop.width,dest.height/crop.height)
        return CGPoint(x:(pt.x-crop.midX)*scale,y:(crop.midY-pt.y)*scale)
    }
}

struct ColorMatch77: Equatable, Codable, Sendable {
    var slopes: [Double], offsets: [Double]
    var strength = 0.85
    var uncertain = false
    var valid: Bool {
        slopes.count == 3 && offsets.count == 3 && slopes.allSatisfy { (0.25...4).contains($0) } &&
        offsets.allSatisfy { abs($0) <= 1 } && (0...1).contains(strength)
    }
    struct Stats {
        var mean = [Double](), deviation = [Double]()
        var poor = false
        init(_ image: CGImage) throws {
            let data = try Analysis77.raster(CIImage(cgImage:image), context:CIContext(), width:96,height:54,gray:false)
            for c in 0..<3 {
                var sum = 0.0, sq = 0.0, clipped = 0
                for i in stride(from:c,to:data.count,by:4) {
                    let x = Double(data[i])/255
                    sum += x; sq += x*x
                    if x < 0.01 || x > 0.99 { clipped += 1 }
                }
                let n = Double(data.count/4)
                let avg = sum/n, dev = sqrt(max(0,sq/n-avg*avg))
                poor = poor || avg < 0.04 || avg > 0.95 || dev < 0.02 || Double(clipped)/n > 0.42
                mean.append(avg); deviation.append(dev)
            }
        }
    }
    static func fit(_ from: Stats, _ to: Stats) -> Self {
        var result = Self(slopes:[],offsets:[],uncertain:from.poor || to.poor)
        for i in 0..<3 {
            let gain = min(2,max(0.5,to.deviation[i]/max(0.02,from.deviation[i])))
            result.slopes.append(gain)
            result.offsets.append(max(-1,min(1,to.mean[i]-gain*from.mean[i])))
        }
        return result
    }
    func apply(_ image: CIImage) -> CIImage {
        guard valid && strength > 0 else { return image }
        let g = slopes.map { 1+($0-1)*strength }, b = offsets.map { $0*strength }
        let adjusted = image.applyingFilter("CIColorMatrix", parameters:[
            "inputRVector":CIVector(x:g[0],y:0,z:0,w:0),"inputGVector":CIVector(x:0,y:g[1],z:0,w:0),
            "inputBVector":CIVector(x:0,y:0,z:g[2],w:0),"inputBiasVector":CIVector(x:b[0],y:b[1],z:b[2],w:0)])
        // Preserve the original highlight detail near clipping.
        let highlight = image.applyingFilter("CIColorMatrix",parameters:[
            "inputRVector":CIVector(x:1,y:3.5,z:0.5,w:0),"inputBiasVector":CIVector(x:-3.85,y:0,z:0,w:0)])
            .applyingFilter("CIColorClamp")
        return image.applyingFilter("CIBlendWithRedMask",parameters:[kCIInputBackgroundImageKey:adjusted,kCIInputMaskImageKey:highlight]).cropped(to:image.extent)
    }
}

extension PictureMask.Key {
    func matches79(_ sample: StudioMotion77.Sample) -> Bool {
        source == sample.time && (box.contour79?.pinX ?? box.x) == sample.x &&
        (box.contour79?.pinY ?? box.y) == sample.y
    }
}
