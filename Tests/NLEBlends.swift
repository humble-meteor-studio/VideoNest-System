// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@main enum Blends {
    static let step = NLETime.scale / 25
    static let settings = NLESettings(width: 320, height: 180)
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func url(_ file: String) -> URL { root.appendingPathComponent(file) }
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func rgb(_ image: CGImage, _ x: Int, _ y: Int = 90) -> [Int] {
        let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.itur_709)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return [Int(p[0]),Int(p[1]),Int(p[2])]
    }

    static func renderer(_ source: NLESource) throws -> NLEPicture {
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let sequence = NLESequence(name: "Readback", settings: settings, tracks: [
            .init(name: "V1", kind: .video, clips: [clip])])
        return try NLEPicture(.init(sources: [source], sequences: [sequence]), sequenceID: sequence.id)
    }

    static func run() async throws {
        let a = try await NLEImport.scan(url("outgoing.mov")), b = try await NLEImport.scan(url("incoming.mov"))
        let out = NLEClip(sourceID: a.id, start: 0, sourceIn: 0, sourceOut: step*10, duration: step*5)
        var incoming = NLEClip(sourceID: b.id, start: step*5, sourceIn: 0, sourceOut: step*12)
        let oldKinds: Set<NLETransition.Kind> = [.dissolve, .black, .white, .dip, .slide, .push, .wipe, .blur]
        for kind in NLETransition.Kind.allCases {
            try check(kind.requiresV6 != oldKinds.contains(kind), "transition document compatibility")
            incoming.transition = .init(kind: kind, duration: step*4, color: "#FF0000")
            let seq = NLESequence(name: kind.rawValue, settings: settings, tracks: [
                .init(name: "V1", kind: .video, clips: [incoming,out])])
            let project = NLEProject(sources: [a,b], sequences: [seq])
            let renderer = try NLEPicture(project, sequenceID: seq.id)
            let before = try await renderer.frame(at: step*4)
            let first = try await renderer.frame(at: step*5)
            let middle = try await renderer.frame(at: step*7)
            let after = try await renderer.frame(at: step*9)
            let trial = try await renderer.motionPreview(at: step*7)
            try check(trial.width == 320 && trial.height == 180, "draft aspect")
            for x in [30,110,210,270] {
                try check(rgb(trial,x) == rgb(middle,x), "draft differs from renderer")
            }
            try check(rgb(before,80).max()! < 10 && rgb(first,80)[0] > 230 &&
                      rgb(first,80)[1] < 80 && rgb(after,80)[2] > 230, "handle timing")
            let l = rgb(middle,80), r = rgb(middle,240), boundary = rgb(middle,164)
            print(kind.rawValue, l, boundary, r)
            switch kind {
            case .irisClose:
                try check(rgb(middle,30)[2] > 220 && l[1] > 220 && r[0] > 220, "reverse iris")
            case .blinds:
                try check(rgb(middle,20)[2] > 220 && l[1] > 220 && r[0] > 220, "alternating strips")
            case .curtain:
                try check(boundary[2] > 220 && rgb(middle,32)[1] > 220 && rgb(middle,288)[0] > 220, "center reveal")
            case .pushDown:
                try check(rgb(middle,80,40)[2] > 220 && rgb(middle,80,140)[1] > 220, "push down")
            case .whipPan:
                try check(l[0] > 220 && r[2] > 220 && boundary[2] > 60 && boundary[0] > 60, "moving edge")
            case .spinFade:
                try check(l[1] > 130 && l[2] > 130 && r[0] > 130, "spin dissolve")
            case .iris:
                try check(rgb(middle,30)[1] > 220 && l[2] > 220 && r[2] > 220 &&
                          rgb(middle,240,20)[0] > 220, "round iris mask")
            case .softSweep:
                try check(l[2] > 220 && r[0] > 220 && boundary[2] > 110 && boundary[0] > 110,
                          "feathered sweep")
            case .diagonal:
                try check(rgb(middle,180,18)[2] > 220 && rgb(middle,180,162)[0] > 220 &&
                          l[2] > 220 && r[0] > 220, "diagonal mask orientation")
            case .splitOpen:
                try check(rgb(middle,32)[1] > 220 && rgb(middle,124)[2] > 220 &&
                          rgb(middle,204)[2] > 220 && rgb(middle,286)[0] > 220, "split reveals center")
            case .pushUp:
                try check(rgb(middle,80,40)[1] > 220 && rgb(middle,80,140)[2] > 220, "push up")
            case .zoomDissolve:
                try check(l[2] > 140 && r[0] > 140 && boundary[0] < 80 &&
                          boundary[1] > 220 && boundary[2] > 140, "anchored zoom")
            case .dissolve, .blur:
                try check(l[1] > 140 && l[2] > 140 && l[0] < 110, "2x motion and dissolve")
                try check(kind == .blur ? boundary[0] < r[0]-10 : abs(boundary[0]-r[0]) < 4, "blur")
            case .black: try check(l.max()! < 4 && r.max()! < 4, "black")
            case .white: try check(l.min()! > 250 && r.min()! > 250, "white")
            case .dip: try check(l[0] > 240 && r[1] < 10 && l[2] < 10, "dip")
            case .wipe: try check(l[1] < 70 && l[2] > 220 && r[0] > 220, "wipe")
            case .slide: try check(l[1] > 220 && l[2] > 220 && r[0] > 220, "slide")
            case .push: try check(l[1] > 220 && l[2] > 220 && r[0] < 90 && r[1] > 220, "push")
            }
            let target = url(kind.rawValue + ".mov")
            let job = try NLEExportJob(project: project, sequenceID: seq.id, to: target, range: step*7..<step*10)
            try check(Set(await job.sources.map(\.id)) == [a.id,b.id], "unreserved outgoing media")
            try await job.start()
            _ = try await job.wait()
            let movie = try await NLEImport.scan(target)
            let restored = try await Self.renderer(movie).frame(at: 0)
            for x in [48,212] {
                try check(zip(rgb(restored,x,56),rgb(middle,x,56)).allSatisfy { abs($0 - $1) <= 8 },
                          "readback \(kind) x=\(x)")
            }
        }
        var previous = out, next = incoming
        previous.transform = NLETransform(fill: true, panel: "right")
        next.transform = previous.transform
        for kind in NLETransition.Kind.allCases where kind.requiresV6 {
            next.transition = .init(kind: kind, duration: step*4)
            let right = NLESequence(name: "Half", settings: NLESettings(width: 1024, height: 576), tracks: [
                .init(name: "V1", kind: .video, clips: [previous,next])])
            let renderer = try NLEPicture(.init(sources: [a,b], sequences: [right]), sequenceID: right.id)
            let preview = try await renderer.motionPreview(at: step*7)
            try check(preview.width == 512 && preview.height == 288 &&
                      rgb(preview,248,128).max()! < 4 && rgb(preview,345,128).max()! > 110,
                      "downsampled split panel \(kind)")
        }
        print("PASS \(NLETransition.Kind.allCases.count) transitions, continuation at 2x, export from midpoint and original reservation")
        var short = out
        short.sourceIn = step*15
        short.sourceOut = step*25
        let bad = NLESequence(name: "Invalid", settings: settings, tracks: [
            .init(name: "V1", kind: .video, clips: [short,incoming])])
        do {
            try NLEProject(sources: [a,b], sequences: [bad]).validate()
            throw Failure(message: "missing tail accepted")
        } catch NLETransition.Issue.shortSource { print("PASS refused insufficient handle") }
        try await textAndMotion(b)
        try await stillMotion(b)
    }

    static func stillMotion(_ source: NLESource) async throws {
        let photo = url("photo.png")
        try await renderer(source).still(at: 0, to: photo)
        let still = try await NLEImport.scan(photo)
        try check(still.isStill == true, "expected a real still source")
        var clip = NLEClip(sourceID: still.id, start: 0, sourceIn: step*4, sourceOut: step*25)
        let prior = NLEKeyframe(property: .x, source: 0, value: -80)
        let retained = NLEKeyframe(property: .opacity, source: step*8, value: 1)
        clip.keyframes = [prior, retained, .init(property: .scale, source: step*12, value: 2)]
        let seq = NLESequence(name: "Photo", settings: settings, tracks: [
            .init(name: "V1", kind: .video, clips: [clip])])
        let original = NLEProject(sources: [still], sequences: [seq])
        var project = original
        var motion = StillMotion(preset: .left, panelWidth: 320)
        motion.start.x = -32
        motion.end.x = 32
        let changed = try motion.applying(to: clip, step: step)
        try check(changed.keyframes?.count == 8 && changed.keyframes?.contains(prior) == true &&
                  changed.keyframes?.contains(retained) == true, "keep hidden and non-motion keys")
        try check(changed.animated(at: 0).x == -32 && changed.animated(at: step*5).x == -22 &&
                  changed.animated(at: step*10).x == 0 && changed.animated(at: step*20).x == 32, "smooth pan")
        try check(StillMotion(reading: changed, step: step) == motion, "read the same edit")
        for preset in StillMotion.Preset.allCases {
            var reverse = clip
            reverse.reverse = true
            let draft = StillMotion(preset: preset, panelWidth: 320)
            let result = try draft.applying(to: reverse, step: step)
            try check(StillMotion(reading: result, step: step) == draft, "reversed source preset")
        }
        var fractional = clip
        fractional.start = step / 2
        fractional.duration = 2 * step
        let aligned = try motion.applying(to: fractional, step: step)
        try check(aligned.animated(at: step).x == -32 && aligned.animated(at: 2 * step).x == 32,
                  "first and last visible sample of a subframe edit")
        var invalid = motion
        invalid.start.zoom = .infinity
        do {
            _ = try invalid.applying(to: clip, step: step)
            throw Failure(message: "unbounded motion")
        } catch StillMotion.Issue.bounds {}
        var short = clip
        short.duration = step
        do {
            _ = try motion.applying(to: short, step: step)
            throw Failure(message: "one-frame motion")
        } catch StillMotion.Issue.short {}
        project.sequences[0].tracks[0].clips[0] = changed
        var history = try NLEHistory(project: original)
        try history.replace(project)
        history.undo()
        try check(history.project == original && !history.canUndo, "one undo restores transform")
        history.redo()
        try check(history.project == project, "redo")
        let reopened = try JSONDecoder().decode(NLEProject.self, from: JSONEncoder().encode(project))
        let preview = try NLEPicture(reopened, sequenceID: seq.id)
        let target = url("pan.mov")
        try await NLEWriter.write(reopened, sequenceID: seq.id, to: target)
        let decoded = try renderer(try await NLEImport.scan(target))
        for (frame, expectedX) in [(0,128.0), (10,160.0), (20,192.0)] {
            let time = Int64(frame) * step
            let bounds = try await preview.extent(at: time, clipID: changed.id)
            try check(abs(bounds.midX - expectedX) < 0.01 && abs(bounds.width - 384) < 0.01, "still framing")
            let draft = try await preview.motionPreview(at: time)
            let movie = try await decoded.frame(at: time)
            for x in [144,176] {
                try check((rgb(draft,x)[1] > 128) == (Double(x) > expectedX), "still content")
                try check(zip(rgb(draft,x),rgb(movie,x)).allSatisfy { abs($0 - $1) <= 8 }, "pan movie")
            }
        }
        print("PASS Ken Burns presets, key preservation, single undo, photo preview and movie readback")
    }

    static func area(_ frame: CGImage) -> (Int, Int) {
        let data = frame.dataProvider!.data!
        let bytes = CFDataGetBytePtr(data)!
        var count = 0, ysum = 0
        for y in 0..<frame.height {
            for x in 0..<frame.width where bytes[y * frame.bytesPerRow + x*4 + 1] > 120 {
                count += 1
                ysum += y
            }
        }
        return (count, ysum / max(1,count))
    }

    static func textAndMotion(_ b: NLESource) async throws {
        var clip = NLEClip(sourceID: b.id, start: 0, sourceIn: 0, sourceOut: step*25, scale: 0.5)
        clip.keyframes = [.init(property: .x, source: 0, value: -40),
                          .init(property: .x, source: step*20, value: 40)]
        var seq = NLESequence(name: "Motion", settings: settings, tracks: [.init(name:"V1",kind:.video,clips:[clip])])
        let motion = try NLEPicture(.init(sources:[b],sequences:[seq]), sequenceID: seq.id)
        for (frame,x) in [(0,120), (10,160), (20,200)] {
            let bounds = try await motion.extent(at: Int64(frame)*step, clipID: clip.id)
            try check(abs(bounds.midX - Double(x)) < 0.01, "animated clip position")
        }
        seq.tracks[0].clips[0].opacity = 0
        for animation in ["none", "fade", "rise", "roll"] {
            let style = NLETitle(font: "Helvetica-Bold", size: 20, x: -12, y: 4, align: "right",
                                 color: "#FFFFFF", background: "#660000", backgroundOpacity: 0.6,
                                 shadow: true, stroke: 1, animation: animation)
            seq.marks = [.init(anchor: .sequence, start: step*2, end: step*22, text: "Å, Ä och Ö\nÖppet hav",
                               isTitle: true, title: style)]
            let project = NLEProject(sources: [b], sequences: [seq])
            let output = try NLEPicture(project, sequenceID: seq.id)
            let start = area(try await output.frame(at: step*2))
            let middle = area(try await output.frame(at: step*12))
            let end = area(try await output.frame(at: step*22))
            try check(start.0 == (animation == "none" ? middle.0 : 0) && middle.0 > 150 && end.0 == 0,
                      "animated text boundaries")
            if animation == "roll" {
                let prior = area(try await output.frame(at: step*9))
                try check(prior.1 > middle.1 + 20, "roll direction")
            }
            if animation == "fade" {
                let target = url("text.mov")
                try await NLEWriter.write(project, sequenceID: seq.id, to: target)
                let movie = try await NLEImport.scan(target)
                let decoded = try renderer(movie)
                let visible = area(try await decoded.frame(at: step*12))
                let blank = area(try await decoded.frame(at: step*22))
                try check(visible.0 > 150 && blank.0 == 0, "title readback")
            }
        }
        print("PASS animated framing, styled multiline Swedish, fade/rise/roll, export and end cuts")
    }
}
