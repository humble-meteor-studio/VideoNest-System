// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

@main @MainActor enum PlaybackHomeChecks {
    static func wait(_ title: String, _ condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: title, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: PlayerPreferences.startPaused)
        defaults.set(false, forKey: "sidebarRecursive")
        defaults.set(false, forKey: "reviewAdvance")
        defaults.set(true, forKey: "resumeFolder")
        let fs = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).standardizedFileURL
        let video = root.appending(path: "Videos", directoryHint: .isDirectory)
        let empty = root.appending(path: "Empty", directoryHint: .isDirectory)
        let scan = root.appending(path: "Scan", directoryHint: .isDirectory)
        let left = scan.appending(path: "Left", directoryHint: .isDirectory)
        let right = scan.appending(path: "Right", directoryHint: .isDirectory)
        for folder in [video, empty, left, right] {
            try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let a = video.appending(path: "A.mp4")
        let b = video.appending(path: "B.mp4")
        let clip = left.appending(path: "clip.mp4")
        for file in [a, b, clip, right.appending(path: "other.mp4")] { try fs.copyItem(at: input, to: file) }

        let p = Playback()
        p.player.isMuted = true
        precondition(p.isHome && !p.homePresented && p.homeReview == nil)
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let example = root.appending(path: "Example.vnedit")
        let project = try await ProjectLaunch.selection([a])
        let additional = (1...3).map { root.appending(path: "Recent-\($0).vnedit") }
        for file in additional { try store.save(project, to: file) }
        let doc = try store.save(project, to: example)
        let model = GraphiteModel()
        model.previewsHidden = false
        model.section = .studio
        await model.refresh(playback: p)
        precondition(model.primaryAction == .project(example))
        precondition(model.recent.first?.detail.contains("fps") == true)
        precondition(model.recent.first?.modified != nil && model.recent.first?.image != nil)
        precondition(model.recent.count == 4 && model.studioPoster == additional.first)
        model.section = .watch
        precondition(model.studioPoster == nil)
        model.section = .studio
        model.busy = true
        precondition(model.studioPoster == nil)
        model.busy = false
        await model.loadStudioPoster()
        precondition(model.recent.allSatisfy { $0.image != nil } && model.studioPoster == nil)
        for file in additional { try store.removeRecent(file) }
        print("PASS Studio hero plus three real recent posters, fourth scoped to idle Studio")
        model.previewsHidden = true
        await model.refresh(playback: p)
        precondition(model.recent.isEmpty && model.primaryAction == .newProject && GraphiteModel().previewsHidden)
        model.previewsHidden = false
        precondition(p.receiveFiles([example, a]) && p.pendingDrop?.actions == [.project(example), .play([a])] && p.isHome)
        p.pendingDrop = nil
        precondition(p.receiveFiles([example], droppedIn: .watch))
        try await wait("Project drop") { p.clipEditor?.sequenceEditor != nil }
        precondition(p.clipEditor?.returnsHome == true)
        p.endEditing(nil)
        try store.removeRecent(example)
        await model.refresh(playback: p)
        let original = try store.inspect(example)
        precondition(model.recent.isEmpty && original.revision == doc.revision)
        precondition(!p.receiveFiles([a, b], droppedIn: .quickEdit) && p.openError != nil && p.isHome)
        p.openError = nil
        print("PASS project preview, private mode, mixed drop choice, project routing and history removal")
        p.beginProjectLaunch(.blank)
        precondition(p.workspace == .editor && p.clipEditor?.sequenceEditor != nil && p.clipEditor?.returnsHome == true)
        p.endEditing(nil)
        precondition(p.isHome && p.workspace == .player)
        p.openFromHome(empty, action: .review)
        try await wait("Empty folder") { !p.openingFromHome }
        precondition(p.openError != nil && p.isHome && !p.reviewing)
        p.openError = nil

        precondition(p.receiveFiles([video], droppedIn: .review))
        p.cancelHomeOpen()
        try await Task.sleep(for: .milliseconds(150))
        precondition(p.isHome && !p.reviewing && !p.openingFromHome && p.queue == nil)
        precondition(p.receiveFiles([video], droppedIn: .review))
        try await wait("Start review") { p.canRate && !p.openingFromHome }
        guard p.reviewing && p.activeFile == a && p.totalVideoCount == 2 else {
            print("FAIL initial Review", p.reviewing, p.activeFile as Any, a, p.totalVideoCount, p.visibleFiles)
            exit(1)
        }
        p.rate(.keep)
        precondition(p.homeKeptVideos == [a])
        p.beginProjectLaunch(.kept(p.homeKeptVideos))
        try await wait("Import kept video") { p.clipEditor?.sequenceEditor != nil }
        precondition(p.clipEditor?.returnsHome == false)
        p.endEditing(nil)
        precondition(!p.isHome && p.reviewing && p.activeFile == a)
        do {
            _ = try await ProjectLaunch.selection([a], expectedIDs: [a: "replaced"])
            preconditionFailure("Accepted a different source at a kept path")
        } catch { }
        p.select(b)
        try await wait("Second video") { p.activeFile == b && p.canRate }
        p.togglePlaying()
        try await wait("Playback advancing") { p.player.currentTime().seconds > 0.1 }
        let queueID = p.queueID
        p.presentHome()
        let time = p.player.currentTime().seconds
        precondition(p.isHome && p.homePresented && p.isPaused)
        p.setReviewSamples(true)
        precondition(!p.quickReview.isRunning)
        p.setReviewSamples(false)
        precondition(!p.canRate && !p.canSkipReview && !p.canTrash && !p.canArchive)
        precondition(p.homeReview?.reviewed == 1 && p.homeReview?.total == 2)
        precondition(p.homeReview?.identity == ReviewStore.identity(for: b))
        model.section = .review
        await model.refresh(playback: p)
        precondition(model.review?.progress == 0.5 && model.review?.image != nil && model.primaryAction == .resumeReview)
        model.previewsHidden = true
        await model.refresh(playback: p)
        precondition(model.review == nil && model.primaryAction == .startReview)
        model.previewsHidden = false
        p.openFromHome(empty, action: .review)
        try await wait("Failed replacement") { !p.openingFromHome }
        precondition(p.openError != nil && p.homePresented && p.queueID == queueID && p.activeFile == b)
        p.openError = nil
        precondition(p.receiveFiles([scan], droppedIn: .cleanUp))
        try await wait("Duplicate setup") { p.showsDuplicates }
        precondition(p.duplicateScope.root == scan && !p.duplicateScope.recursiveList)
        let duplicates = try await p.duplicateScope.scan(includeSubfolders: true)
        precondition(duplicates.verified.count == 1)
        p.showsDuplicates = false
        precondition(p.homeDuplicateFolder == nil && p.homePresented && p.queueID == queueID && p.browser.root == video)
        precondition(p.receiveFiles([clip], droppedIn: .quickEdit))
        try await wait("Quick Edit") { p.clipEditor?.timeline != nil }
        precondition(p.clipEditor?.returnsHome == true && p.homePresented && p.queueID == queueID)
        p.endEditing(nil)
        precondition(p.homePresented && p.isPaused)
        p.openFromHome(video, action: .resume)
        precondition(!p.homePresented && p.queueID == queueID && p.activeFile == b)
        precondition(p.isPaused && abs(time - p.player.currentTime().seconds) < 0.1)
        print("PASS blank, empty, cancel, Keep to Studio, changed identity rejected, hidden samples blocked, duplicate scan across subfolders, Quick Edit, paused return")
        p.presentHome()
        precondition(p.receiveFiles([scan], droppedIn: .cleanUp))
        p.open([clip])
        try await wait("Replacement open") { p.activeFile == clip && p.phase == .ready }
        precondition(!p.isHome && !p.reviewing && !p.showsDuplicates && !p.openingFromHome)
        await p.shutdown()
        let restart = Playback()
        restart.player.isMuted = true
        precondition(restart.homeReview?.folder == video && restart.homeReview?.reviewed == 1)
        defaults.set(false, forKey: "resumeFolder")
        precondition(restart.homeReview == nil)
        defaults.set(true, forKey: "resumeFolder")
        restart.openFromHome(video, action: .resume)
        try await wait("Resume after restart") { restart.canRate }
        precondition(restart.isPaused && restart.activeFile == b && restart.reviewed == 1)
        precondition(abs(time - restart.player.currentTime().seconds) < 0.1)
        precondition(restart.homeKeptVideos == [a])
        restart.fileQuery = "does-not-match"
        restart.presentHome()
        restart.openFromHome(left, action: .review)
        try await wait("Start clean review") { restart.canRate && restart.activeFile == clip }
        precondition(restart.visibleFiles == [clip] && restart.fileQuery.isEmpty)
        restart.close()
        precondition(restart.reviews.clearHistory())
        restart.reviews.flush()
        precondition(restart.homeReview == nil)
        await restart.shutdown()
        print("PASS superseded launch, opt-in review history, paused restore after restart, history clearing")
    }
}
