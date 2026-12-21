// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore
@main enum ImportClient79 {
    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL, profile = cwd.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { exit(2) }
        let folders = try FileManager.default.contentsOfDirectory(at:profile.appending(path:"Client Reviews"),includingPropertiesForKeys:nil)
        let names = folders.compactMap { $0.lastPathComponent }.filter { $0.count==73 }
        precondition(names.count==1)
        let db = StudioReview79(directory:profile,project:UUID(uuidString:String(names[0].prefix(36)))!,sequence:UUID(uuidString:String(names[0].suffix(36)))!)
        let store = try await db.load()
        let packet = try await StudioReview79.incoming(cwd.appending(path:"browser.json"))
        var cut = store.versions[0]
        try cut.merge(packet)
        _ = try await store.save(cut)
        let loaded = try await db.load()
        precondition(loaded.versions[0].notes.count==2 && loaded.versions[0].notes[1].ms==160)
        print("PASS JSON from WebKit → correct review ID → reopened editor ledger at 160 ms")
    }
}
