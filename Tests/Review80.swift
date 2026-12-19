// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CryptoKit
import SwiftUI
import AppKit
@testable import PlayerCore

@main @MainActor enum Review80 {
    struct Issue: Error { let message: String }
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
    static let files = ["A/Intervju.mov", "B/Sjö.mov", "C/Sjö.mov", "B/Brygga.mov"].map { root.appending(path: $0) }
    static let cuts = [(0, 50, 124, "Fråga"), (1, 0, 49, "Vatten"), (0, 250, 349, "Svar"),
                       (2, 25, 74, "Kväll"), (3, 0, 24, "Brygga")]
    static func wait(_ title: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: title)
    }
    static func check(_ condition: Bool, _ title: String) throws {
        if !condition { throw Issue(message: title) }
    }
    static func image<V: View>(_ name: String, _ view: V, _ size: CGSize? = nil) async throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        let panel = NSPanel(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size ?? host.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        try await Task.sleep(for: .milliseconds(750))
        panel.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Issue(message: name) }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let bytes = rep.representation(using: .png, properties: [:]) else { throw Issue(message: name) }
        try bytes.write(to: root.appending(path: name + ".png"), options: .withoutOverwriting)
        print("Rendered", name, host.bounds.size)
    }

    static func main() async {
        do { try await exercise() }
        catch { print("FAIL", error); exit(1) }
    }
    static func exercise() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.set(true, forKey: PlayerPreferences.startPaused)
        UserDefaults.standard.set(true, forKey: ProjectSetupModel.skipKey)
        UserDefaults.standard.set(false, forKey: "reviewAdvance")
        guard ReviewStore.storageDirectory.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { throw Issue(message: "Profile") }
        let home = GraphiteModel()
        for section in [HomeSection.watch, .review, .studio] {
            home.section = section
            try await image("Home-" + section.rawValue, GraphiteHome(model: home, targeted: false) { _ in },
                            CGSize(width: 860, height: 620))
        }
        try await selection()
        try await intervals()
        for name in ["NTSC", "VFR"] { try await timing(name) }
    }

    static func selection() async throws {
        let p = Playback()
        defer { p.close() }
        p.player.isMuted = true
        let movies = Array(files.prefix(3)), doc = root.appending(path: "Example.vnedit")
        let folder = root.appending(path: "Selection", directoryHint: .isDirectory)
        try check(HomeDropPlan(movies, section: .watch).preview == "Play 3 Videos", "Watch preview")
        try check(HomeDropPlan([folder], section: .cleanUp).actions == [.duplicates(folder)], "Clean Up")
        try check(HomeDropPlan([doc], section: .review).actions == [.project(doc)], "Project")
        try check(HomeDropPlan(movies, section: .studio).preview == "Create Project with 3 Videos…", "Studio preview")
        try check(p.receiveFiles(movies, droppedIn: .studio) && p.projectSetup?.media == movies && p.isHome, "Drop routing")
        p.projectSetup?.cancel()
        try check(p.receiveFiles([doc] + movies, droppedIn: .studio) && p.pendingDrop?.actions == [.project(doc), .setup(movies)], "Mixed")
        p.pendingDrop = nil
        let unsupported = root.appending(path: "README.md")
        try check(!p.receiveFiles([unsupported], droppedIn: .studio) && p.openError != nil && p.isHome, "Reject unknown")
        p.openError = nil
        let partial = HomeDropPlan(movies + [unsupported], section: .studio)
        try check(partial.rejected == [unsupported] && partial.actions == [.setup(movies)], "Partial")
        print("PASS U06 drop planner · 3 Watch, 3 Studio, Clean Up, single project, mixed choice, unsupported and partial. Actual Studio prefill and cancel with skip-next.")
        p.openFromHome(folder, action: .review)
        try await wait("Review load") { p.canRate && !p.openingFromHome && p.visibleFiles.count == 8 }
        let all = p.visibleFiles
        for file in all {
            guard let id = p.reviews.cachedID(for: file), p.visualRate(.keep, file: file, expectedID: id) else {
                throw Issue(message: "Rating " + file.path)
            }
        }
        p.fileQuery = "both"
        let snapshot = p.keptSnapshot
        try check(snapshot.selection == all && snapshot.visible == Array(all.prefix(5)), "5 of 8 visible")
        let withCamera = KeptProposal(selection: all, visible: snapshot.visible, cameras: 1, ids: snapshot.ids)
        try check(withCamera.summary.contains("9 Keep") && withCamera.hidden == 3 && withCamera.summary.contains("1 excluded 360°"), "Camera count")
        print("PASS U04 real 8 Keep, 5 visible, 3 hidden, synthetic 360 count injected in proposal ·", withCamera.summary)
        p.requestProject(kept: snapshot.visible, visibleOnly: true)
        guard let setup = p.projectSetup else { throw Issue(message: "Review setup") }
        setup.location = root
        setup.setMode(.automatic)
        setup.resolveMismatch = { _, _ in true }
        setup.name = "Review Five"
        try await wait("Inspection") { !setup.loading }
        try check(setup.media == snapshot.visible, "Order")
        try await image("Five", ProjectSetupView(model: setup))
        p.fileQuery = "alt"
        try check(p.keptSnapshot.visible.count == 5 && p.keptSnapshot.visible != snapshot.visible, "Swap")
        setup.create()
        try check(setup.error?.contains("Removed 1") == true && setup.error?.contains("Added 1") == true && !setup.busy, "F04 blocked")
        print("PASS F04", setup.error ?? "")
        p.fileQuery = "none"
        setup.create()
        try check(setup.error?.contains("No eligible") == true && !setup.busy, "Empty blocked")
        setup.cancel()
        try check(p.fileQuery == "none" && p.reviewing && p.projectSetup == nil, "Cancel")
        p.fileQuery = "both"
        let active = p.activeFile
        p.requestProject(kept: snapshot.visible, visibleOnly: true)
        guard let confirmed = p.projectSetup else { throw Issue(message: "Repeat setup") }
        confirmed.location = root
        confirmed.setMode(.automatic)
        confirmed.resolveMismatch = { _, _ in true }
        confirmed.name = "Confirmed Five"
        try await wait("Inspection") { !confirmed.loading }
        confirmed.create()
        try await wait("Creation") { !confirmed.busy }
        try check(p.clipEditor?.sequenceEditor?.project.sources.map(\.url) == snapshot.visible, confirmed.error ?? "Import")
        guard let editor = p.clipEditor?.sequenceEditor,
              let first = editor.sequence.tracks.first(where: { $0.kind == .audio })?.clips.first else {
            throw Issue(message: "Expected linked audio")
        }
        try await wait("ready for audio") { editor.ready && editor.busy == nil }
        var mix = NLEAudioSettings()
        mix.pan = 0.25
        editor.audioDrafts.set(mix, for: first, in: editor.sequence.id)
        try check(editor.audioSaveNote != nil && editor.applyAudio(editor.audioDrafts.targets), "apply audition")
        editor.save(asNew: false)
        try await wait("save audio") { editor.busy == nil }
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let reopened = try store.open(root.appending(path: "Confirmed Five.vnedit")).project
        let seq = reopened.sequences[0]
        try check(seq.tracks.first(where: { $0.kind == .audio })?.clips.first?.audio == mix &&
                  reopened.sources.map(\.url) == snapshot.visible, "mix persisted for five visible clips")
        let destination = root.appending(path: "Five.mov")
        let queue = NLEExportQueue(directory: root.appending(path: "isolated-queue"))
        let job = try NLEExportJob(project: reopened, sequenceID: seq.id, to: destination)
        try await queue.pause()
        try await queue.enqueue(job)
        try await queue.resume()
        var delivered = false
        for _ in 0..<1200 {
            let state = try await queue.snapshot()
            if let error = state.error { throw Issue(message: error) }
            if state.rows.first?.done == true { delivered = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try check(delivered, "review export timeout")
        let result = try await NLEImport.scan(destination)
        try check(abs(result.duration - seq.duration) <= NLETime.scale / 25, "Review delivery duration")
        print("PASS Review → Studio → audio → save → reopen → queue → delivery on the same project")
        p.endEditing(nil)
        try check(p.activeFile == active && p.fileQuery == "both" && p.keptSnapshot.visible == snapshot.visible, "Return")
        print("PASS U04 imported same ordered five, returned to same Review, active source and query", snapshot.visible.map(\.lastPathComponent))
    }

    static func verify(_ project: NLEProject, _ stage: String) throws {
        let seq = project.sequences[0], tick = NLETime.scale / 25
        let pictures = seq.tracks[0].clips, audio = seq.tracks.first { $0.kind == .audio }!.clips
        try check(project.sources.count == 4 && pictures.count == 5 && audio.count == 5 && seq.duration == 300*tick, stage)
        var cursor: Int64 = 0
        for (i, cut) in cuts.enumerated() {
            let item = pictures[i]
            try check(item.name == cut.3 && item.start == cursor && item.linkID != nil && item.linkID == audio[i].linkID, stage+" links")
            try check(item.reviewRange?.first == cut.1 && item.reviewRange?.last == cut.2 && audio[i].reviewRange == item.reviewRange, stage+" metadata")
            for frame in cut.1...cut.2 {
                let shot = try NLEShot(project: project, selection: [item.id], at: cursor, generation: 1, replacing: false)
                try check(shot.original.url == files[cut.0] && (try shot.matchedTime()) == Int64(frame)*tick, stage+" Match Frame")
                cursor += tick
            }
        }
        print("PASS U13", stage, "· 4 sources, 5 linked A/V intervals, 300 frames, 12.000 s, all 300 Match Frame results correct")
    }

    static func intervals() async throws {
        let directory = ReviewStore.storageDirectory
        var scenes = SceneCollection()
        for (i, first, last, name) in cuts {
            let file = files[i], frames = try await SceneFrames.read(file)
            let range = try frames.range(first: first, last: last)
            try check((try? frames.range(first: last, last: first)) == nil, "Reversed interval")
            try scenes.setRange(range, url: file, name: name, fingerprint: NLEMedia.fingerprint(file))
        }
        try scenes.save(directory: directory)
        let before = scenes
        try scenes.move(scenes.scenes[0].id, to: 4)
        let moved = scenes
        try scenes.save(directory: directory)
        try scenes.restore(before)
        try scenes.save(directory: directory)
        try check(scenes.scenes == before.scenes, "Undo")
        try scenes.restore(moved)
        try check(scenes.scenes == moved.scenes, "Redo")
        try scenes.restore(before)
        try scenes.save(directory: directory)
        scenes = try SceneCollection.load(directory: directory)
        try check(scenes.scenes == before.scenes, "Reopen collection")
        let removed = try scenes.skipping([scenes.scenes[0].id])
        try check(removed.scenes[1].name == "Svar" && scenes.scenes.count == 5, "Sibling")
        let graph = try await scenes.makeProject()
        try verify(graph, "Review graph")
        let playback = Playback()
        defer { playback.close() }
        playback.sceneCollection = scenes
        try await image("Intervals", SceneShelf(playback: playback))
        playback.requestProject(scenes: scenes)
        guard let setup = playback.projectSetup else { throw Issue(message: "Interval setup") }
        try await wait("Interval preview") { !setup.loading }
        try check(setup.media == files && setup.reviewTitle == "4 videos · 5 intervals", "Project scope")
        setup.location = root
        setup.name = "Intervals"
        setup.setMode(.automatic)
        setup.create()
        try await wait("Project creation") { !setup.busy }
        guard let editor = playback.clipEditor?.sequenceEditor else { throw Issue(message: setup.error ?? "Editor") }
        try verify(editor.project, "Studio")
        playback.endEditing(nil)
        let store = NLEDocumentStore(directory: directory)
        let reopened = try store.inspect(root.appending(path: "Intervals.vnedit")).project
        try verify(reopened, "Reopened")
        try await versions(reopened)
        try await NLEWriter.write(reopened, sequenceID: reopened.sequences[0].id, to: root.appending(path: "Delivery.mov"))
        let old = files[2], relocated = root.appending(path: "Relocated.mov")
        try FileManager.default.moveItem(at: old, to: relocated)
        defer { try? FileManager.default.moveItem(at: relocated, to: old) }
        let absent = scenes.scenes.filter { !$0.available }
        try check(absent.count == 1 && absent[0].url == old, "Missing")
        let skip = try scenes.skipping([absent[0].id])
        let short = try await skip.makeProject()
        try check(short.sequences[0].duration == 10*NLETime.scale && skip.scenes.count == 4, "Explicit skip")
        let wrong = try? await scenes.relink(absent[0].id, to: files[1])
        try check(wrong == nil, "Same basename rejected")
        let fixed = try await scenes.relink(absent[0].id, to: relocated)
        try check(fixed.scenes[3].available && fixed.scenes[3].url == relocated, "Verified relink")
        print("PASS U13 move, undo, redo, remove one sibling, explicit skip to 250 frames, reject same-name wrong file, verify moved original")
    }

    static func versions(_ project: NLEProject) async throws {
        let plan = try await NLEPortable.prepare(project, selected: Set(project.sources.map(\.id)))
        let url = try await NLEPortable.collect(plan, to: root.appending(path: "Portable", directoryHint: .isDirectory))
        try check(plan.manifest.starts(with: Data("VNPORT 2\n".utf8)), "Header")
        let current = try await NLEPortable.open(url)
        try check(current?.sequences == project.sequences, "Portable intervals")
        var legacy = project
        for t in legacy.sequences[0].tracks.indices {
            for c in legacy.sequences[0].tracks[t].clips.indices {
                legacy.sequences[0].tracks[t].clips[c].reviewRange = nil
            }
        }
        let oldPlan = try await NLEPortable.prepare(legacy, selected: Set(legacy.sources.map(\.id)))
        var bytes = Data("VNPORT 1\n".utf8) + oldPlan.manifest.dropFirst(9).dropLast(32)
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        let oldURL = url.deletingLastPathComponent().appending(path: "Legacy.vnedit")
        try bytes.write(to: oldURL, options: .withoutOverwriting)
        let old = try await NLEPortable.open(oldURL)
        try check(old?.sequences == legacy.sequences, "Read v1")
        var collection = SceneCollection()
        try collection.add(url: files[0], start: 0, end: 1, name: "Legacy")
        let dir = root.appending(path: "Older", directoryHint: .isDirectory)
        try collection.save(directory: dir)
        let data = try Data(contentsOf: SceneCollection.location(in: dir))
        var object = try JSONSerialization.jsonObject(with: data.dropLast(32)) as! [String: Any]
        try check(object["version"] as? Int == 2, "Scene v2")
        object["version"] = 1
        var encoded = try JSONSerialization.data(withJSONObject: object)
        encoded.append(contentsOf: SHA256.hash(data: encoded))
        let url1 = root.appending(path: "Scenes.vnscenes")
        try encoded.write(to: url1, options: .withoutOverwriting)
        let read = try SceneCollection.read(url1)
        try check(read.scenes.first?.range == nil && read.scenes.count == 1, "Scene v1")
        print("PASS U13 VNPORT v2 intervals, v1 compatible fixture, Scene Collection v2, v1 compatible fixture")
    }

    static func timing(_ name: String) async throws {
        let url = root.appending(path: name + ".mov")
        let frames = try await SceneFrames.read(url)
        let hash = try NLEMedia.fingerprint(url)
        let spacings = Set(zip(frames.times, frames.times.dropFirst()).map { Int((($1 - $0).seconds * 1_000_000).rounded()) })
        if name == "VFR" { try check(spacings.count > 1, "Variable PTS") }
        else { try check(frames.times[1] == CMTime(value: 1001, timescale: 30000), "Rational PTS") }
        var collection = SceneCollection()
        for n in 0..<48 {
            let range = try frames.range(first: n, last: n + 4)
            try collection.setRange(range, url: url, name: "Overlap \(n)", fingerprint: hash)
        }
        let project = try await collection.makeProject()
        var duration = 0.0
        for (n, clip) in project.sequences[0].tracks[0].clips.enumerated() {
            duration += (frames.times[n+5] - frames.times[n]).seconds
            try check(clip.end == Int64((duration * Double(NLETime.scale)).rounded()), "Cumulative timing")
        }
        print("PASS U13", name, "48 intentionally overlapping ranges · PTS deltas µs", spacings.sorted(), "duration", duration)
    }
}
