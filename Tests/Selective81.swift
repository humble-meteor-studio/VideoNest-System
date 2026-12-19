// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CoreImage
import SwiftUI
@testable import PlayerCore

@MainActor @main enum Selective81 {
    struct Issue: Error { let message: String }
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let rect = CGRect(x: 0, y: 0, width: 320, height: 180)

    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Issue(message: why) }
    }
    static func pixel(_ frame: CGImage, _ x: Int, _ y: Int) -> [Int] {
        var values = [UInt8](repeating: 0, count: 4)
        context.render(CIImage(cgImage: frame), toBitmap: &values, rowBytes: 4,
                       bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: space)
        return values.prefix(3).map(Int.init)
    }
    static func sample(_ image: CIImage, _ url: URL) async throws -> NLESource {
        try context.writePNGRepresentation(of: image.cropped(to: rect), to: url, format: .RGBA8, colorSpace: space)
        return try await NLEImport.scan(url)
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        guard cwd.lastPathComponent.hasPrefix("vn-selective81.") else { throw Issue(message: "use Selective81.sh") }
        let background = try await sample(CIImage(color: CIColor(red: 0, green: 0, blue: 1)), cwd.appending(path: "Blue.png"))
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
        var image = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 160, y: 0, width: 160, height: 180)).composited(over: green)
        for x in stride(from: 202, through: 274, by: 6) {
            let stripe = CIImage(color: .white).cropped(to: CGRect(x: x, y: 65, width: 3, height: 50))
            image = stripe.composited(over: image)
        }
        image = CIImage(color: CIColor(red: 0.62, green: 0.37, blue: 0.24))
            .cropped(to: CGRect(x: 200, y: 145, width: 60, height: 30)).composited(over: image)
        let screen = try await sample(image, cwd.appending(path: "Screen.png"))
        let format = NLESettings(width: 320, height: 180)
        let step = format.frameDuration!
        let fg = NLEClip(sourceID: screen.id, start: 0, sourceIn: 0, sourceOut: 5*step)
        let bg = NLEClip(sourceID: background.id, start: 0, sourceIn: 0, sourceOut: 5*step)
        let seq = NLESequence(name: "Key", settings: format, tracks: [
            .init(name: "V1", kind: .video, clips: [bg]), .init(name: "V2", kind: .video, clips: [fg])
        ])
        let base = NLEProject(sources: [background,screen], sequences: [seq], activeSequenceID: seq.id)
        func project(_ change: (inout NLEClip) -> Void) -> NLEProject {
            var next = base
            change(&next.sequences[0].tracks[1].clips[0])
            return next
        }
        func frame(_ value: NLEProject, _ tick: Int64 = 0) async throws -> CGImage {
            try await NLEPicture(value, sequenceID: seq.id).frame(at: tick)
        }
        let original = try await frame(base)
        try check(pixel(original, 50, 90)[1] > 220, "green test screen")
        let keyed = project { $0.chromaKey = .init() }
        let foreground = try await frame(keyed)
        try check(pixel(foreground, 50, 90)[2] > 220 && pixel(foreground, 180, 90)[0] > 220, "green key and lower track")
        let redKey = project { $0.chromaKey = .init(red: 1, green: 0, blue: 0, spill: 0) }
        let alternate = try await frame(redKey)
        try check(pixel(alternate, 50, 90)[1] > 220 && pixel(alternate, 180, 90)[2] > 220, "custom key")
        let blue = project { $0.chromaKey = .init(green: 0, blue: 1) }
        try check(pixel(try await frame(blue), 50, 90)[1] > 220, "unrelated blue key")
        for look in CinematicLook.allCases {
            let value = project { $0.adjustments = look.grade }
            try check(look.grade.valid && !value.needsCreativeFormat, "editable grade")
            let result = try await frame(value)
            try check(pixel(result, 230, 160) != pixel(original, 230, 160) ||
                      pixel(result, 210, 90) != pixel(original, 210, 90) ||
                      pixel(result, 50, 90) != pixel(original, 50, 90) ||
                      pixel(result, 203, 90) != pixel(original, 203, 90), "look \(look.rawValue)")
        }
        print("PASS chroma matte, custom and alternate screen colors, six editable cinematic grades")

        var mask = PictureMask(shape: .rectangle, effect: .cover, box: .init(x: 0.75, y: 0.5, width: 0.3, height: 0.5))
        let fixed = project { $0.masks = [mask] }
        let covered = try await frame(fixed)
        try check(pixel(covered, 240, 90).max()! < 10 && pixel(covered, 180, 90)[0] > 220, "blackout boundary")
        try check(pixel(covered, 199, 52).max()! < 10, "rectangle corner")
        mask.shape = .oval
        let oval = try await frame(project { $0.masks = [mask] })
        try check(pixel(oval, 199, 52)[0] > 220 && pixel(oval, 240, 90).max()! < 10, "oval corner and center")
        for style in [PictureMask.Effect.blur, .pixelate, .mono] {
            var local = mask
            local.effect = style
            local.feather = 0.1
            let adjusted = try await frame(project { $0.masks = [local] })
            let changed = (220..<255).contains { pixel(adjusted, $0, 90) != pixel(original, $0, 90) }
            try check(changed && pixel(adjusted, 50, 90) == pixel(original, 50, 90), "selective \(style.rawValue)")
        }
        let right = PictureMask.Box(x: 0.90, y: 0.5, width: 0.18, height: 0.3)
        mask.setKey(right, at: 4*step)
        mask.setKey(.init(x: 0.6, y: 0.5, width: 0.18, height: 0.3), at: 0)
        mask.setKey(right, at: 4*step)
        try check(mask.keys.count == 2 && abs(mask.sample(at: 2*step).x - 0.75) < 0.001, "sorted interpolation")
        var copy = mask
        copy.removeKey(at: 0)
        copy.removeKey(at: 4*step)
        try check(copy.keys.isEmpty && copy.box == right, "last key holds")
        let result = project { $0.masks = [mask]; $0.chromaKey = .init(); $0.adjustments = CinematicLook.noir.grade }
        let first = try await frame(result)
        let middle = try await frame(result, 2*step)
        try check(pixel(first,240,90)[0] > 30 && pixel(middle,240,90).max()! < 10, "moving mask")
        try check(pixel(middle,50,90)[2] > 220, "key independent of grade")
        let reversed = project { $0.masks = [mask]; $0.reverse = true }
        try check(pixel(try await frame(reversed),288,90).max()! < 10, "reversed source mask")
        let preview = try await NLEPicture(result, sequenceID: seq.id).maskPreview(at: 2*step, clipID: fg.id)
        try check(pixel(preview,240,90).max()! < 10, "masked source positioning preview")
        let crop = project {
            $0.masks = [mask]
            $0.transform = .init(left: 0.5)
        }
        let cropped = try await frame(crop, 2*step)
        try check(pixel(cropped,160,90).max()! < 10 && pixel(cropped,110,90)[0] > 220, "mask before crop")
        let mirrored = project { $0.masks = [mask]; $0.transform = .init(flipX: true) }
        try check(pixel(try await frame(mirrored,2*step),80,90).max()! < 10, "mirror carries mask")
        var cuts = try NLEHistory(project: result)
        try cuts.apply(.split(fg.id, at: 2*step))
        try check(pixel(try await frame(cuts.project,2*step),240,90).max()! < 10, "split preserves source mask")
        try cuts.apply(.trim(fg.id, from: step, to: 2*step))
        try check(pixel(try await frame(cuts.project,step),216,90).max()! < 10, "trim preserves interpolation")
        var transition = cuts.project
        transition.sequences[0].tracks[1].clips[1].masks = nil
        transition.sequences[0].tracks[1].clips[1].transition = .init(kind: .dissolve, duration: 2*step)
        try check(pixel(try await frame(transition,2*step),240,90).max()! < 10, "outgoing transition handle")
        print("PASS shape, feather, motion, reverse, source preview, crop, mirror, split, trim, transition tail")

        for bad in [
            project { $0.chromaKey = .init(green: 0) },
            project { $0.chromaKey = .init(tolerance: .nan) },
            project { $0.masks = [] },
            project { $0.masks = [mask,mask] },
            project { $0.masks = [PictureMask(box: .init(width: 0))] },
            project { $0.masks = [PictureMask(feather: 2)] },
            project { $0.masks = [PictureMask(keys: Array(mask.keys.reversed()))] },
            project { $0.masks = [PictureMask(keys: [.init(source: screen.duration, box: right)])] }
        ] {
            try check((try? bad.validate()) == nil, "invalid settings accepted")
        }
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        var paused = result
        paused.playhead = 2*step
        let freeze = try SequenceEditor(paused, store: store, pristine: true)
        freeze.selection = [fg.id]
        try freeze.freezeFrame(seconds: 0.08)
        let frozen = freeze.sequence.tracks.last?.clips.first?.masks?.first
        try check(frozen?.keys.isEmpty == true && frozen?.box == mask.sample(at: 2*step), "freeze samples mask between PTS")
        freeze.shutdown(discard: true)
        let old = cwd.appending(path: "Legacy.vnedit")
        _ = try store.save(base, to: old)
        try check(try Data(contentsOf: old).starts(with: NLEDocument.header) && store.open(old).project == base, "legacy file")
        let file = cwd.appending(path: "Masked.vnedit")
        _ = try store.save(result, to: file)
        try check(try Data(contentsOf: file).starts(with: NLEDocument.creativeHeader) && store.open(file).project == result, "v6 file")
        try check(keyed.needsCreativeFormat && fixed.needsCreativeFormat, "format gate")
        let editor = try SequenceEditor(base, store: store, pristine: true)
        try editor.commit(result)
        editor.undo(redo: false)
        try check(editor.project == base, "undo")
        editor.undo(redo: true)
        try check(editor.project == result, "redo")
        editor.selection = [fg.id]
        let view = NSHostingView(rootView: SequencePicturePanel(model: editor, color: false).frame(width: 320, height: 540))
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 540)
        view.layoutSubtreeIfNeeded()
        try check(view.fittingSize.width == 320, "compact inspector")
        editor.shutdown(discard: true)
        print("PASS validation, legacy decode, v6 round trip, undo/redo and inspector hosting")

        let url = cwd.appending(path: "Result.mov")
        try await NLEWriter.write(result, sequenceID: seq.id, to: url)
        let export = try await NLEImport.scan(url)
        try check(export.presentationTimes.count == 5, "movie length")
        let movie = NLESequence(name: "Rendered", settings: format, tracks: [
            .init(name: "V1", kind: .video, clips: [.init(sourceID: export.id, start: 0, sourceIn: 0, sourceOut: export.duration)])
        ])
        let renderer = try NLEPicture(NLEProject(sources: [export], sequences: [movie]), sequenceID: movie.id)
        let actual = try await renderer.frame(at: 2*step)
        try check(pixel(actual,240,90).max()! < 22 && pixel(actual,50,90)[2] > 200, "movie matte and moving blackout")
        var guarded = NLEProject(sources: [export], sequences: [movie])
        guarded.sequences[0].tracks[0].clips[0].masks = [mask]
        let options = try await NLESmartRender.inspect(guarded, sequenceID: movie.id)
        try check(!options.passthrough && !options.copyVideo, "masked source copied without rendering")
        try check((try? SequenceEDL.render(guarded, sequence: guarded.sequences[0])) == nil, "masked EDL")
        print("PASS rendered movie with key, animated mask, grade and direct-copy safeguards")
    }
}
