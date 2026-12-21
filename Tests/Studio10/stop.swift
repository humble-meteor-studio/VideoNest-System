// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum QueueStop90 {
    enum Failure:Error { case failed(String) }
    static func main() async {
        do { try await exercise() }
        catch { print("FAIL",error,error.localizedDescription); exit(1) }
    }
    static func exercise() async throws {
        let root = URL.currentDirectory().standardizedFileURL, profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { throw Failure.failed("profile") }
        let doc = try NLEDocumentStore(directory:profile).inspect(URL(fileURLWithPath:CommandLine.arguments[1]))
        var edit = doc.project
        edit.sequences[0].marks.append(.init(anchor:.sequence,start:0,end:NLETime.scale,text:"Återställning",isTitle:true,subtitle:true))
        let seq = edit.sequences.first { $0.id == edit.activeSequenceID }!
        let q = NLEExportQueue(directory:profile)
        try await q.pause()
        let movie = root.appending(path:"Movie.mp4"), text = root.appending(path:"Text.srt")
        let m = try NLEExportJob(project:edit,sequenceID:seq.id,to:movie,options:.init(mode:.mp4))
        let s = try NLEExportJob(project:edit,sequenceID:seq.id,to:text,options:.init(sidecar:true,mode:.audio))
        // Each of these files fits on its own with 1 MB headroom.
        // On this fixture their combined estimate will not fit.
        let film = try NLEExportJob(project:edit,sequenceID:seq.id,to:root.appending(path:"Second.mp4"),options:.init(mode:.mp4))
        let estimate = NLEExportOptions(mode:.mp4).estimatedBytes(seconds:Double(seq.duration)/Double(NLETime.scale),format:seq.settings,hasAudio:true)
        let capacity = NLEExportOptions.requiredSpace(estimate:estimate)
        let small = NLEExportQueue(directory:root.appending(path:"limited"),freeBytes:{_ in capacity})
        try await small.pause()
        do {
            try await small.enqueueTogether([m,film],checkingCapacity:true)
            throw Failure.failed("insufficient aggregate space accepted")
        } catch NLEExportQueue.Failure.space {}
        guard try await small.snapshot().rows.isEmpty else { throw Failure.failed("partial queue") }
        print("PASS aggregate capacity blocked set atomically")
        let revision = try NLEExportQueue.editID(edit,seq)
        try await q.enqueueTogether([s,m],checkingCapacity:true)
        try await q.resume()
        var interrupted = false
        for _ in 0..<600 {
            let state = try await q.snapshot()
            if state.current == state.rows.last?.id && state.rows[0].done {
                try await q.stop()
                interrupted = true
                break
            }
            if state.error != nil { throw Failure.failed(state.error!) }
            try await Task.sleep(for:.milliseconds(5))
        }
        guard interrupted else { throw Failure.failed("no cancellation") }
        for _ in 0..<300 {
            if try await q.snapshot().current == nil { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        let receipts = try await q.deliveries(for:edit.id)
        guard receipts.count == 1,receipts[0].url==text,try await receipts[0].verify(),
              !FileManager.default.fileExists(atPath:movie.path) else { throw Failure.failed("partial movie") }
        guard await q.studioStatus(projectID:edit.id,sequenceID:seq.id,revision:revision) == .failed else { throw Failure.failed("false completion") }
        print("PASS cancelled movie absent, only SRT has receipt, stopped status")
        let reopened = NLEExportQueue(directory:profile)
        try await reopened.resume()
        for _ in 0..<600 {
            let state = try await reopened.snapshot()
            if state.current == nil, state.rows.allSatisfy(\.done) { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        let done = try await reopened.deliveries()
        guard done.count == 2, try await receipts[0].verify(),done.contains(where:{$0.id == receipts[0].id}) else { throw Failure.failed("retry") }
        for item in done {
            guard try await item.verify(),try NLEExportQueue.editID(edit,seq)==item.revision else { throw Failure.failed("bad receipt") }
        }
        guard await reopened.studioStatus(projectID:edit.id,sequenceID:seq.id,revision:revision) == .verified else { throw Failure.failed("missing completion") }
        print("PASS resumed movie only, first receipt & file intact, current revision")
    }
}
