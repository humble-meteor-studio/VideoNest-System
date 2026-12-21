// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import Vision

/// Source-top-down foreground runs, local to the tight object bounds. Store
/// geometry, not source pixels or a model dependency for subsequent exports.
struct ObjectMask79: Codable, Equatable, Sendable {
    let width, height: Int
    let runs: Data
    let pinX, pinY: Double

    // Each run is y, inclusive x0, exclusive x1 (little-endian UInt16).
    func visit(_ body: (Int, Int, Int) -> Void) -> Bool {
        guard (1...1024).contains(width), (1...1024).contains(height),
              (0...1).contains(pinX), (0...1).contains(pinY),
              !runs.isEmpty, runs.count <= 12288, runs.count % 6 == 0 else { return false }
        return runs.withUnsafeBytes { bytes in
            func read(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i+1]) << 8) }
            var last = -1, edge = 0
            for i in stride(from: 0, to: bytes.count, by: 6) {
                let y = read(i), a = read(i+2), b = read(i+4)
                guard y < height, y > last || (y == last && a > edge), a < b, b <= width else { return false }
                body(y,a,b)
                last = y; edge = b
            }
            return true
        }
    }

    var valid: Bool { visit { _,_,_ in } }

    func alpha(in rect: CGRect) throws -> CIImage {
        guard (1...1024).contains(width), (1...1024).contains(height) else { throw NLEPicture.Failure.output }
        var pixels = Data(count: width * height)
        let ok = pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
            visit { y,a,b in
                memset(bytes.baseAddress!.advanced(by: y*width+a),255,b-a)
            }
        }
        guard ok else { throw NLEPicture.Failure.output }
        let matte = CIImage(bitmapData: pixels, bytesPerRow: width,
                            size: CGSize(width:width,height:height), format:.A8, colorSpace:nil)
        let transform = CGAffineTransform(translationX:rect.minX,y:rect.minY)
            .scaledBy(x:rect.width/CGFloat(width), y:rect.height/CGFloat(height))
        return matte.transformed(by:transform).composited(over:CIImage(color:.clear))
    }

    static func detect(_ image: CGImage, pin: CGPoint) throws -> PictureMask.Box? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        try VNImageRequestHandler(cgImage:image).perform([request])
        guard let map = request.results?.first?.instanceMask,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(map,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(map,.readOnly) }
        guard let p = CVPixelBufferGetBaseAddress(map) else { return nil }
        return extract(width: CVPixelBufferGetWidth(map), height: CVPixelBufferGetHeight(map),
                       stride: CVPixelBufferGetBytesPerRow(map), pixels:p.assumingMemoryBound(to:UInt8.self),pin:pin)
    }

    static func extract(width w:Int,height h:Int,stride:Int,pixels:UnsafePointer<UInt8>,pin:CGPoint) -> PictureMask.Box? {
        guard (1...1024).contains(w), (1...1024).contains(h), stride >= w,
              (0...1).contains(pin.x), (0...1).contains(pin.y) else { return nil }
        let x = min(w-1,Int(pin.x*Double(w))), y = min(h-1,Int(pin.y*Double(h)))
        let label = pixels[y*stride+x]
        guard label != 0 else { return nil }
        var spans = [(Int,Int,Int)]()
        var left = w, right = 0, count = 0
        for row in 0..<h {
            let line = pixels.advanced(by: row*stride)
            var k = 0
            while k < w {
                guard line[k] == label else { k += 1; continue }
                let a = k
                while k < w && line[k] == label { k += 1 }
                spans.append((row,a,k))
                guard spans.count <= 2048 else { return nil }
                left = min(left,a); right = max(right,k)
                count += k-a
            }
        }
        guard count >= 24, let top = spans.first?.0, let bottom = spans.last?.0,
              Double(right-left)/Double(w) >= 0.01, Double(bottom+1-top)/Double(h) >= 0.01 else { return nil }
        var data = Data()
        for (row,a,b) in spans {
            for n in [row-top,a-left,b-left] {
                data.append(UInt8(truncatingIfNeeded:n)); data.append(UInt8(n>>8))
            }
        }
        let result = Self(width:right-left,height:bottom+1-top,runs:data,pinX:pin.x,pinY:pin.y)
        return .init(x:Double(left+right)/(2*Double(w)),y:Double(top+bottom+1)/(2*Double(h)),
                     width:Double(right-left)/Double(w),height:Double(bottom+1-top)/Double(h),contour79:result)
    }
}
