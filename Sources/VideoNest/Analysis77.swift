// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage

enum Analysis77 {
    typealias Sample = StudioMotion77.Sample
    static let w = 160, h = 96
    static func raster(_ image:CIImage, context:CIContext, width:Int = w, height:Int = h, gray:Bool = true) throws -> [UInt8] {
        let b = image.extent
        guard b.width > 0 && b.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let xf = CGAffineTransform(translationX:-b.minX,y:-b.minY)
            .concatenating(.init(scaleX:Double(width)/b.width,y:Double(height)/b.height))
        let scaled = image.transformed(by:xf)
        let space = CGColorSpace(name:CGColorSpace.linearSRGB)!
        var bytes = [UInt8](repeating:0,count:width*height*4)
        bytes.withUnsafeMutableBytes { p in
            context.render(scaled,toBitmap:p.baseAddress!,rowBytes:width*4,
                           bounds:CGRect(x:0,y:0,width:width,height:height),format:.RGBA8,colorSpace:space)
        }
        guard gray else { return bytes }
        var result = [UInt8](repeating:0,count:width*height)
        for i in result.indices {
            let k = 4*i
            let l = Int(bytes[k]) + 2*Int(bytes[k+1]) + Int(bytes[k+2])
            result[i] = UInt8(l/4)
        }
        return result
    }
    struct Patch {
        var x, y: Int
        var pixels: [UInt8]
        var radius: Int
        var textured: Bool
        init(_ bytes:[UInt8],_ a:Int,_ b:Int,_ r:Int) {
            radius = r
            x = max(r,min(w-r-1,a)); y = max(r,min(h-r-1,b))
            var values = [UInt8]()
            for j in stride(from:-r,through:r,by:2) {
                for i in stride(from:-r,through:r,by:2) { values.append(bytes[(y+j)*w+x+i]) }
            }
            pixels = values
            textured = Int(values.max() ?? 0)-Int(values.min() ?? 0) > 10
        }
        // Fit a small displacement to the residual intensity error at the
        // integer minimum. Rotation on a long shot is often subpixel per frame.
        func refine(_ bytes:[UInt8],_ a:Int,_ b:Int) -> CGPoint {
            let r = radius
            guard a > r && a < w-r-1 && b > r && b < h-r-1 else { return .zero }
            var xx = 0.0, yy = 0.0, xy = 0.0, ex = 0.0, ey = 0.0, k = 0
            for j in stride(from:-r,through:r,by:2) {
                for i in stride(from:-r,through:r,by:2) {
                    let p = (b+j)*w+a+i
                    let x = (Double(bytes[p+1])-Double(bytes[p-1]))/2
                    let y = (Double(bytes[p+w])-Double(bytes[p-w]))/2
                    let e = Double(pixels[k])-Double(bytes[p])
                    xx += x*x; yy += y*y; xy += x*y; ex += e*x; ey += e*y
                    k += 1
                }
            }
            let det = xx*yy-xy*xy
            guard det > 100 else { return .zero }
            return CGPoint(x:max(-0.5,min(0.5,(ex*yy-ey*xy)/det)),y:max(-0.5,min(0.5,(ey*xx-ex*xy)/det)))
        }
        func find(_ bytes:[UInt8],near a:Int,_ b:Int,search:Int) -> (Int,Int,Double) {
            guard textured else { return (a,b,255) }
            let r = radius
            let cx = min(w-r-1,max(r,a)), cy = min(h-r-1,max(r,b))
            var best = Int.max, xx = cx, yy = cy
            bytes.withUnsafeBufferPointer { data in
                pixels.withUnsafeBufferPointer { template in
                    for y in max(r,cy-search)...min(h-r-1,cy+search) {
                        for x in max(r,cx-search)...min(w-r-1,cx+search) {
                            var score = (abs(x-cx)+abs(y-cy))*3
                            var index = 0, row = (y-r)*w+x-r
                            while index < template.count && score < best {
                                var col = row
                                while col <= row+2*r {
                                    score += abs(Int(data[col])-Int(template[index]))
                                    index += 1
                                    col += 2
                                }
                                row += 2*w
                            }
                            if score < best { best = score; xx = x; yy = y }
                        }
                    }
                }
            }
            return (xx,yy,Double(best)/Double(pixels.count))
        }
    }
    struct Tracker {
        var pattern: Patch?
        var anchor: Patch?
        var last: Sample?
        var size = 8
        mutating func next(_ bytes:[UInt8],time:Int64,lock:Sample?) -> Sample {
            if let lock {
                pattern = Patch(bytes,Int(lock.x*Double(w)),Int(lock.y*Double(h)),size)
                anchor = pattern
                last = lock
                return lock
            }
            guard let pattern, var value = last else { return Sample(time:time,x:0.5,y:0.5,lost:true) }
            let x = Int((value.x*Double(w)).rounded()), y = Int((value.y*Double(h)).rounded())
            let (xx,yy,error) = pattern.find(bytes,near:x,y,search:value.lost ? 17 : 9)
            let updated = Patch(bytes,xx,yy,size)
            let weak = error > 25 || !updated.textured || xx <= size || xx >= w-size-1 || yy <= size || yy >= h-size-1
            if !weak {
                value.x = Double(xx)/Double(w); value.y = Double(yy)/Double(h)
                // Adapt the search patch to gradual changes. Keep the manually
                // pinned template as an independent check against drift.
                self.pattern = updated
            }
            let drift = anchor?.find(bytes,near:xx,yy,search:1).2 ?? 255
            value.lost = weak || drift > 32
            value.time = time; value.locked = false
            last = value
            return value
        }
    }
    // Robust similarity fit in square-pixel coordinates. Ignore independently
    // moving foreground blocks and reset the path at hard cuts.
    struct Camera {
        var previous = [UInt8]()
        var path = Sample(time:0,x:0,y:0)
        mutating func next(_ bytes:[UInt8], time:Int64, aspect:Double) -> Sample {
            defer { previous = bytes }
            path.time = time
            guard !previous.isEmpty else { return path }
            typealias Vector = (x:Double,y:Double,u:Double,v:Double)
            var grid = [Vector]()
            for y in [16,48,80] {
                for x in [20,60,100,140] {
                    let p = Patch(previous,x,y,4)
                    let (u,v,error) = p.find(bytes,near:x,y,search:5)
                    guard error < 14 else { continue }
                    let sub = p.refine(bytes,u,v)
                    let dx = (Double(u-x)+sub.x)*aspect/160
                    let dy = (Double(v-y)+sub.y)/96
                    grid.append(((Double(x)/160-0.5)*aspect,Double(y)/96-0.5,dx,dy))
                }
            }
            guard grid.count >= 4 else { path.lost = true; return path }
            func median(_ xs:[Double]) -> Double { xs.sorted()[xs.count/2] }
            let a = median(grid.map(\.u)), b = median(grid.map(\.v))
            let kept = grid.filter { hypot($0.u-a,$0.v-b) < 0.035 }
            guard kept.count >= 4 else { path.lost = true; return path }
            let n = Double(kept.count)
            let x = kept.map(\.x).reduce(0,+)/n, y = kept.map(\.y).reduce(0,+)/n
            let u = kept.map(\.u).reduce(0,+)/n, v = kept.map(\.v).reduce(0,+)/n
            var dot = 0.0, cross = 0.0, d = 0.0
            for p in kept {
                dot += (p.x-x)*(p.u-u)+(p.y-y)*(p.v-v)
                cross += (p.x-x)*(p.v-v)-(p.y-y)*(p.u-u)
                d += (p.x-x)*(p.x-x)+(p.y-y)*(p.y-y)
            }
            let z = dot/max(0.01,d), spin = cross/max(0.01,d)
            path.lost = false
            path.x += (u-z*x+spin*y)/aspect
            path.y += v-z*y-spin*x
            path.angle += spin
            path.zoom += z
            return path
        }
    }
}
