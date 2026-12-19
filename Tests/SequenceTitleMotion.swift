// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import ImageIO

@main enum SequenceTitleMotion {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws { if !ok { throw Failure(message: why) } }
    static let step = NLETime.scale / 25

    static func stage(_ source: NLESource, _ marks: [NLEMark]) -> NLEProject {
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: 12 * step)
        let seq = NLESequence(name: "Title", settings: .init(width: 320, height: 180),
                              tracks: [.init(name: "V1", kind: .video, clips: [clip])], marks: marks)
        return NLEProject(sources: [source], sequences: [seq])
    }

    struct Box {
        var x = 0, y = 0, width = 0, height = 0, peak = 0
        init(_ image: CGImage) {
            var pixels = [UInt8](repeating: 0, count: 320 * 180)
            pixels.withUnsafeMutableBytes { base in
                let c = CGContext(data: base.baseAddress, width: 320, height: 180, bitsPerComponent: 8,
                                  bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
                c.draw(image, in: CGRect(x: 0, y: 0, width: 320, height: 180))
            }
            var left = 320, right = -1, top = 180, bottom = -1
            for i in pixels.indices where pixels[i] > 28 {
                left = min(left, i % 320); right = max(right, i % 320)
                top = min(top, i / 320); bottom = max(bottom, i / 320)
            }
            guard left <= right else { return }
            peak = Int(pixels.max()!)
            width = right - left + 1; height = bottom - top + 1
            x = (right + left + 1) / 2; y = (top + bottom + 1) / 2
        }
    }

    static func main() async throws {
        let root = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        guard root.lastPathComponent.hasPrefix("vn-title-motion.") else { exit(2) }
        let doc = root.appendingPathComponent("Test.vnedit")
        let store = NLEDocumentStore(directory: root)
        if CommandLine.arguments.last == "seed" {
            let url = root.appendingPathComponent("Black.png")
            let bitmap = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 320,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            bitmap.setFillColor(gray: 0, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(output, bitmap.makeImage()!, nil)
            try check(CGImageDestinationFinalize(output), "fixture")
            let source = try await NLEImport.scan(url)
            let legacy = NLETitle(size: 16, background: "#FFFFFF", backgroundOpacity: 1)
            let old = try JSONEncoder().encode(legacy)
            try check(!String(decoding: old, as: UTF8.self).contains("keys"), "legacy encoding")
            var title = try JSONDecoder().decode(NLETitle.self, from: old)
            try check(title.valid && title.sample(.opacity, at: 1).value == 1 && title.sample(.scale, at: 0).value == 1, "legacy defaults")
            var cue = NLEMark(anchor: .sequence, start: 2 * step, end: 11 * step, text: "Å", isTitle: true, title: title)
            let before = stage(source, [cue])
            for i in 0...1 {
                let t = Int64(i) * 8 * step
                title.set(.init(channel: .position, tick: t, value: i == 0 ? -70 : 70, y: i == 0 ? -32 : 32), explicit: true)
                title.set(.init(channel: .scale, tick: t, value: i == 0 ? 1 : 2), explicit: true)
                title.set(.init(channel: .opacity, tick: t, value: i == 0 ? 1 : 0.25), explicit: true)
            }
            var test = title
            try check(test.move(.position, from: 0, to: step) && !test.move(.position, from: step, to: 8 * step), "move or collision")
            var extra = test.sample(.position, at: step)
            extra.tick = 2 * step; extra.smooth = true
            test.set(extra, explicit: true)
            try check(test.sample(.position, at: 3 * step).value < -50, "smooth key")
            test.remove(.position, at: 2 * step)
            try check(test.keys?.count == 6, "copy and delete")
            test.keys?.append(extra); test.keys?.append(extra)
            try check(!test.valid && !test.set(.init(channel: .scale, tick: 0, value: .infinity)), "invalid keys")
            cue.title = title
            let after = stage(source, [cue])
            var history = try NLEHistory(project: before)
            try history.replace(after)
            history.undo(); try check(history.project == before, "undo")
            history.redo(); try check(history.project == after, "redo")
            try store.save(history.project, to: doc)
            print("PASS legacy title, explicit keys, smooth interpolation, collision, copy, delete, undo and redo")
            return
        }
        let project = try store.open(doc).project
        let seq = project.sequences[0]
        try check(seq.marks.first?.title?.keys?.count == 6, "lost keys on reopen")
        let movie = root.appendingPathComponent("Movie.mov")
        try await NLEWriter.write(project, sequenceID: seq.id, to: movie)
        let file = stage(try await NLEImport.scan(movie), [])
        let preview = try NLEPicture(project, sequenceID: seq.id)
        let exported = try NLEPicture(file, sequenceID: file.sequences[0].id)
        var boxes: [Box] = []
        for n in [1, 2, 6, 10, 11] {
            let t = Int64(n) * step
            let a = Box(try await preview.frame(at: t))
            let b = Box(try await exported.frame(at: t))
            print(n, a, b)
            try check(abs(a.x-b.x) <= 2 && abs(a.y-b.y) <= 2 && abs(a.width-b.width) <= 4 &&
                      abs(a.height-b.height) <= 4 && abs(a.peak-b.peak) < 20, "movie differs from preview")
            if n == 1 || n == 11 { try check(a.width == 0 && b.width == 0, "title escaped cue") }
            else {
                try check(abs(a.x - (90 + boxes.count * 70)) <= 2 && abs(a.y - (58 + boxes.count * 32)) <= 2, "position")
                boxes.append(a)
            }
        }
        try check(boxes[0].width < boxes[1].width && boxes[1].width < boxes[2].width &&
                  boxes[0].peak > boxes[1].peak && boxes[1].peak > boxes[2].peak, "scale or opacity")
        print("PASS fresh-process readback and decoded MOV at five ticks, including both cue boundaries")
    }
}
