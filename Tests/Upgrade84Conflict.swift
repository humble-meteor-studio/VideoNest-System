// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main enum Upgrade84Conflict {
    struct Issue: Error { let message: String }

    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error); exit(1) }
    }

    static func exercise() async throws {
        let cwd = URL.currentDirectory().resolvingSymlinksInPath()
        let root = cwd.deletingLastPathComponent()
        let profile = cwd.appending(path: "profile")
        let destination = root.appending(path: "Queued.mp4")
        guard root.lastPathComponent.hasPrefix("vn-production-upgrade."),
              ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path,
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == cwd.appending(path: "home").path,
              profile.resolvingSymlinksInPath().path == profile.path,
              destination.resolvingSymlinksInPath().path == destination.path else {
            throw Issue(message: "Unsafe test folder")
        }
        let bytes = try Data(contentsOf: destination)
        let q = NLEExportQueue(directory: profile)
        let state = try await q.snapshot()
        guard state.paused, state.rows.count == 1, !state.rows[0].done, state.rows[0].destination == destination else {
            throw Issue(message: "Unexpected restored queue")
        }
        try await q.resume()
        for _ in 0..<200 {
            let current = try await q.snapshot()
            if current.current == nil, current.paused, current.error != nil {
                let receipts = try await q.deliveries()
                guard !current.rows[0].done, receipts.isEmpty,
                      current.error == NLEExportQueue.Failure.uncertain(destination.lastPathComponent).errorDescription,
                      try Data(contentsOf: destination) == bytes else {
                    throw Issue(message: "Existing export changed or credited to restored job")
                }
                print("PASS restored queue stopped at occupied destination, no overwrite or false receipt")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Issue(message: "Expected occupied destination warning")
    }
}
