// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
@testable import PlayerCore

@MainActor @main enum Picture70 {
    struct Issue: Error { let message: String }

    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }

    static func delta(_ a: CGImage, _ b: CGImage) -> Int {
        let p = a.dataProvider!.data!, q = b.dataProvider!.data!
        let l = CFDataGetBytePtr(p)!, r = CFDataGetBytePtr(q)!
        var result = 0
        for y in 0..<a.height {
            for x in 0..<(a.width*4) {
                result += abs(Int(l[a.bytesPerRow*y+x]) - Int(r[b.bytesPerRow*y+x]))
            }
        }
        withExtendedLifetime((p,q)) {}
        return result
    }

    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let source = try await NLEImport.scan(cwd.appending(path: "Shake.mov"))
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let seq = NLESequence(name: "Shake", settings: NLESettings(width: 320,height: 180),
                              tracks: [NLETrack(name: "V1", kind: .video, clips: [clip])])
        let project = NLEProject(sources: [source], sequences: [seq], activeSequenceID: seq.id)
        let picture = try NLEPicture(project, sequenceID: seq.id)
        let raw = try await picture.frame(at: 0)
        let step = seq.settings.frameDuration!
        let next = try await picture.frame(at: step)
        let motion = try await picture.analyzeMotion(clip)
        try check(motion.valid && motion.margin > 0 && motion.samples.count == 25, "motion sample count")
        var stable = project
        try stable.sequences[0].changePicture([clip.id]) { $0.stabilization = motion }
        let stabilized = try NLEPicture(stable, sequenceID: seq.id)
        let first = try await stabilized.frame(at: 0)
        let second = try await stabilized.frame(at: step)
        let before = delta(raw,next), after = delta(first,second)
        try check(after < before / 2, "stabilization frame delta \(before) to \(after)")
        print("PASS 25 frames, horizontal motion reduced", before, "to", after)

        let vertical = try await NLEImport.scan(cwd.appending(path: "Vertical.mov"))
        let shot = NLEClip(sourceID: vertical.id, start: 0, sourceIn: 0, sourceOut: vertical.duration)
        var verticalEdit = project
        verticalEdit.sources = [vertical]
        verticalEdit.sequences[0].tracks[0].clips = [shot]
        let unsteady = try NLEPicture(verticalEdit, sequenceID: seq.id)
        let dy = try await unsteady.analyzeMotion(shot)
        let dv1 = try await delta(unsteady.frame(at: 0), unsteady.frame(at: step))
        try verticalEdit.sequences[0].changePicture([shot.id]) { $0.stabilization = dy }
        let steady = try NLEPicture(verticalEdit, sequenceID: seq.id)
        let dv2 = try await delta(steady.frame(at: 0), steady.frame(at: step))
        try check(dv2 < dv1 / 2, "vertical stabilization frame delta \(dv1) to \(dv2)")
        print("PASS 25 frames, vertical motion reduced", dv1, "to", dv2)

        let images = await PictureSamples.effects(raw)
        try check(images.count == PictureEffect.Kind.allCases.count, "effect thumbnails")
        for mode in PictureSamples.Scope.allCases {
            let result = await PictureSamples.scope(raw,mode)
            try check(result?.height == 256, "scope \(mode)")
        }
        var layered = project
        layered.sequences[0].pictureLayers = [.init(start: step, end: 2*step, effect: .init(kind: .mono))]
        let composite = try NLEPicture(layered, sequenceID: seq.id)
        try check(delta(raw, try await composite.frame(at: 0)) == 0, "layer before In")
        try check(delta(next, try await composite.frame(at: step)) > 5000, "layer at In")
        try check(delta(try await picture.frame(at: 2*step), try await composite.frame(at: 2*step)) == 0, "layer at Out")
        print("PASS effect previews, 3 scopes and In–Out adjustment layer")

        var graded = project
        let grade = NLEAdjustments(wheels: [.init(), .init(x: 0.7, y: 0.1), .init()])
        try graded.sequences[0].changePicture([clip.id]) { $0.adjustments = grade }
        let gradedImage = try await NLEPicture(graded, sequenceID: seq.id).frame(at: 0)
        try check(delta(raw,gradedImage) > 5000, "wheel output")
        var final = graded
        final.sequences[0].pictureLayers = layered.sequences[0].pictureLayers
        try final.sequences[0].changePicture([clip.id]) {
            $0.stabilization = motion
            $0.pictureEffects = [.init(kind: .sepia, intensity: 0.6), .init(kind: .chrome, enabled: false)]
        }
        var bad = final
        bad.sequences[0].tracks[0].locked = true
        do {
            try bad.sequences[0].changePicture([clip.id]) { $0.stabilization = nil }
            throw Issue(message: "locked track changed")
        } catch is SequenceImport.Issue {}
        bad.sequences[0].tracks[0].clips[0].stabilization?.margin = 1
        try check((try? bad.validate()) == nil, "invalid stabilization accepted")
        try check(!PictureWheel(x: 1.1).valid, "out-of-gamut wheel")
        let editor = try SequenceEditor(project, store: store, pristine: true)
        try editor.commit(final)
        editor.undo(redo: false)
        try check(editor.project == project, "undo")
        editor.undo(redo: true)
        try check(editor.project == final, "redo")
        editor.selection = [clip.id]
        for isColor in [true,false] {
            let view = NSHostingView(rootView: SequencePicturePanel(model: editor, color: isColor)
                .frame(width: 320,height: 540))
            view.frame = CGRect(x: 0, y: 0, width: 320,height: 540)
            view.layoutSubtreeIfNeeded()
            try check(view.fittingSize.width == 320, "picture inspector layout")
        }
        let cancelled = Task { try await picture.analyzeMotion(clip) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            throw Issue(message: "cancelled analysis completed")
        } catch is CancellationError {}
        editor.shutdown(discard: true)
        print("PASS 320 point Color and Effects inspector layout, cancel analysis")
        let file = cwd.appending(path: "Shake.vnedit")
        _ = try store.save(final, to: file)
        try check(try store.open(file).project == final, "round trip")
        let out = cwd.appending(path: "Out.mov")
        try await NLEWriter.write(final, sequenceID: seq.id, to: out)
        let export = try await NLEImport.scan(out)
        try check(export.presentationTimes.count == 25, "rendered video length")
        let movie = NLEProject(sources: [export], sequences: [
            NLESequence(name: "Result", settings: seq.settings, tracks: [
                NLETrack(name: "V1", kind: .video, clips: [
                    NLEClip(sourceID: export.id, start: 0, sourceIn: 0, sourceOut: export.duration)
                ])
            ])
        ])
        let actual = try await NLEPicture(movie, sequenceID: movie.sequences[0].id).frame(at: step)
        let expected = try await NLEPicture(final, sequenceID: seq.id).frame(at: step)
        try check(delta(actual,expected) < delta(actual,next) / 2, "exported adjustment differs from Program")
        print("PASS wheels, stack, lock, validation, undo/redo, save, reopen and 25 frame movie with matching effect")
    }
}
