// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum Compatibility90 {
    enum Failure:Error { case unexpected }
    static func main() async throws {
        let root = URL.currentDirectory().standardizedFileURL, profile = root.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { throw Failure.unexpected }
        let store = NLEDocumentStore(directory:profile)
        let q = NLEExportQueue(directory:profile)
        try await q.pause()
        let old = try store.inspect(URL(fileURLWithPath:CommandLine.arguments[1]))
        let new = URL(fileURLWithPath:CommandLine.arguments[2])
        #if READER61
        do {
            _ = try store.inspect(new)
            throw Failure.unexpected
        } catch NLEDocument.Failure.version {
            print("PASS 61 rejected Studio format")
        }
        let id = old.project.sequences[0].id
        let job = try NLEExportJob(project:old.project,sequenceID:id,to:root.appending(path:"Legacy.mp4"),options:.init(mode:.mp4))
        _ = try await q.enqueue(job)
        print("PASS 61 saved pending queue")
        #else
        _ = try store.inspect(new)
        let rows = try await q.snapshot().rows
        guard rows.count == 1, rows[0].destination.lastPathComponent == "Legacy.mp4", !rows[0].done, !old.project.sources.isEmpty else { throw Failure.unexpected }
        print("PASS 63 read 61 project + pending queue + new project")
        #endif
    }
}
