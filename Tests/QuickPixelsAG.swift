// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
precondition(CommandLine.arguments.count == 3, "Expected two snapshot directories")
func image(_ build: String, _ shot: String) throws -> NSBitmapImageRep {
    let path = URL(fileURLWithPath: build, isDirectory: true).appendingPathComponent(shot + ".png")
    return try NSBitmapImageRep(data: Data(contentsOf: path))!
}
for shot in ["Drop", "Watch", "History-Light", "History-Dark", "Home-Quick", "Preset", "Preset-Light", "Preset-Contrast", "Quick-Focus", "Quick-Compact", "Quick-Precision", "Shelf-Dark", "Shelf-Light"] {
    let a = try image(CommandLine.arguments[1], shot), b = try image(CommandLine.arguments[2], shot)
    precondition(a.pixelsWide == b.pixelsWide && a.pixelsHigh == b.pixelsHigh)
    let factor = a.pixelsWide / (shot == "Quick-Focus" ? 1280 : 940)
    guard shot == "Quick-Focus" || shot.hasPrefix("Shelf-") else { continue }
    let area: [CGRect] = shot == "Quick-Focus"
        ? [CGRect(x: 55, y: 170, width: 510, height: 245), CGRect(x: 707, y: 170, width: 510, height: 245)]
        : [CGRect(x: 102, y: 75, width: 380, height: 215)]
    var compared = 0, differences = 0
    var colors = Set<Int>()
    var s = [Int](repeating: 0, count: 8), t = s
    for rect in area {
        for y in Int(rect.minY)*factor..<Int(rect.maxY)*factor {
            for x in Int(rect.minX)*factor..<Int(rect.maxX)*factor {
                a.getPixel(&s, atX: x, y: y)
                b.getPixel(&t, atX: x, y: y)
                compared += 1
                if s != t { differences += 1 }
                colors.insert((s[0] << 16) | (s[1] << 8) | s[2])
            }
        }
    }
    print(shot, compared, "pixels compared,", differences, "different,", colors.count, "distinct colors")
    precondition(colors.count > 25 && differences == 0)
}
print("PASS geometry for all 13 paired snapshots")
