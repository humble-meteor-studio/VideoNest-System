// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum HDR78 {
    struct Issue: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Issue(message: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let input = try await NLEImport.scan(cwd.appending(path: "hlg.mov"))
        var settings = NLESettings(width: 320, height: 180)
        settings.signal = .hlg
        let step = settings.frameDuration!
        let a = NLEClip(sourceID: input.id, start: 0, sourceIn: step * 12, sourceOut: step * 22)
        var b = NLEClip(sourceID: input.id, start: 10 * step, sourceIn: step, sourceOut: step * 11)
        b.adjustments = NLEAdjustments(exposure: -1)
        let seq = NLESequence(name: "HDR", settings: settings, tracks: [.init(name: "V1", kind: .video, clips: [a,b])])
        let doc = NLEProject(sources: [input], sequences: [seq])
        try check(doc.needsV101, "missing version gate")
        let store = NLEDocumentStore(directory: cwd.appending(path: "profile"))
        let url = cwd.appending(path: "HLG.vnedit")
        _ = try store.save(doc, to: url)
        let reopened = try store.open(url).project
        try check(reopened == doc && Data(contentsOf: url).starts(with: Data("VNEDIT 9\n".utf8)), "HLG project round trip")
        var invalid = doc
        invalid.sequences[0].settings.bitDepth = 8
        do {
            try invalid.validate()
            throw Issue(message: "8-bit HLG accepted")
        } catch NLEProject.Failure.invalidSettings { }
        for mode: NLEExportOptions.Mode in [.mp4, .render, .copy, .remix, .proRes, .proResHQ] {
            do {
                _ = try NLEExportJob(project: doc, sequenceID: seq.id, to: cwd.appending(path: "bad." + mode.fileExtension), options: .init(mode: mode))
                throw Issue(message: "incompatible output allowed")
            } catch is NLESmartRender.Failure { }
        }
        let picture = try NLEPicture(reopened, sequenceID: seq.id)
        try await picture.still(at: 0, to: cwd.appending(path: "monitor.png"))
        let job = try NLEExportJob(project: reopened, sequenceID: seq.id, to: cwd.appending(path: "graded.mov"), options: .init(mode: .hevc))
        try await job.start()
        _ = try await job.wait()
        var sdr = doc
        sdr.sequences[0].settings.signal = .sdr8
        try check(!sdr.needsV101 && sdr.sequences[0].settings.colorSpace == "Rec.709", "SDR gate")
        let alternate = try NLEExportJob(project: sdr, sequenceID: seq.id, to: cwd.appending(path: "sdr.mp4"), options: .init(mode: .mp4))
        try await alternate.start()
        _ = try await alternate.wait()
        try check(try NLEMedia.fingerprint(input.url) == input.fingerprint, "source changed")
        print("PASS HLG timeline, two trims, negative exposure, reopen, incompatible outputs blocked, SDR monitor and separate Rec.709 delivery, source unchanged")
    }
}
