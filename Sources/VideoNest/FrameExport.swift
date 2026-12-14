// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum FrameExport {
    private static let context = CIContext()

    static func output() -> AVPlayerItemVideoOutput {
        AVPlayerItemVideoOutput(pixelBufferAttributes: CVPixelBufferAttributes())
    }

    static func image(from output: AVPlayerItemVideoOutput, at time: CMTime) -> CIImage? {
        let sample = output.pixelBufferAndDisplayTime(forItemTime: time)
        return sample.pixelBuffer?.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
    }

    // Native 8-bit video often arrives as opaque BGRX. Rendering from the
    // bitmap reduces resident memory during repeated rotations. Keep other
    // layouts and stream pixel buffers on the usual Core Image path.
    private static func rotationInput(_ image: CIImage) -> CIImage {
        guard let source = image.cgImage, source.bitsPerComponent == 8,
              source.bitsPerPixel == 32, source.byteOrderInfo == .order32Little,
              source.alphaInfo == .noneSkipFirst, source.decode == nil,
              let space = source.colorSpace, space.model == .rgb,
              source.bytesPerRow > 0, source.width <= source.bytesPerRow / 4,
              let data = source.dataProvider?.data,
              CFDataGetLength(data) / source.bytesPerRow >= source.height else { return image }
        // BGRA interprets the otherwise ignored fourth byte as alpha. Only
        // use this path when all source pixels already have opaque padding.
        guard let bytes = CFDataGetBytePtr(data) else { return image }
        for y in 0..<source.height {
            let row = bytes.advanced(by: y * source.bytesPerRow)
            for x in 0..<source.width where row[x * 4 + 3] != 255 { return image }
        }
        let bitmap = CIImage(bitmapData: data as Data, bytesPerRow: source.bytesPerRow,
                             size: image.extent.size, format: .BGRA8, colorSpace: space)
        return bitmap.settingAlphaOne(in: bitmap.extent)
    }

    static func png(_ image: CIImage, orientation: CGAffineTransform) -> Data? {
        let oriented = orientation.isIdentity ? image : rotationInput(image).transformed(by: orientation)
        let bounds = oriented.extent.integral
        let direct = orientation.isIdentity ? image.cgImage : nil
        guard let frame = direct ?? context.createCGImage(oriented, from: bounds) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, frame, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
