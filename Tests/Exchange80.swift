// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main enum Exchange80 {
    struct Failure: Error { let message: String }
    static func check(_ result: Bool, _ why: String) throws {
        if !result { throw Failure(message: why) }
    }
    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL, env = ProcessInfo.processInfo.environment
        guard env["VIDEONEST_REGRESSION_DIR"] == cwd.appending(path: "profile").path,
              env["CFFIXED_USER_HOME"] == cwd.appending(path: "home").path else { exit(2) }
        let bytes = try Data(contentsOf: cwd.appending(path: "Restart.vnedit"))
        var p = try NLEDocument.decode(NLEDocument.unpack(bytes).current).project
        for i in p.sources.indices {
            p.sources[i].url = cwd.appending(path: p.sources[i].url.lastPathComponent)
        }
        let seq = p.sequences[1], fm = FileManager.default
        for format in [SequenceExchange.otio, .fcpxml] {
            let folder = cwd.appending(path: format.rawValue, directoryHint: .isDirectory)
            let simple = try format.prepare(p, sequenceID: seq.id)
            try check(try format.read(simple.data).count == 4 && simple.report.contains("GAPS"), "original fallback")
            let review = try await format.review(p, sequenceID: seq.id, render: true)
            try check(review.segments.count == 1 && review.report.contains("B2.mov")
                      && review.report.contains("V1") && review.report.contains("00:00:04:01")
                      && review.report.contains("retime / drift") && review.report.contains("Segment-0001.mov"), "affected cut")
            try await format.exportRendered(p, sequenceID: seq.id, to: folder, movie: false)
            let file = folder.appending(path: "Timeline." + format.rawValue)
            let draft = try await SequenceExchange.load(file)
            try check(draft.count == 5 && draft.sequence.duration == seq.duration, "cut count or timeline duration")
            var back = try draft.project()
            for i in back.sources.indices {
                let shell = back.sources[i]
                back.sources[i] = try await SequenceExchange.resolve(shell, at: shell.url, tracks: draft.sequence.tracks)
            }
            try check(back.sources.contains { $0.url == folder.appending(path: "Segment-0001.mov") }, "path after rename")
            let restored = back.sequences[0]
            for (row,copy) in zip(seq.tracks,restored.tracks) {
                try check(row.kind == copy.kind && row.clips.count == copy.clips.count, "lane")
                for (a,b) in zip(row.clips,copy.clips) {
                    try check(a.start == b.start && a.end == b.end && b.sourceOut-b.sourceIn == a.duration, "edge")
                }
            }
            try await NLEWriter.write(back, sequenceID: restored.id, to: folder.appending(path: "Restart.mov"))
            let before = try Data(contentsOf: file)
            do { try await format.exportRendered(p, sequenceID: seq.id, to: folder, movie: false); fatalError("overwrite") }
            catch is SequenceExchange.Issue {}
            try check(try Data(contentsOf: file) == before, "changed timeline")
            print("PASS",format.rawValue,"4 cuts + 1 gap → 5 cuts, exact edges, relink, re-render and conflict")
        }
        var audio = seq.tracks[1].clips[0]
        audio.duration = NLETime.scale
        audio.sourceOut = NLETime.scale
        audio.audio = .init(role: .voice, offset: NLETime.scale/5)
        let short = NLESequence(name:"offset", settings:seq.settings, tracks:[.init(name:"Voice",kind:.audio,clips:[audio])])
        let small = NLEProject(sources:p.sources,sequences:[short])
        let dir = cwd.appending(path:"Voice", directoryHint:.isDirectory)
        try await SequenceExchange.otio.exportRendered(small, sequenceID:short.id, to:dir, movie:false)
        let voice = try await SequenceExchange.load(dir.appending(path:"Timeline.otio"))
        try check(voice.count == 1 && voice.sequence.tracks[0].clips[0].audio?.role == .voice, "offset audio role")
        let cancelDir = cwd.appending(path:"Stopped", directoryHint:.isDirectory)
        let cancel = Task { try await SequenceExchange.otio.exportRendered(p,sequenceID:seq.id,to:cancelDir,movie:false) }
        for _ in 0..<500 {
            if try fm.contentsOfDirectory(atPath:cwd.path).contains(where: { $0.hasSuffix(".staging") }) { break }
            try await Task.sleep(for:.milliseconds(1))
        }
        cancel.cancel()
        do { try await cancel.value; fatalError("ignored cancellation") } catch is CancellationError {}
        try check(try !fm.contentsOfDirectory(atPath:cwd.path).contains(where: { $0.hasSuffix(".staging") || $0 == "Stopped" }), "residue")
        print("PASS alternate offset audio at timeline end, role, cancellation, no partial transfer")
    }
}
