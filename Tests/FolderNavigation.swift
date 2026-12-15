// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

/// Run with FolderNavigation.sh and a local MP4 clip of at least four seconds.
@main @MainActor
enum FolderNavigation {
    static func wait(_ title: String, until test: () -> Bool) async throws {
        for _ in 0..<500 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw NSError(domain: title, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults.standard
        var settings: [String: Any] = [PlayerPreferences.startPaused: false, "sidebarRecursive": false,
                                      "sidebarShowFolders": true, "sidebarShowArchive": false, "sidebarRemember": true,
                                      "sidebarAutoplay": false, "resumeFolder": false, PlayerPreferences.archiveFolder: "archive"]
        func updateSettings() {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        }
        updateSettings()
        let fm = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        func directory(_ name: String) throws -> URL {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        let first = try directory("Trip 2")
        let second = try directory("Trip 10")
        let empty = try directory("Trip 10/Empty")
        let nested = try directory("Trip 2/Day 1")
        let archive = try directory("archive")
        let hidden = try directory(".hidden")
        let package = try directory("Other.app")
        try fm.createSymbolicLink(at: first.appendingPathComponent("cycle"), withDestinationURL: root)
        func clip(_ folder: URL, _ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name + ".mp4")
            try fm.copyItem(at: input, to: url)
            return url
        }
        let a = try clip(first, "01")
        let b = try clip(first, "02")
        let c = try clip(nested, "03")
        for directory in [archive, hidden, package] { _ = try clip(directory, "skip") }
        let direct = try FolderListing.read(root, options: .current, order: .name)
        precondition(direct.folders == [first, second] && direct.media == nil)
        let deep = try FolderListing.read(root, options: .init(recursive: true), order: .name)
        precondition(deep.media?.files == [a,b,c] && deep.media?.current == a)
        let all = try FolderListing.read(root, options: .init(showArchive: true, recursive: true), order: .name)
        precondition(all.folders.contains(archive) && all.media?.files.count == 4)
        let custom = try FolderListing.read(root, options: .init(showFolders: false, recursive: true, archive: "Trip 2"), order: .name)
        precondition(custom.folders.isEmpty && custom.media?.files.count == 1)
        print("PASS natural sort, archive preference, recursion, packages, hidden and linked folders")

        let p = Playback()
        p.player.isMuted = true
        p.open([root])
        try await wait("folder-only root") { p.browser.root == root }
        precondition(p.hasSidebar && p.queue == nil && p.browser.folders == [first, second])
        let original = p.browser.revision
        let added = try directory("Trip 3")
        try await wait("live creation") { p.browser.folders == [first, added, second] }
        let renamed = root.appendingPathComponent("Trip 15", isDirectory: true)
        p.focusedFolder = added
        try fm.moveItem(at: added, to: renamed)
        try await wait("live rename") { p.browser.folders == [first, second, renamed] }
        precondition(p.browser.preview?.folders == p.browser.folders && p.markedFolder == nil)
        try fm.removeItem(at: renamed)
        try await wait("live deletion") { p.browser.folders == [first, second] }
        precondition(p.browser.revision == original && p.queue == nil && p.browser.back.isEmpty)
        print("PASS live creation, rename, natural ordering and deletion in a folder-only view")
        func visit(_ url: URL?, _ direction: FolderBrowser.Direction = .visit) async throws {
            p.browse(url, direction: direction)
            try await wait("browse") { p.browser.root == url && !p.browser.loading }
        }
        try await visit(first)
        precondition(p.browser.matches.files == [a,b] && p.queue == nil)
        p.chooseSidebarFile(a)
        // A nonzero rate may still mean the initial frame is buffering.
        // Confirm that the clock runs before measuring continuity during updates.
        try await wait("play movie") {
            p.activeFile == a && p.phase == .ready && p.player.rate > 0 &&
            p.player.timeControlStatus == .playing && p.player.currentTime().seconds > 0
        }
        p.sidebarOffset = 145
        let start = p.player.currentTime().seconds
        let item = p.player.currentItem
        let linked = p.browser.revision
        let burst = try (2...20).map { try directory("Trip 2/Day " + String($0)) }
        try await wait("batch created while playing") { p.browser.folders == [nested] + burst }
        for folder in burst { try fm.removeItem(at: folder) }
        try await wait("batch removed while playing") { p.browser.folders == [nested] }
        precondition(p.browser.revision == linked && p.sidebarOffset == 145 && p.queue?.files == [a,b])
        precondition(p.player.currentItem === item && p.player.rate > 0 && p.player.currentTime().seconds > start)
        print("PASS live folder batches during playback preserve the player, queue and navigation position")
        try await visit(p.browser.parent)
        precondition(p.markedFolder == first && p.browser.ancestors.last?.path == "/")
        try await visit(second)
        try await visit(empty)
        precondition(p.browser.matches.files.isEmpty && p.hasSidebar && p.queue?.current == a)
        try await visit(p.browser.back.last, .back)
        precondition(p.browser.root == second && p.markedFolder == empty)
        try await visit(p.browser.forward.last, .forward)
        precondition(p.browser.root == empty)
        try await visit(first)
        precondition(p.browser.preview == nil && p.browser.restored.file == a && p.browser.restored.offset == 145)
        try await visit(nested)
        precondition(!p.canTrash && !p.canArchive)
        p.showPlayingFolder()
        try await wait("return to current file") { p.browser.root == first && p.browser.preview == nil }
        precondition(p.canTrash && p.canArchive && p.activeFile == a)
        try await visit(nested)
        p.sidebarQuery = "03"
        precondition(p.browser.matches.files == [c] && p.fileQuery.isEmpty)
        let subfolder = try directory("Trip 2/Day 1/Actual")
        try await wait("live preview") { p.browser.preview?.folders == [subfolder] }
        precondition(p.sidebarQuery == "03" && p.browser.matches.files == [c] && p.activeFile == a)
        try fm.removeItem(at: subfolder)
        p.sidebarQuery = "no matches"
        precondition(p.browser.matches.files.isEmpty && p.visibleFiles == [a,b])
        p.sidebarQuery = ""
        try await wait("uninterrupted movie") { p.player.currentTime().seconds > start + 0.2 }
        precondition(item != nil && item === p.player.currentItem && p.player.rate > 0)
        print("PASS navigation, back, forward, parent, empty folder, position and uninterrupted playback")
        p.move(1)
        try await wait("arrow") { p.activeFile == b && p.phase == .ready }
        precondition(p.browser.root == nested && p.browser.matches.files == [c])
        p.chooseSidebarFile(c)
        try await wait("new folder selected") { p.activeFile == c && p.phase == .ready }
        precondition(p.queue?.files == [c])
        try await visit(first)
        precondition(p.browser.restored.file == b)
        p.browse(root)
        p.browse(second)
        try await wait("supersede") { !p.browser.loading && p.browser.root == second }
        p.browse(root.appendingPathComponent("Missing", isDirectory: true))
        try await wait("unavailable") { p.openError != nil }
        precondition(p.browser.root == second && p.activeFile == c)
        p.openError = nil
        print("PASS separate queue, file change, cancellation and unavailable folder")
        settings["sidebarAutoplay"] = true
        updateSettings()
        try await visit(first)
        try await wait("auto-play") { p.activeFile == b && p.phase == .ready }
        settings["sidebarRecursive"] = true
        updateSettings()
        try await visit(first, .refresh)
        precondition(p.browser.matches.files == [a,b,c] && p.activeFile == b)
        p.chooseSidebarFile(c)
        try await wait("nested selection") { p.queue?.files == [a,b,c] && p.activeFile == c }
        settings["sidebarRemember"] = false
        updateSettings()
        try await visit(root)
        precondition(p.browser.restored.file == nil && p.browser.restored.offset == 0)
        let stale = try directory("Trip 4")
        try await visit(empty)
        try fm.removeItem(at: stale)
        let active = try directory("Trip 10/Empty/New")
        try await wait("switch watcher") { p.browser.folders == [active] }
        try fm.removeItem(at: active)
        try await wait("no stale results") { p.browser.folders.isEmpty }
        print("PASS live preview keeps search and ignores events after navigation")
        settings["sidebarAutoplay"] = false
        settings["sidebarRecursive"] = false
        settings["sidebarShowFolders"] = false
        updateSettings()
        p.close()
        let live = try directory("Live")
        let playing = try clip(live, "Movie 2")
        let last = try clip(live, "Movie 10")
        _ = try directory("Live/Hidden by preference")
        try Data().write(to: live.appendingPathComponent("audio.m4a"))
        p.open([playing])
        try await wait("single movie") { p.activeFile == playing && p.phase == .ready && p.player.rate > 0 }
        let movieItem = p.player.currentItem
        let liveRevision = p.browser.revision
        let earlier = try clip(live, "Movie 1")
        try await wait("insert before selection") { p.visibleFiles == [earlier, playing, last] }
        precondition(p.visiblePosition == 2 && p.visibleVideoCount == 3 && p.browser.folders.isEmpty)
        p.sidebarQuery = "Movie 1"
        let other = live.appendingPathComponent("Other.mp4")
        try fm.moveItem(at: earlier, to: other)
        try await wait("live search on rename") { p.visibleFiles == [last] && p.queue?.files.contains(other) == true }
        try fm.removeItem(at: other)
        try await wait("live removal") { p.totalVideoCount == 2 }
        precondition(p.sidebarQuery == "Movie 1" && p.browser.revision == liveRevision)
        p.sidebarQuery = ""
        let renamedMovie = live.appendingPathComponent("Movie 21.mp4")
        try fm.moveItem(at: playing, to: renamedMovie)
        try await wait("follow rename") { p.activeFile == renamedMovie && p.visiblePosition == 2 }
        precondition(movieItem === p.player.currentItem && p.player.rate > 0 && p.player.currentTime().seconds > 0)
        print("PASS live videos with folders hidden, search, natural order, single-file scope and playing rename")
        p.player.pause()
        let pausedTime = p.player.currentTime()
        try await visit(empty)
        p.sidebarQuery = "Match"
        let previewClip = try clip(empty, "Match me")
        let queued = try clip(live, "Third")
        try await wait("preview and playing folder") { p.browser.matches.files == [previewClip] && p.visibleVideoCount == 3 }
        try fm.moveItem(at: renamedMovie, to: playing)
        try fm.removeItem(at: previewClip)
        try await wait("rename while browsing") { p.activeFile == playing && p.browser.preview?.media == nil }
        precondition(p.sidebarQuery == "Match" && p.player.currentItem === movieItem && p.player.rate == 0)
        precondition(abs(p.player.currentTime().seconds - pausedTime.seconds) < 0.05)
        p.showPlayingFolder()
        try await wait("return after rename") { p.browser.preview == nil && p.browser.root == live }
        p.move(1)
        try await wait("move after rename") { p.activeFile == last && p.phase == .ready }
        try fm.removeItem(at: last)
        try await wait("active deletion") { p.activeFile == queued && p.phase == .ready && p.player.rate == 0 }
        precondition(p.visibleFiles == [playing, queued])
        try fm.removeItem(at: playing)
        try fm.removeItem(at: queued)
        try await wait("now empty") { p.queue == nil && p.browser.preview?.root == live && p.phase == .empty }
        let returned = try clip(live, "Returned")
        try await wait("empty folder repopulated") { p.browser.matches.files == [returned] }
        precondition(p.hasSidebar && p.activeFile == nil)
        print("PASS concurrent preview and queue, paused rename, arrow navigation, active deletion and refill")
        settings["sidebarRecursive"] = true
        updateSettings()
        p.open([first])
        try await wait("live recursive session") { p.queue?.files == [a,b,c] && p.phase == .ready }
        try await Task.sleep(for: .milliseconds(400))
        let childFile = try clip(nested, "04")
        try await wait("recursive file added") { p.visibleFiles == [a,b,c,childFile] }
        try fm.removeItem(at: childFile)
        try await wait("recursive file removed") { p.visibleFiles == [a,b,c] }
        print("PASS live nested additions and deletions in recursive mode")
        p.setFileSort(.newest)
        let sorted = try clip(first, "00")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 120)], ofItemAtPath: sorted.path)
        try await wait("newest first") { p.visibleFiles.first == sorted && p.activeFile == a }
        p.applyFilter(SmartFilter(formats: "mp4"))
        try await wait("format filter") { p.filterProgress == nil && p.visibleFiles.count == 4 }
        let hiddenByFilter = try clip(first, "05").deletingPathExtension().appendingPathExtension("mov")
        try fm.moveItem(at: first.appendingPathComponent("05.mp4"), to: hiddenByFilter)
        try await wait("filter applied to incoming file") { p.totalVideoCount == 5 && p.visibleVideoCount == 4 }
        let shown = try clip(first, "06")
        try await wait("matching addition") { p.visibleFiles.contains(shown) && !p.visibleFiles.contains(hiddenByFilter) }
        p.clearAllFilters()
        p.archiveCurrent()
        try await wait("archive") { !p.visibleFiles.contains(a) && p.canUndoTrash }
        p.undoTrash()
        try await wait("restore after watch") { p.activeFile == a && p.phase == .ready }
        try await Task.sleep(for: .milliseconds(500))
        precondition(p.visibleFiles.count == 6 && p.visibleFiles.count(where: { $0 == a }) == 1)
        print("PASS live date sort, smart filter, archive and undo")
        p.browse(first)
        await p.shutdown()
        try await Task.sleep(for: .milliseconds(100))
        precondition(p.queue == nil && !p.hasSidebar)
        print("PASS opt-in auto-play, recursive selection, disabled memory and closing")
    }
}
