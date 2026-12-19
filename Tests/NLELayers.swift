// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import ImageIO

@main enum Layers {
    static let step = NLETime.scale / 25
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func url(_ file: String) -> URL { root.appendingPathComponent(file) }
    static func scan(_ file: String) async throws -> NLESource { try await NLEImport.scan(url(file)) }
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() async {
        do {
            if CommandLine.arguments[1] == "reference" { try await reference() }
            else { try await run(Int(CommandLine.arguments[1])!, CommandLine.arguments[2] == "proxy") }
        } catch { print("FAIL", error); exit(1) }
    }

    static func clip(_ source: NLESource, _ n: Int64, start: Int64 = 0, offset: Int64 = 0,
                     scale: Double = 1, x: Double = 0, opacity: Double = 1) -> NLEClip {
        NLEClip(sourceID: source.id, start: start*step, sourceIn: offset*step, sourceOut: (offset+n)*step,
                opacity: opacity, scale: scale, x: x)
    }

    static func sample(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.itur_709)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return [Int(p[0]), Int(p[1]), Int(p[2])]
    }

    static func reference() async throws {
        let blue = try await scan("blue.mov"), hdr = try await scan("portrait.mp4")
        let overlay = try await scan("overlay.png"), music = try await scan("music.wav")
        try check(overlay.isStill == true && overlay.presentationTimes == [0] &&
                  overlay.duration == NLETime.scale * 86_400 && music.audioOnly == true &&
                  music.presentationTimes.isEmpty, "media types")
        let clips = [clip(blue, 25), clip(blue, 25, start: 25, offset: 25)]
        let seq = NLESequence(name: "HDR", settings: .init(width: 640, height: 360), tracks: [
            .init(name: "V1", kind: .video, clips: clips),
            .init(name: "V2", kind: .video, clips: [clip(hdr, 25, start: 25)]),
            .init(name: "V3", kind: .video, clips: [clip(overlay, 20, start: 25, scale: 0.5, x: 120, opacity: 0.5)]),
            .init(name: "A1", kind: .audio, clips: [clip(blue, 50)]),
            .init(name: "A2", kind: .audio, clips: [clip(music, 50)])
        ])
        var reordered = seq
        reordered.id = UUID()
        reordered.name = "Reordered"
        reordered.tracks.swapAt(1,2)
        for i in reordered.tracks.indices {
            reordered.tracks[i].id = UUID()
            for j in reordered.tracks[i].clips.indices { reordered.tracks[i].clips[j].id = UUID() }
        }
        let project = NLEProject(sources: [blue,hdr,overlay,music], sequences: [seq, reordered], activeSequenceID: seq.id)
        let store = NLEDocumentStore(directory: root)
        let data = try NLEDocument.encode(.init(id: UUID(), project: project), previous: nil)
        try data.write(to: url("two.vnedit"))
        let reopened = try store.open(url("two.vnedit")).project
        try check(reopened == project, "reopen")
        let warning = await NLEImport.warning(for: reopened, sequenceID: seq.id)
        try check(warning?.contains("HDR") == true, "missing HDR warning")
        print("PASS still/audio scan, two sequences, HDR warning:", warning!)
        let picture = try NLEPicture(reopened, sequenceID: seq.id)
        let tick = 25 * step
        let image = try await picture.frame(at: tick)
        let last = try await picture.frame(at: 45 * step)
        try check(image.width == 640 && image.height == 360, "dimensions")
        let coords = [(40,170),(480,180),(245,40),(245,300),(335,150)]
        func values(_ image: CGImage) -> [[Int]] { coords.map { sample(image,$0.0,$0.1) } }
        let colors = values(image)
        print("RGB Rec.709: blue, red over blue, PQ top and bottom, red over PQ", colors)
        try check(colors[0][2] > 220 && colors[0][0] < 30, "blue")
        try check((100...170).contains(colors[1][0]) && (190...245).contains(colors[1][2]),
                  "50% alpha x 50% clip opacity")
        try check(colors[2][0] > colors[3][0] + 45 && abs(colors[3][0] - colors[3][2]) < 8,
                  "HDR portrait rotation and contrast")
        try check(sample(last,480,180) == colors[0], "half-open overlay range")
        let above = try await NLEPicture(reopened, sequenceID: reordered.id).frame(at: tick)
        let gray = sample(above,335,150)
        try check(abs(gray[0]-gray[1]) < 8 && colors[4] != gray, "reordered layers")
        var hidden = reopened
        hidden.sequences[0].tracks[2].hidden = true
        let clean = try await NLEPicture(hidden, sequenceID: seq.id).frame(at: tick)
        try check(sample(clean,480,180) == colors[0], "hidden overlay")
        try await picture.still(at: tick, to: url("frame.png"))
        let png = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url("frame.png") as CFURL, nil)!, 0, nil)!
        func delta(_ img: CGImage) -> Int {
            zip(values(img).flatMap { $0 }, colors.flatMap { $0 }).map { abs($0 - $1) }.max()!
        }
        try check(delta(png) <= 2, "still vs preview")
        let job = try NLEExportJob(project: reopened, sequenceID: seq.id, to: url("output.mov"), range: tick..<seq.duration)
        try await job.start()
        _ = try await job.wait()
        let movie = try await scan("output.mov")
        let checkSeq = NLESequence(name: "Readback", settings: seq.settings, tracks: [
            .init(name: "V1", kind: .video, clips: [clip(movie,25)])])
        let first = try await NLEPicture(.init(sources: [movie], sequences: [checkSeq]), sequenceID: checkSeq.id).frame(at: 0)
        print("Movie RGB", values(first), "max still delta", delta(png), "max movie delta", delta(first))
        try check(movie.presentationTimes.count == 25 && delta(first) <= 6, "export from second clip")
        print("PASS orientation, visibility, reorder, alpha, preview, PNG and second-clip export")
    }

    @MainActor static func run(_ width: Int, _ proxy: Bool) async throws {
        let height = width * 9 / 16
        let movie = try await scan("\(width).mov")
        let source = try await NLEVariants.attaching(url("\(width)-proxy.mov"), to: movie, kind: .proxy)
        let overlay = try await scan("overlay.png"), music = try await scan("music.wav")
        let seq = NLESequence(name: "Layers", settings: .init(width: width, height: height), tracks: [
            .init(name: "V1", kind: .video, clips: [clip(source, 64)]),
            .init(name: "V2", kind: .video, clips: [clip(source, 64, offset: 8, scale: 0.5)]),
            .init(name: "V3", kind: .video, clips: [clip(overlay, 64, scale: 0.2, x: Double(width)*0.3)]),
            .init(name: "A1", kind: .audio, clips: [clip(source, 64)]),
            .init(name: "A2", kind: .audio, clips: [clip(music, 64)])
        ])
        let project = NLEProject(sources: [source,overlay,music], sequences: [seq])
        var proxies = [UUID:NLESource]()
        if proxy { proxies[source.id] = try await NLEImport.proxy(for: source) }
        let picture = try NLEPicture(project, sequenceID: seq.id, proxies: proxies)
        var seeks = [Double]()
        for i in [0,42,1,63,16,50,5] {
            let start = ProcessInfo.processInfo.systemUptime
            let image = try await picture.frame(at: Int64(i)*step)
            seeks.append((ProcessInfo.processInfo.systemUptime - start)*1000)
            func id(_ x: Int, _ y: Int, _ w: Int) -> Int {
                var value = 0
                for j in 0..<8 where sample(image, x + w*(2*j+1)/16, y)[0] > 128 { value |= 1 << j }
                return value
            }
            try check(id(0, height/16, width) == i+1 && id(width/4, height*9/32, width/2) == i+9, "ID mismatch \(i)")
        }
        let player = NLEPlayback()
        player.muted = true
        var delivered = [Int64](), errors = [Double]()
        var start = 0.0
        player.didDeliver = { tick, clock in
            if delivered.isEmpty { start = ProcessInfo.processInfo.systemUptime }
            delivered.append(tick)
            errors.append(1000 * Double(abs(clock-tick)) / Double(NLETime.scale))
        }
        player.load(project, sequenceID: seq.id, at: 0, proxies: proxies)
        try check(player.activeProxyIDs == Set(proxies.keys), "proxy state")
        player.play()
        let limit = ProcessInfo.processInfo.systemUptime + 25
        while player.playing && ProcessInfo.processInfo.systemUptime < limit { try await Task.sleep(for: .milliseconds(5)) }
        let duration = ProcessInfo.processInfo.systemUptime - start
        let through = player.audioThrough
        let issue = player.error
        player.shutdown()
        try check(issue == nil && !delivered.isEmpty && through == seq.duration, issue ?? "audio incomplete")
        try check(zip(delivered, delivered.dropFirst()).allSatisfy(<), "backwards")
        var usage = rusage()
        try check(getrusage(RUSAGE_SELF, &usage) == 0, "RSS")
        func median(_ values: [Double]) -> Double { values.sorted()[values.count/2] }
        print("PASS 14 frame IDs; width=\(width) proxy=\(proxy) delivered=\(delivered.count)/64 drops=\(64-delivered.count)",
              String(format:"fps=%.2f seek_p50_ms=%.2f seek_max_ms=%.2f maxRSS_MiB=%.2f clock_p50_ms=%.2f clock_max_ms=%.2f",
                     Double(delivered.count)/duration, median(seeks), seeks.max()!, Double(usage.ru_maxrss)/1048576,
                     median(errors), errors.max()!))
    }
}
