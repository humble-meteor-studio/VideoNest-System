// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import AppKit

// Check model state and the selected AV item, independently of window focus.
@main @MainActor enum PlayerReturn {
    struct Failure: Error { let message: String }
    static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw Failure(message: label)
    }

    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(["startPaused": true, "resumeFolder": false,
            "sidebarRecursive": false, "reviewAdvance": false], forName: UserDefaults.argumentDomain)
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else {
            throw Failure(message: "missing private profile")
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let files = try (1...24).map { n in
            let file = root.appendingPathComponent(String(format: "Trip %02d.mp4", n))
            try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: file)
            return file
        }
        let excluded = root.appendingPathComponent("Other.mp4")
        try fm.copyItem(at: files[0], to: excluded)
        let movie = files[12]
        let sidecar = movie.deletingPathExtension().appendingPathExtension("srt")
        try "1\n00:00:00,000 --> 00:00:05,000\nSubtitle test\n".write(to: sidecar, atomically: true, encoding: .utf8)
        let p = Playback()
        p.player.isMuted = true
        p.open([movie])
        do { try await wait("media") {
            p.canEditVideo && p.activeFile == movie && p.audioTracks.options.count == 2 &&
            p.subtitles.options.contains { $0.id.supportsDelay } && p.totalVideoCount == 25
        } } catch {
            print("Media expected", movie, "actual", p.activeFile as Any, p.phase, p.canEditVideo, p.audioTracks.options.count,
                  p.subtitles.options.map(\.id), p.totalVideoCount, p.openError as Any)
            throw error
        }
        let queue = p.queue?.files
        let queueID = p.queueID
        p.player.volume = 0.35
        p.audioTracks.select(1)
        guard let subtitle = p.subtitles.options.first(where: { $0.id.supportsDelay })?.id,
              case let .external(url) = subtitle, url.resolvingSymlinksInPath() == sidecar.resolvingSymlinksInPath() else {
            throw Failure(message: "wrong subtitle file")
        }
        p.subtitles.select(subtitle)
        p.fileQuery = "Trip"
        let filter = SmartFilter(formats: "mp4")
        p.applyFilter(filter)
        try await wait("filter") { p.filterProgress == nil && p.visibleFiles == files }
        p.sidebarOffset = 192
        PlayerTransport(playback: p).seek(to: 2)
        try await wait("initial selection") {
            abs(p.player.currentTime().seconds - 2) <= 0.05 && p.subtitles.text.contains("Subtitle test")
        }
        guard let item = p.player.currentItem else { throw Failure(message: "no AV item") }
        let state = p.visualState
        func checkState(_ step: String) throws {
            guard p.queueID == queueID, p.queue?.files == queue, p.visibleFiles == files, p.activeFile == movie,
                  p.visiblePosition == 13, p.player.currentItem === item, abs(p.player.currentTime().seconds - 2) <= 0.05,
                  p.player.volume == 0.35, p.audioTracks.selection == 1, p.subtitles.selection == subtitle,
                  p.subtitles.text.contains("Subtitle test"), p.currentFilter == filter, p.fileQuery == "Trip",
                  p.sidebarOffset == 192, state.selected == movie, state.offset == 315 else {
                print("Observed", p.activeFile?.lastPathComponent ?? "-", p.visiblePosition ?? -1,
                      p.player.currentTime().seconds, p.audioTracks.selection ?? -1, p.sidebarOffset, state.offset)
                throw Failure(message: "state at " + step)
            }
        }
        func edit() async throws {
            p.beginEditing()
            guard p.workspace == .editor, let editor = p.clipEditor else { throw Failure(message: "edit") }
            editor.player.isMuted = true
            try await wait("editor preview") {
                editor.error != nil || (editor.busy == nil && editor.timeline != nil && editor.player.currentItem?.status == .readyToPlay)
            }
            if let error = editor.error { throw Failure(message: error) }
        }
        for i in 1...3 {
            p.enterWorkspace(.visual)
            try await wait("review") { p.workspace == .visual && p.reviewing && !p.preparingReviews }
            state.restore(p.visibleFiles, session: p.queueID, active: p.activeFile)
            if i == 1 { state.choose(movie, in: p.visibleFiles); state.offset = 315 }
            try checkState("Visual Review")
            #if VN_SCENE_RETURN
            if i == 1 {
                p.addToEdit(url: movie, seconds: 2)
                guard p.showsSceneShelf else { throw Failure(message: "missing scene shelf") }
                var shelf = p.sceneCollection
                _ = try shelf.add(url: movie, start: 1.0, end: 3.0, name: "Review")
                p.openCollectedProject(try await shelf.makeProject())
                try await wait("visual to Precision") {
                    p.workspace == .editor && p.clipEditor?.sequenceEditor?.player.frame != nil
                }
                p.endEditing(nil)
                guard p.workspace == .visual else { throw Failure(message: "lost Visual Review") }
                try checkState("collection return")
                print("PASS Visual Review → Scene Collection → Precision → Visual Review")
            }
            #endif
            p.inspectVisual(movie, seconds: nil)
            try await wait("Player") { p.canEditVideo && p.workspace == .player }
            try checkState("inspect")
            try await edit()
            p.endEditing(nil)
            try await wait("return") { p.workspace == .player && p.clipEditor == nil && p.canEditVideo }
            try checkState("Edit return")
            print("PASS cycle", i, "queue 25, selection 13/24, 2 s, volume, track 2, SRT, query, filter and both stored offsets")
        }
        // Simulate the app's display gate until a frame from the replacement is available.
        try await edit()
        p.displayReady = false
        try fm.removeItem(at: movie)
        try await wait("active removed during Edit") { p.activeFile == files[13] && p.visiblePosition == 13 }
        p.endEditing(nil)
        try await wait("replacement") { p.phase == .ready && p.player.currentItem?.status == .readyToPlay }
        guard !p.canArchive, !p.canTrash, !p.canRate, p.player.rate == 0, p.activeFile == files[13],
              let replacement = p.player.currentItem, replacement !== item else { throw Failure(message: "unsafe file action") }
        let output = FrameExport.output()
        replacement.add(output)
        try await wait("replacement frame") {
            let t = replacement.currentTime()
            return t.isNumeric && output.hasNewPixelBuffer(forItemTime: t) &&
                output.pixelBufferAndDisplayTime(forItemTime: t).pixelBuffer != nil
        }
        replacement.remove(output)
        p.displayReady = true
        try await wait("actions after ready") { p.canArchive && p.canRate }
        print("PASS removal in Edit, next file selected and paused, actions gated until simulated display-ready after AV frame")
        await p.shutdown()
        print("PASS completed PlayerEntryReturn")
    }
}
