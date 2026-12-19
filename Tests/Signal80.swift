// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
@testable import PlayerCore

@MainActor @main enum Signal80 {
    struct Issue: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let input = try await NLEImport.scan(cwd.appending(path: "gradient.mov"))
        let sound = NLEClip(sourceID: input.id, start: 0, sourceIn: 0, sourceOut: input.duration)
        var video = sound
        video.id = UUID()
        let settings = NLESettings(width: 1024, height: 256, bitDepth: 10)
        let sequence = NLESequence(name: "Gradient", settings: settings, tracks: [
            .init(name: "V1", kind: .video, clips: [video]), .init(name: "A1", kind: .audio, clips: [sound])
        ])
        var project = NLEProject(sources: [input], sequences: [sequence], activeSequenceID: sequence.id)
        project.autoSave = false
        let a = try SequenceEditor(project, store: store, pristine: true)
        let b = try SequenceEditor(project, store: store, pristine: true)
        defer { a.shutdown(discard: true); b.shutdown(discard: true) }
        let eq = NLEAudioSettings(lowDB: 20 * log10(2))
        let master = NLEMastering(trimDB: -20 * log10(4))
        a.audioDrafts.set(eq, for: sound, in: sequence.id)
        b.audioDrafts.set(master, for: sequence)
        a.selection = [video.id]
        try check(a.audioDrafts.count == 1 && a.audioDrafts.settings(sound, in: sequence.id) == eq, "clip lost")
        try check(a.audioDrafts.settings(sequence) == NLEMastering() && b.audioDrafts.count == 1, "tab leak")
        try check(a.project == project && !a.dirty && !a.history.canUndo, "preview changed project")
        let other = NLESequence(name: "Other", tracks: [])
        a.audioDrafts.set(master, for: other)
        try check(a.audioDrafts.settings(sequence) == NLEMastering(), "sequence leak")
        a.audioDrafts.discard([.init(other.id)])
        a.audioDrafts.set(master, for: sequence)
        var locked = project
        locked.sequences[0].tracks[1].locked = true
        do {
            _ = try a.audioDrafts.applying(a.audioDrafts.targets, to: locked)
            throw Issue(message: "locked target")
        } catch NLEProject.Failure.locked {}
        locked.sequences[0].tracks[1].clips = []
        do {
            _ = try a.audioDrafts.applying(a.audioDrafts.targets, to: locked)
            throw Issue(message: "missing target")
        } catch is SequenceImport.Issue {}
        // Drive only this isolated test process's NSAlert, without global
        // events, accessibility permissions, keyboard or window activation.
        func answer(_ response: NSApplication.ModalResponse, _ action: () -> Bool) -> Bool {
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow != nil { NSApp.stopModal(withCode: response) }
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            defer { timer.invalidate() }
            return action()
        }
        let frozen = try NLEExportJob(project: a.project, sequenceID: sequence.id,
                                      to: cwd.appending(path: "before.mov"), options: .init(mode: .proRes))
        try check(a.applyAudio(a.audioDrafts.targets), "apply")
        try check(a.audioDrafts.count == 0 && a.sequence.mastering == master && a.sequence.tracks[1].clips[0].audio == eq,
                  "atomic apply")
        a.undo(redo: false)
        try check(a.project == project && !a.history.canUndo, "joint undo")
        a.undo(redo: true)
        try check(a.sequence.mastering == master, "redo")
        b.audioDrafts.discard(b.audioDrafts.targets)
        try check(!b.dirty && !b.history.canUndo && b.audioDrafts.count == 0, "discard")
        let saved = try store.save(a.project, to: cwd.appending(path: "applied.vnedit"))
        try check(try store.open(saved.revision.url).project == a.project, "save/reopen")
        print("PASS isolated clip, master, selection, sequence, tab, locked/deleted, apply, undo, redo, discard, save/reopen")
        for width in [316, 530] {
            let view = NSHostingView(rootView: SequenceMixer(model: a, player: a.player, close: {}, sync: {}, record: {})
                .frame(width: CGFloat(width), height: 432))
            view.frame = CGRect(x: 0, y: 0, width: width, height: 432)
            view.layoutSubtreeIfNeeded()
            try check(view.fittingSize.width == CGFloat(width), "mixer layout")
        }
        var crowded = project
        for n in 2...8 {
            crowded.sequences[0].tracks.append(.init(name: "Audio track with a very long name \(n)", kind: .audio))
        }
        let busy = try SequenceEditor(crowded, store: store, pristine: true)
        busy.selection = [sound.id]
        busy.audioDrafts.set(eq, for: sound, in: sequence.id)
        for section in SequenceMixer.Panel.allCases {
            busy.mixerSection = section
            let view = NSHostingView(rootView: SequenceMixer(model: busy, player: busy.player, close: {}, sync: {}, record: {})
                .frame(width: 316, height: 320))
            view.frame = CGRect(x: 0, y: 0, width: 316, height: 320)
            view.layoutSubtreeIfNeeded()
            try check(view.fittingSize.width == 316 && busy.audioDrafts.count == 1, "compact mixer")
        }
        busy.shutdown(discard: true)
        print("PASS 8 tracks, 316 pt hosting layout, draft retained")
        let processed = try NLEExportJob(project: a.project, sequenceID: sequence.id,
                                         to: cwd.appending(path: "after.mov"), options: .init(mode: .proRes))
        for job in [frozen, processed] { try await job.start(); _ = try await job.wait() }
        print("PASS mixer layout, original and applied ProRes 422 exports")
        let raw = try await NLEPicture(project, sequenceID: sequence.id).frame(at: 0)
        var composite = project
        composite.sequences[0].marks = [.init(anchor: .sequence, start: 0, end: input.duration, text: "F14 OVERLAY",
                                              isTitle: true, title: .init(size: 66, color: "#FF1111", backgroundOpacity: 1))]
        let program = try await NLEPicture(composite, sequenceID: sequence.id).frame(at: 0)
        try check(raw.bitsPerComponent == 8 && program.bitsPerComponent == 8, "preview precision")
        let bins = NLEPicture.histogram(raw)
        try check(bins != NLEPicture.histogram(program), "overlay changed no histogram")
        for mode in PictureSamples.Scope.allCases {
            guard let clipScope = await PictureSamples.scope(raw, mode),
                  let programScope = await PictureSamples.scope(program, mode) else { throw Issue(message: "no scope") }
            try check(clipScope.dataProvider!.data! as Data != programScope.dataProvider!.data! as Data, "scope unchanged")
            print("PASS", mode.rawValue, programScope.width, programScope.height, "responds to red overlay")
        }
        let titleTarget = cwd.appending(path: "title.mov")
        let titleJob = try NLEExportJob(project: composite, sequenceID: sequence.id, to: titleTarget, options: .init(mode: .proRes))
        try await titleJob.start()
        _ = try await titleJob.wait()
        var titleCheck = project
        let titleSource = try await NLEImport.scan(titleTarget)
        titleCheck.sources = [titleSource]
        titleCheck.sequences[0].tracks[0].clips[0].sourceID = titleSource.id
        titleCheck.sequences[0].tracks.removeLast()
        let titleFrame = try await NLEPicture(titleCheck, sequenceID: sequence.id).frame(at: 0)
        try check(delta(titleFrame, program) < delta(titleFrame, raw) / 2, "export title mismatch")
        print("PASS exported red title matches program")
        print("PASS isolated gradient histogram, preview bits", raw.bitsPerComponent, "levels", bins[0].filter { $0 > 0 }.count)
        for kind in [PictureEffect.Kind.warm, .cool] {
            var colored = project
            colored.sequences[0].pictureLayers = [.init(start: 0, end: input.duration, effect: .init(kind: kind))]
            let image = try await NLEPicture(colored, sequenceID: sequence.id).frame(at: 0)
            let bins = NLEPicture.histogram(image)
            let means = bins.map { histogram in
                histogram.enumerated().reduce(0) { $0 + $1.offset * $1.element } / (image.width * image.height)
            }
            print("Gray ramp", kind.rawValue, "mean RGB", means)
            try check(kind == .warm ? means[0] > means[2] : means[2] > means[0], "temperature direction")
        }
        let bars = try await NLEImport.scan(cwd.appending(path: "bars.mov"))
        let shot = NLEClip(sourceID: bars.id, start: 0, sourceIn: 0, sourceOut: bars.duration)
        let step = settings.frameDuration!
        let fx = PictureEffect.Kind.allCases
        let layers = fx.enumerated().map { index, kind in
            PictureLayer(start: Int64(index)*step, end: Int64(index+1)*step, effect: .init(kind: kind))
        }
        let seq = NLESequence(name: "FX", settings: settings, tracks: [.init(name: "V1", kind: .video, clips: [shot])],
                              pictureLayers: layers)
        let effectProject = NLEProject(sources: [bars], sequences: [seq])
        let target = cwd.appending(path: "effects.mov")
        let writer = try NLEExportJob(project: effectProject, sequenceID: seq.id, to: target, options: .init(mode: .proRes))
        try await writer.start()
        _ = try await writer.wait()
        let exported = try await NLEImport.scan(target)
        var decoded = effectProject
        decoded.sources = [exported]
        decoded.sequences[0].tracks[0].clips[0].sourceID = exported.id
        decoded.sequences[0].pictureLayers = nil
        var bypass = effectProject
        for index in layers.indices { bypass.sequences[0].pictureLayers![index].effect.enabled = false }
        let dry = try NLEPicture(bypass, sequenceID: seq.id)
        let wet = try NLEPicture(effectProject, sequenceID: seq.id)
        let actual = try NLEPicture(decoded, sequenceID: seq.id)
        for (index, kind) in fx.enumerated() {
            let tick = Int64(index) * step
            let raw = try await dry.frame(at: tick), expected = try await wet.frame(at: tick)
            let result = try await actual.frame(at: tick)
            let off = delta(raw, expected), encoded = delta(expected, result)
            print("FX", kind.rawValue, "absolute channel delta vs bypass", off, "vs encoded", encoded)
            try check(off > 5000 && encoded < off, "effect check " + kind.rawValue)
        }
        print("PASS all effects")
        a.undo(redo: false)
        a.audioDrafts.set(eq, for: sound, in: sequence.id)
        a.audioDrafts.set(master, for: sequence)
        try check(!answer(.alertFirstButtonReturn, a.allowCloseWithDrafts) && a.audioDrafts.count == 2, "cancel close")
        try check(!answer(.alertFirstButtonReturn, a.allowExportWithDrafts) && a.audioDrafts.count == 2, "cancel export")
        try check(answer(.alertThirdButtonReturn, a.allowExportWithDrafts) && a.audioDrafts.count == 2 && !a.dirty,
                  "export applied values")
        try check(answer(.alertSecondButtonReturn, a.allowExportWithDrafts) && a.audioDrafts.count == 0 && a.dirty, "apply before export")
        b.audioDrafts.set(master, for: sequence)
        try check(answer(.alertThirdButtonReturn, b.allowCloseWithDrafts) && !b.dirty && b.audioDrafts.count == 0, "discard close")
        b.audioDrafts.set(master, for: sequence)
        try check(answer(.alertSecondButtonReturn, b.allowCloseWithDrafts) && b.audioDrafts.count == 0 && b.dirty,
                  "apply close")
        print("PASS NSAlert decisions · close Cancel/Apply/Discard · export Cancel/Apply/Use Applied Mix")
        try Data("OK".utf8).write(to: cwd.appending(path: "complete"), options: .withoutOverwriting)
    }
    static func delta(_ lhs: CGImage, _ rhs: CGImage) -> Int {
        let a = lhs.dataProvider!.data!, b = rhs.dataProvider!.data!
        defer { withExtendedLifetime((a, b)) {} }
        let l = CFDataGetBytePtr(a)!, r = CFDataGetBytePtr(b)!
        var result = 0
        for y in 0..<lhs.height {
            for x in 0..<(lhs.width * 4) {
                result += abs(Int(l[lhs.bytesPerRow*y+x]) - Int(r[rhs.bytesPerRow*y+x]))
            }
        }
        return result
    }
}
