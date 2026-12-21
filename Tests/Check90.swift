// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum Check90 {
    enum Failure:Error { case failed(String) }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL",error,error.localizedDescription); exit(1) }
    }
    static func exercise() async throws {
        let root = URL.currentDirectory().standardizedFileURL, profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { throw Failure.failed("profile") }
        let doc = try NLEDocumentStore(directory:profile).inspect(URL(fileURLWithPath:CommandLine.arguments[1]))
        let edit = doc.project
        let seq = edit.sequences[0]
        var probe = StudioCheck.Input(project:edit,index:0,span:0..<seq.duration,settings:seq.settings,mode:.mp4,destination:nil,offline:[])
        let cache = StudioCheck.Cache()
        let cancel = Task { [probe] in try await StudioCheck.run(probe,cache:cache) }
        cancel.cancel()
        do { _ = try await cancel.value; throw Failure.failed("cancellation") } catch is CancellationError {}
        func verify(_ input:StudioCheck.Input,_ audio:Int,_ video:Int) async throws {
            let report = try await StudioCheck.run(input,cache:cache)
            let a = await cache.audioRuns, v = await cache.pictureRuns
            print("measurements",a,"samples",v, report.notes)
            guard !report.findings.contains(where:{$0.blocking}), a == audio, v == video else { throw Failure.failed("cache miss") }
        }
        try await verify(probe,1,1)
        probe.destination = root.appending(path:"Movie.mp4")
        try await verify(probe,1,1)
        probe.settings.width = 180
        probe.settings.height = 320
        try await verify(probe,1,2)
        probe.project.sequences[0].audioGroups = [.dialogue:.init(db:-2), .music:.init(db:-1)]
        try await verify(probe,2,2)
        let a = try NLEExportQueue.editID(probe.project,probe.seq)
        probe.project.sequences[0].audioGroups = [.music:.init(db:-1), .dialogue:.init(db:-2)]
        let b = try NLEExportQueue.editID(probe.project,probe.seq)
        guard a == b else { throw Failure.failed("unstable signature") }
        print("PASS P05 R04 cancellation, destination-only, dimensions-only, mix-only, canonical revision")
        var withFX = seq
        withFX.audioGroups = [.music:.init()]
        let u = NLETime.scale
        let sources = NLEExportJob.SourceMap(withFX,sources:edit.sources,audioOnly:true).sources(in:[u..<(2*u)])
        guard sources.count == 2 else { throw Failure.failed("missed pre-roll") }
        probe.project.sequences[0] = withFX
        probe.span = u..<(2*u)
        probe.mode = .audio
        probe.offline = [seq.tracks[0].clips[0].sourceID]
        let bad = try await StudioCheck.run(probe,cache:cache)
        guard bad.findings.contains(where:{$0.blocking}) else { throw Failure.failed("missing pre-roll accepted") }
        print("PASS R12 offline preceding audio blocks delivery")
    }
}
