// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AVFoundation

@main enum AV4KProxy78 {
    static func main() async throws {
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path else { exit(2) }
        let cache = NLEProxyCache(directory:root.appending(path:"proxies"))
        for letter in ["A","B","C"] {
            let name = root.appending(path:letter+".mov")
            for _ in 0..<900 {
                if FileManager.default.fileExists(atPath:root.appending(path:letter+".ready").path) { break }
                try await Task.sleep(for:.seconds(1))
            }
            let json = root.appending(path:letter+".json")
            if FileManager.default.fileExists(atPath:json.path) { continue }
            let source = try await NLEImport.scan(name)
            guard source.presentationTimes.count == 4500 else {exit(3)}
            let variant = try await cache.generate(source,limit:2<<30)
            let track = try await NLEImport.restrictedAsset(variant.url).loadTracks(withMediaType:.video).first!
            let size = try await track.load(.naturalSize)
            precondition(size == CGSize(width:960,height:540))
            try JSONEncoder().encode(variant).write(to:json,options:.withoutOverwriting)
            print("PASS 4500 4K frames → 960x540 4500 proxy frames",letter,variant.url.lastPathComponent)
        }
    }
}
