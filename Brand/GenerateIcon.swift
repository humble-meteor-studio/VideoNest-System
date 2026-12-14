// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: colorSpace, components: rgb + [alpha])!
}

func gradient(_ from: UInt32, _ to: UInt32) -> CGGradient {
    CGGradient(colorsSpace: colorSpace, colors: [color(from), color(to)] as CFArray, locations: nil)!
}

func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func paintIcon(size: Int) -> CGImage {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    let tile = rounded(CGRect(x: 64, y: 64, width: 896, height: 896), radius: 202)
    context.saveGState()
    context.addPath(tile)
    context.clip()
    context.drawLinearGradient(gradient(0x24386B, 0x10172F), start: CGPoint(x: 320, y: 935),
                               end: CGPoint(x: 720, y: 64), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let glow = CGGradient(colorsSpace: colorSpace,
                          colors: [color(0x55C6FF, alpha: 0.30), color(0x55C6FF, alpha: 0)] as CFArray,
                          locations: nil)!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 764, y: 759), startRadius: 0,
                               endCenter: CGPoint(x: 764, y: 759), endRadius: 465, options: [])
    context.restoreGState()
    context.addPath(tile)
    context.setStrokeColor(color(0x9CC8FF, alpha: 0.32))
    context.setLineWidth(4)
    context.strokePath()

    // Two recessed video frames and a bright foreground with a play symbol.
    for (offset, fill, stroke) in [
        (CGFloat(94), UInt32(0x213B67), UInt32(0x5C91C3)),
        (CGFloat(48), UInt32(0x35558D), UInt32(0x8CB9FA))
    ] {
        let frame = rounded(CGRect(x: 185 + offset, y: 292 + offset, width: 560, height: 364), radius: 78)
        context.addPath(frame)
        context.setFillColor(color(fill))
        context.setStrokeColor(color(stroke))
        context.setLineWidth(12)
        context.drawPath(using: .fillStroke)
    }

    let front = rounded(CGRect(x: 185, y: 292, width: 560, height: 364), radius: 78)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -19), blur: 45, color: color(0x091028, alpha: 0.56))
    context.addPath(front)
    context.setFillColor(color(0x507EEC))
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(front)
    context.clip()
    context.drawLinearGradient(gradient(0x7FE7FF, 0x5577ED), start: CGPoint(x: 238, y: 657),
                               end: CGPoint(x: 659, y: 280), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
    context.addPath(front)
    context.setLineWidth(6)
    context.setStrokeColor(color(0xE2F8FF, alpha: 0.54))
    context.strokePath()

    let play = CGMutablePath()
    play.move(to: CGPoint(x: 409, y: 546))
    play.addQuadCurve(to: CGPoint(x: 435, y: 563), control: CGPoint(x: 409, y: 574))
    play.addLine(to: CGPoint(x: 562, y: 489))
    play.addQuadCurve(to: CGPoint(x: 562, y: 459), control: CGPoint(x: 587, y: 474))
    play.addLine(to: CGPoint(x: 435, y: 385))
    play.addQuadCurve(to: CGPoint(x: 409, y: 402), control: CGPoint(x: 409, y: 372))
    play.closeSubpath()
    context.addPath(play)
    context.setFillColor(color(0x142954))
    context.fillPath()

    return context.makeImage()!
}

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let image = NSBitmapImageRep(cgImage: paintIcon(size: size * scale))
        let data = image.representation(using: .png, properties: [:])!
        try data.write(to: destination.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
