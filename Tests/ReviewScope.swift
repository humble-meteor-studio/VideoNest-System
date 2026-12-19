// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

@main @MainActor enum ReviewScopeChecks {
    static func wait(_ title: String, _ test: () -> Bool) async throws {
        for _ in 0..<600 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: title, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true,
            "sidebarRecursive": false, "resumeFolder": false], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let request = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try fm.createDirectory(at: request, withIntermediateDirectories: false)
        let root = request.standardizedFileURL
        let a = root.appendingPathComponent("A.mp4")
        let b = root.appendingPathComponent("B.mp4")
        for file in [a, b] { try fm.copyItem(at: input, to: file) }
        let c = root.appendingPathComponent("C.mp4")
        try fm.copyItem(at:input,to:c)
        let r = Playback()
        r.player.isMuted = true
        r.open([a])
        try await wait("ready") { r.phase == .ready && r.visibleFiles.count == 3 }
        var filter = SmartFilter()
        filter.width.minimum = "400"
        r.applyFilter(filter)
        try await wait("filter") { r.filterProgress == nil && r.visibleFiles.count == 3 }
        let small=input.deletingLastPathComponent().appendingPathComponent("small.mp4")
        _ = try fm.replaceItemAt(b,withItemAt:small)
        try await wait("replacement") { r.visibleFiles == [a,c] }
        print("Same path changed width 480 to 320. Filter >=400, matches",r.visibleFiles.count)
        r.clearAllFilters()
        r.startReview()
        try await wait("review") { r.canRate }
        for item in [a,b,c] { print("Set again", r.reviews.setStatus(.again,for:item)) }
        r.endReview()
        r.startReview(.again)
        try await wait("review again") { r.canRate && r.visibleFiles.count == 3 }
        try await Task.sleep(for:.milliseconds(500))
        UserDefaults.standard.removeVolatileDomain(forName:UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(["resumeFolder":true], forName:UserDefaults.argumentDomain)
        r.saveSession()
        print("Review Again visible",r.visibleFiles.count,"ended",r.reviewPassEnded,"remaining",r.reviews.session(for:root)?.remaining ?? -1)
        precondition(r.reviews.session(for:root)?.remaining == 3)
        r.close()
        var sizeFilter=SmartFilter()
        sizeFilter.size.minimum="0.001"
        for name in ["test.mkv","test.mp4","alt.mov"] {
            let item=input.deletingLastPathComponent().appendingPathComponent(name)
            let media = Playback()
            media.player.isMuted = true
            media.open([item],expandSingle:false)
            for _ in 0..<300 {
                if media.phase == .ready { break }
                if case .failed = media.phase { break }
                try await Task.sleep(for:.milliseconds(20))
            }
            print(name, "actual open", media.phase)
            media.close()
            let size=await sizeFilter.select(from:[item]) { _ in }
            precondition(size == Set([item]))
            let asset=AVURLAsset(url:item)
            let tracks=(try? await asset.loadTracks(withMediaType:.audio)) ?? []
            var flags:[Bool]=[]
            for track in tracks { flags.append(try await track.load(.isPlayable)) }
            let valid = try? await SystemPlaybackEngine.validate(asset,audioOnly:false)
            print(name,"size filter",size?.count ?? -1,"playable audio tracks",flags,"native validate",valid != nil)
        }
    }
}
