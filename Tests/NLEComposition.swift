// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import ImageIO

@main enum Composition {
    static let step = NLETime.scale / 25
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func url(_ file: String) -> URL { root.appendingPathComponent(file) }
    static func scan(_ file: String) async throws -> NLESource { try await NLEImport.scan(url(file)) }
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func clip(_ source: NLESource, _ n: Int64, start: Int64 = 0,
                     transform: NLETransform? = nil) -> NLEClip {
        var c = NLEClip(sourceID: source.id, start: start*step, sourceIn: 0, sourceOut: n*step)
        c.transform = transform
        return c
    }

    static func rgb(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.itur_709)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return [Int(p[0]),Int(p[1]),Int(p[2])]
    }

    static func colors(_ frame: CGImage) -> [[Int]] {
        [(30,40),(200,40),(30,185),(200,185),(255,40),(455,185),(360,55)].map { rgb(frame,$0,$1) }
    }
    static func delta(_ a: [[Int]], _ b: [[Int]]) -> Int {
        zip(a.flatMap { $0 }, b.flatMap { $0 }).map { abs($0 - $1) }.max()!
    }

    static func run() async throws {
        let portrait = try await scan("portrait.mov"), landscape = try await scan("landscape.mov")
        let overlay = try await scan("overlay.png")
        var left = clip(portrait, 20, transform: .init(rotation: 90, fill: true, panel: "left"))
        left.frozenAt = 10*step
        let right = clip(landscape, 20, transform: .init(rotation: 90, flipX: true, left: 0.5,
                                                         fill: true, widthScale: 1.5, panel: "right"))
        var pip = clip(overlay, 10, start: 4)
        pip.scale = 0.25
        pip.opacity = 0.5
        pip.x = 120
        pip.y = -65
        let seq = NLESequence(name: "Split", settings: .init(width: 480, height: 240), tracks: [
            .init(name: "V1", kind: .video, clips: [left]), .init(name: "V2", kind: .video, clips: [right]),
            .init(name: "V3", kind: .video, clips: [pip])
        ])
        var square = NLESequence(name: "Square", settings: .init(width: 256, height: 256), tracks: [
            .init(name: "V1", kind: .video, clips: [clip(landscape, 25, transform: .init(
                flipY: true, widthScale: 0.75, heightScale: 0.5))])
        ])
        square.settings.background = .init(red: 1, blue: 1)
        let project = NLEProject(sources: [landscape, portrait, overlay], sequences: [seq,square])
        let store = NLEDocumentStore(directory: root)
        let data = try NLEDocument.encode(.init(id: UUID(), project: project), previous: nil)
        try data.write(to: url("split.vnedit"))
        let reopened = try store.open(url("split.vnedit")).project
        try check(reopened == project, "persist dimensions, transforms, background and frozen tick")
        let render = try NLEPicture(reopened, sequenceID: seq.id)
        let large = try await render.layer(at: 0, clipID: right.id)
        let box = try await render.extent(at: 0, clipID: right.id)
        try check(large.extent == box && abs(box.minX - 180) < 0.1 && abs(box.maxX - 540) < 0.1 &&
                  box.minY < 0 && box.maxY > 240 && large.image.width == 360, "unclipped right panel")
        let sticker = try await render.layer(at: 4*step, clipID: pip.id)
        try check(abs(sticker.extent.midX - 360) < 0.01 && abs(sticker.extent.midY - 185) < 0.01 &&
                  sticker.image.height == 60, "unclipped overlay")
        let pixel = sticker.image.cropping(to: CGRect(x: 24, y: 30, width: 1, height: 1))!
        let alpha = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                              space: nil, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue))!
        alpha.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        try check((62...66).contains(Int(alpha.data!.load(as: UInt8.self))), "unclipped alpha")
        print("PASS unclipped layer, sequence coordinates and alpha")
        let export = url("output.mov")
        try await NLEWriter.write(reopened, sequenceID: seq.id, to: export)
        let output = try await scan("output.mov")
        let originalSize = try await AVURLAsset(url: export).loadTracks(withMediaType: .video).first!.load(.naturalSize)
        try check(originalSize == CGSize(width: 480,height: 240) && output.presentationTimes.count == 20,
                  "export size or duration")
        let readback = NLESequence(name: "Readback", settings: seq.settings, tracks: [
            .init(name: "V1", kind: .video, clips: [clip(output,20)])])
        let movie = try NLEPicture(.init(sources: [output], sequences: [readback]), sequenceID: readback.id)
        var largest = 0
        for index: Int64 in [0,3,4,8,13,14,19] {
            let frame = try await render.frame(at: index*step)
            let preview = colors(frame)
            let result = colors(try await movie.frame(at: index*step))
            largest = max(largest, delta(preview,result))
            print("index",index,"preview",preview,"delta",delta(preview,result))
            try check(preview[0][0] > 230 && preview[0][1] > 230 && preview[0][2] < 30,
                      "frozen yellow panel")
            try check(preview[1][1] > 230 && preview[1][2] < 45 && preview[2][2] > 225 &&
                      preview[3].min()! > 225, "orientation or panel bleed")
            try check(preview[4][2] > 225 && preview[4][0] < 40 && preview[5].min()! > 225,
                      "mirror, fill and crop")
            if (4..<14).contains(index) {
                try check((110...160).contains(preview[6][0]) && (190...245).contains(preview[6][2]),
                          "PNG alpha and clip opacity")
            } else { try check(preview[6] == preview[4], "overlay boundaries") }
        }
        try check(largest <= 8, "movie vs preview")
        try await render.still(at: 4*step, to: url("still.png"))
        let png = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url("still.png") as CFURL, nil)!, 0, nil)!
        try check(delta(colors(png), colors(try await render.frame(at: 4*step))) <= 1, "PNG vs preview")
        print("PASS rotated clip, split, fill, per-panel crop, frozen frame, PiP and transparent PNG, maximum export delta",largest)

        func frame(_ sequence: NLESequence) async throws -> CGImage {
            try await NLEPicture(.init(sources: [landscape], sequences: [sequence]), sequenceID: sequence.id).frame(at: 0)
        }
        func checkExport(_ sequence: NLESequence, _ expected: CGImage, _ filename: String) async throws {
            let project = NLEProject(sources: [landscape], sequences: [sequence])
            try await NLEWriter.write(project, sequenceID: sequence.id, to: url(filename))
            let out = try await scan(filename)
            let asset = AVURLAsset(url: out.url)
            let size = try await asset.loadTracks(withMediaType: .video).first!.load(.naturalSize)
            try check(size == CGSize(width: expected.width, height: expected.height), "dimensions: " + filename)
            let result = NLESequence(name: filename, settings: .init(width: expected.width, height: expected.height),
                                     tracks: [.init(name: "V1", kind: .video, clips: [clip(out,25)])])
            let image = try await NLEPicture(.init(sources: [out], sequences: [result]), sequenceID: result.id).frame(at: 0)
            let points = [(24,20),(80,20),(100,110),(160,155),(80,expected.height-32)]
            func samples(_ frame: CGImage) -> [[Int]] { points.map { rgb(frame,$0,$1) } }
            let difference = delta(samples(expected), samples(image))
            print("Readback", filename, size, "RGB delta", difference)
            try check(difference <= 8, "readback: " + filename)
        }
        let matte = try await frame(square)
        try check(rgb(matte,80,20) == [255,0,255] && rgb(matte,12,120) == [255,0,255] &&
                  rgb(matte,80,110)[2] > 220 && rgb(matte,80,150)[0] > 220,
                  "fit, vertical mirror, background and independent dimensions")
        square.settings.background?.blur = true
        let blur = try await frame(square)
        let seam = rgb(blur,128,20)
        print("Blur seam",seam)
        try check(seam[0] > 70 && seam[1] > 70 && seam[2] > 200 && rgb(blur,80,20)[0] < 80, "blur")
        try await checkExport(square, blur, "blur.mov")
        square.settings.background?.blur = false
        square.settings.width = 240
        square.settings.height = 480
        square.tracks[0].clips[0].transform = .init(rotation: 45, right: 0.1, top: 0.05, bottom: 0.05)
        let tall = try await frame(square)
        try check(tall.width == 240 && tall.height == 480 && rgb(tall,10,10) == [255,0,255] &&
                  rgb(tall,120,240) != [255,0,255], "45 degrees, portrait area")
        try await checkExport(square, tall, "tall.mov")
        print("PASS project reopen, solid and blurred backgrounds, square and portrait canvas, free rotation")
    }
}
