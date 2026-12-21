// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum Creative78 {
    struct Issue: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let input = try await NLEImport.scan(cwd.appending(path: "charts.mov"))
        let settings = NLESettings(width: 640, height: 360)
        let step = settings.frameDuration!
        let clip = NLEClip(sourceID: input.id, start: 0, sourceIn: 0, sourceOut: input.duration)
        let seq = NLESequence(name: "Graphics", settings: settings, tracks: [.init(name: "V1", kind: .video, clips: [clip])])
        let original = NLEProject(sources: [input], sequences: [seq])
        try check(!original.needsV10, "ordinary project changed")
        let dry = try NLEPicture(original, sequenceID: seq.id)
        let kinds = PictureEffect.Kind.allCases.filter(\.is101)
        try check(kinds.count == 10, "new effect count")
        let stack = kinds.prefix(5).map { PictureEffect(kind: $0, intensity: 0.8, enabled: $0 != .instant) }
        var editor = original
        editor.sequences[0].tracks[0].clips[0].pictureEffects = stack
        let preset = PictureRecipe77(id: UUID(), name: "Åland", effects: stack, clipBlend: nil)
        let data = try JSONEncoder().encode([preset])
        guard let recovered = PictureRecipe77.decode(data)?.first else { throw Issue(message: "missing preset") }
        var copy = NLEProject(sources: [input], sequences: [seq.duplicate()])
        let id = copy.sequences[0].id
        copy.sequences[0].tracks[0].clips[0].pictureEffects = recovered.effects
        try check(copy.needsV101 && recovered.effects == stack, "stack, disabled flag or intensity changed")
        copy.sequences[0].tracks[0].clips[0].pictureEffects?[3].degrees = -42
        try check(editor.sequences[0].tracks[0].clips[0].pictureEffects == stack, "changed original")
        let recipe = copy
        try NLEDocument.validate(recipe)
        copy.sequences[0].tracks[0].clips[0].pictureEffects = nil
        copy.sequences[0].pictureLayers = kinds.enumerated().map { i, kind in
            PictureLayer(start: Int64(i)*step, end: Int64(i+1)*step, effect: .init(kind: kind))
        }
        let frozen = copy
        let job = try NLEExportJob(project: frozen, sequenceID: id, to: cwd.appending(path: "stack.mov"), options: .init(mode: .proRes))
        copy.sequences[0].pictureLayers = nil
        let layers = try NLEPicture(frozen, sequenceID: id)
        try await job.start()
        _ = try await job.wait()
        let rendered = try await NLEImport.scan(cwd.appending(path: "stack.mov"))
        var output = original
        output.sources = [rendered]
        output.sequences[0].tracks[0].clips[0].sourceID = rendered.id
        let actual = try NLEPicture(output, sequenceID: seq.id)
        let preview = try NLEPicture(frozen, sequenceID: id)
        for (i, kind) in kinds.enumerated() {
            let tick = Int64(i) * step
            let raw = try await dry.frame(at: tick), applied = try await layers.frame(at: tick)
            let expected = try await preview.frame(at: tick), finished = try await actual.frame(at: tick)
            let change = delta(raw, applied), residual = delta(expected, finished)
            print("P03", kind.rawValue, "isolated Δ",change,"isolated ProRes mean channel error",residual)
            try check(change > 0.05 && residual < 6, "effect/export comparison")
        }
        var blended = original
        var top = clip
        top.id = UUID()
        top.blendMode = .difference
        blended.sequences[0].tracks.append(.init(name: "V2", kind: .video, clips: [top]))
        let black = try await NLEPicture(blended, sequenceID: seq.id).frame(at: 0)
        try check(try await delta(black, dry.frame(at: 0)) > 20, "difference blend")
        print("PASS P03 saved recipe, second project edit, immutable export, blend, 10 new effects")
        try await graphics(original, cwd: cwd)
    }

    static func graphics(_ original: NLEProject, cwd: URL) async throws {
        var doc = original
        let sequence = doc.sequences[0]
        let master = sequence.id
        let tick = sequence.duration / 2
        let text = "Åsa Andersson Sjöström\nÖnskar dig en härlig skärgårdssommar"
        for template in SequenceText.Template.allCases {
            var cue = template.cue(at: 0, duration: sequence.duration, settings: sequence.settings)!
            if [.slate,.interview,.bulletin,.live,.headline,.callout].contains(template) {
                for portrait in [false,true] {
                    var design = original
                    let size = portrait ? NLESettings(width: 360, height: 640) : sequence.settings
                    design.sequences[0].settings = size
                    let preview = template.cue(at: 0, duration: sequence.duration, settings: size)!
                    let empty = try await NLEPicture(design,sequenceID:master).frame(at:tick)
                    design.sequences[0].marks = [preview]
                    try NLEDocument.validate(design)
                    let scene = try NLEPicture(design,sequenceID:master)
                    let frame = try await scene.frame(at: tick)
                    try check(delta(frame,empty) > 0.05,template.rawValue)
                    try await scene.still(at: tick,to:cwd.appending(path:"title-\(template)-\(portrait).png"))
                }
            }
            cue.text = text
            let restyled = SequenceText.Template.lower.restyle(cue, settings: sequence.settings)
            try check(restyled.text == text && restyled.start == cue.start && restyled.end == cue.end, "restyle")
        }
        var cue = SequenceText.Template.lower.cue(at: 0, duration: sequence.duration, settings: sequence.settings)!
        cue.text = text
        doc.sequences[0].marks = [cue]
        for i in 1...3 {
            var destination = sequence.duplicate()
            destination.name = "Output \(i)"
            if i == 2 { destination.settings = NLESettings(width: 360, height: 640) }
            doc.sequences.append(destination)
            let group = try GraphicLinks77.link(&doc, index: i, master: master, at: 0)
            if i == 3 { GraphicLinks77.detach(&doc.sequences[i], group: group) }
        }
        let linked = try GraphicLinks77.consumers(doc, master: master)
        try check(Set(linked) == [1,2], "wrong affected list")
        let before = doc
        let bad = doc.sequences[1].id
        do {
            try GraphicLinks77.link(&doc, index: 0, master: bad, at: 0)
            throw Issue(message: "accepted cycle")
        } catch is GraphicLinks77.Issue {}
        try check(before == doc, "cycle changed graph")
        doc.sequences[0].marks[0].text = text + "!"
        try GraphicLinks77.refresh(&doc, master: master, limit: NLEDocument.markLimit)
        try check(doc.sequences[3] == before.sequences[3], "detached instance changed")
        try NLEDocument.validate(doc)
        for i in [1,2] {
            let output = doc.sequences[i]
            let mark = output.marks[0]
            try check(mark.text == text + "!", "wrong title after refresh")
            let warning = GraphicLayout77.warning(mark.text, style: mark.title!, settings: output.settings)
            try check(warning?.contains("outside") != true, "title outside")
            var blank = doc
            blank.sequences[i].marks = []
            let reader = try NLEPicture(doc, sequenceID: output.id)
            let raw = try await NLEPicture(blank, sequenceID: output.id).frame(at: tick)
            let frame = try await reader.frame(at: tick)
            try check(delta(frame,raw) > 0.1, "invisible title")
            try await reader.still(at: tick, to: cwd.appending(path: "graphic-\(i).png"))
            print("P04", output.settings.width, output.settings.height, warning ?? "within safe area")
        }
        let store = NLEDocumentStore(directory: cwd.appending(path: "profile"))
        let url = cwd.appending(path: "Linked.vnedit")
        _ = try store.save(doc, to: url)
        try check(try store.open(url).project == doc && Data(contentsOf: url).starts(with: Data("VNEDIT 8\n".utf8)), "save/reopen")
        print("PASS P04 two formats, updates, detached copy, cycle, typography and native round trip")
    }

    static func delta(_ lhs: CGImage, _ rhs: CGImage) -> Double {
        let a = lhs.dataProvider!.data!, b = rhs.dataProvider!.data!
        defer { withExtendedLifetime((a,b)) {} }
        let l = CFDataGetBytePtr(a)!, r = CFDataGetBytePtr(b)!
        var result = 0
        for y in 0..<lhs.height {
            for x in 0..<(lhs.width * 4) {
                result += abs(Int(l[lhs.bytesPerRow*y+x]) - Int(r[rhs.bytesPerRow*y+x]))
            }
        }
        return Double(result)/Double(lhs.width * lhs.height * 3)
    }
}
