// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreImage
import AppKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Creative81 {
    struct Fault: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Fault(message: why) }
    }
    static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw Fault(message: "Unsafe operation accepted")
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }
    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path: "profile").path else {
            throw Fault(message: "Use Creative81.sh")
        }
        let folder = root.appending(path: "copies", directoryHint: .isDirectory)
        let files = ["A.mkv","B.avi","C.webm","D.asf"].map { root.appending(path: $0) }
        let settings = NLESettings(width: 320, height: 180)
        let seq = NLESequence(name: "Travel", settings: settings, tracks: [
            .init(name: "V1", kind: .video), .init(name: "A1", kind: .audio)
        ])
        let project = NLEProject(sources: [], sequences: [seq], activeSequenceID: seq.id)
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let model = try SequenceEditor(project, store: store, pristine: true)
        defer { model.shutdown(discard: true) }
        UserDefaults.standard.setVolatileDomain(["allowLosslessRemux": true], forName: UserDefaults.argumentDomain)
        model.append(files, offerCopies: true, chooseFolder: { _ in nil })
        try check(model.project == project && model.busy == nil, "folder cancel changed edit")
        for bad in ["Bad.mkv","fake.avi"] {
            do {
                _ = try await StudioCopies.prepare(root.appending(path: bad), in: folder)
                throw Fault(message: "Unexpected conversion of \(bad)")
            } catch let error as Fault { throw error }
            catch { print("PASS rejected", bad, error.localizedDescription) }
        }
        try check(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty, "failed copy remained")
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        var prompted = 0
        model.append(files, offerCopies: true, confirmIssues: { issues, _ in
            for issue in issues { print("ISSUE", issue.url.lastPathComponent, issue.reason) }
            return false
        }) { count in prompted += 1; return count == 4 ? folder : nil }
        while model.busy != nil || model.checkingMedia {
            guard ContinuousClock.now < deadline else { throw Fault(message: "import timeout") }
            try await Task.sleep(for: .milliseconds(16))
        }
        try check(prompted == 1 && model.project.sources.count == 4 && model.offline.isEmpty, model.message ?? "sources")
        try check(model.sequence.tracks.allSatisfy { $0.clips.count == 4 }, "picture and sound count")
        for source in model.project.sources {
            try check(source.url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL, "temporary reference")
            try await NLEMedia.verify(source)
        }
        let imported = model.project
        model.undo(redo: false)
        try check(model.project == project, "import undo")
        model.undo(redo: true)
        try check(model.project == imported, "import redo")
        print("PASS single folder choice, four persistent studio copies, linked audio, undo and redo")
        model.guideVisible = true
        for width in [650, 930, 1300] {
            let view = NSHostingView(rootView: StudioGuide(model: model, tool: .edit) { _ in }.frame(width: CGFloat(width)))
            view.frame = CGRect(x: 0, y: 0, width: width, height: 44)
            view.layoutSubtreeIfNeeded()
            try check(view.fittingSize.height <= 45, "guide sizing")
        }
        try check(StudioPhase.allCases.count == 5 && model.project == imported, "guide mutated project")
        let music = try await SequenceSync.Input.open(root.appending(path: "music.wav"), project: imported)
        let plan = try SequenceSync.plan(imported, sequenceID: seq.id, input: music, mode: .music,
                                        reference: nil, offset: 0, gain: 0.3, duckMusic: true)
        let panels = try SequenceEditor(plan.project, store: store, pristine: true)
        let duckPanel = NSHostingView(rootView: StudioDucking(model: panels))
        let titlePanel = NSHostingView(rootView: SequenceTitlesView(model: panels))
        for (panel, limit) in [(duckPanel as NSView, CGSize(width: 490, height: 650)),
                               (titlePanel as NSView, CGSize(width: 992, height: 730))] {
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.frame = CGRect(origin: .zero, size: limit)
            panel.layoutSubtreeIfNeeded()
            let size = panel.fittingSize
            print("Panel", size)
            try check(size.width <= limit.width && size.height <= limit.height, "panel minimum size")
        }
        try check(panels.project == plan.project, "panel mutated project")
        panels.shutdown(discard: true)
        print("PASS title, subtitle and music controls hosted without changing the edit")
        let original = plan.project.sequences[0]
        let talk = original.tracks[1].id
        try check(plan.clip.audio?.duck == true, "background music duck preference")
        let ducked = try original.duckedMusic(voice: talk, music: plan.track, reduction: 16)
        try check(ducked.tracks[1].clips.allSatisfy { $0.audio?.role == .voice }, "voice roles")
        try check(ducked.tracks.last?.clips.first?.audio?.duckDB == -16, "music depth")
        let dry = try ducked.duckedMusic(voice: nil, music: plan.track, reduction: nil)
        try check(dry.tracks.last?.clips.first?.audio?.duck == false, "disable")
        var frozen = original
        frozen.tracks[0].locked = true
        try reject { _ = try frozen.duckedMusic(voice: talk, music: plan.track, reduction: 8) }
        try reject { _ = try original.duckedMusic(voice: talk, music: talk, reduction: 8) }
        try reject { _ = try original.duckedMusic(voice: talk, music: plan.track, reduction: .nan) }
        try reject { _ = try original.duckedMusic(voice: nil, music: plan.track, reduction: 8) }
        print("PASS guided edit sizing, music placement, reduction, disable, link locks and invalid inputs")
        var edit = plan.project
        edit.sequences[0] = ducked
        let saved = try store.save(edit, to: root.appending(path: "Old.vnedit"))
        let before = try Data(contentsOf: saved.revision.url)
        try check(before.starts(with: Data("VNEDIT 4\n".utf8)), "ordinary format")
        edit.sequences[0].tracks[0].clips[0].masks = [.init(effect: .cover)]
        let template = SequenceText.Template.lower.cue(at: 0, duration: ducked.duration, settings: settings)!
        edit.sequences[0].marks.append(template)
        try reject { _ = try store.save(edit, to: saved.revision.url, replacing: saved.revision) }
        try check(try Data(contentsOf: saved.revision.url) == before, "legacy document overwritten")
        let next = try store.save(edit, to: root.appending(path: "New.vnedit"))
        let reopened = try store.open(next.revision.url)
        try check(reopened.project == edit && reopened.revision.supportsCreative, "v6 reload")
        let reset = try store.save(plan.project, to: next.revision.url, replacing: reopened.revision)
        try check(reset.revision.supportsCreative && reset.previous == edit, "reset forgot previous masks")
        let archive = try await NLEPortable.prepare(edit, selected: Set(edit.sources.map(\.id)))
        try check(archive.manifest.starts(with: Data("VNPORT 3\n".utf8)), "portable header")
        let copy = try await NLEPortable.collect(archive, to: root.appending(path: "Portable", directoryHint: .isDirectory))
        let portable = try await NLEPortable.open(copy)
        try check(portable?.needsCreativeFormat == true, "portable restore")
        print("PASS v4 protected, v6 copy and retained history, VNPORT 3 restore")
        let renderer = try NLEPicture(reopened.project, sequenceID: seq.id)
        let context = CIContext()
        var samples = Data()
        for second in [1,3,5,7] {
            let frame = try await renderer.frame(at: Int64(second) * NLETime.scale)
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(CIImage(cgImage: frame), toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 25, y: 155, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)
            samples.append(contentsOf: pixel.prefix(3))
        }
        try samples.write(to: root.appending(path: "preview.rgb"), options: .withoutOverwriting)
        print("PREVIEW Rec.709", Array(samples))
        let markers = reopened.project.sources.map { NLEImport.identity($0.url) }
        do {
            try await NLEWriter.write(reopened.project, sequenceID: seq.id, to: root.appending(path: "Travel.mov"))
        } catch {
            for (source, old) in zip(reopened.project.sources, markers) {
                let current = NLEImport.identity(source.url)
                if old != current {
                    print("CHANGED", source.url.lastPathComponent, old as Any, current as Any)
                    try await NLEMedia.verify(source)
                    print("Fingerprint matches original")
                }
            }
            throw error
        }
        let output = try await NLEImport.scan(root.appending(path: "Travel.mov"))
        try check(abs(output.duration - ducked.duration) <= settings.frameDuration!, "film length")
        print("PASS four-format film, music, mask and title rendered", output.presentationTimes.count)
    }
}
