// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import AVFoundation
@testable import PlayerCore

@main @MainActor enum Quality56 {
    enum Failure: Error { case timeout(String), bad(String) }
    static func wait(_ title: String, _ condition: () -> Bool) async throws {
        for _ in 0..<650 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure.timeout(title)
    }
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).standardizedFileURL
        let a = root.appending(path: "a.mov"), b = root.appending(path: "b.mov")
        let m = root.appending(path: "m.mkv")
        let store = NLEDocumentStore(directory: root)
        var projects = [NLEProject]()
        for urls in [[a, m, b], [m, b, a]] {
            let model = ProjectSetupModel(store: store, kept: urls)
            model.location = root
            model.name = "Mixed \(projects.count)"
            model.onCreated = { projects.append($0.project) }
            try await wait("preflight") { !model.loading }
            let ready = urls.filter { $0 != m }
            precondition(!model.canCreate && model.compatibility?.ready == ready && model.media == urls)
            model.useCompatible()
            try await wait("manual subset") { !model.loading }
            precondition(model.canCreate && model.media == ready)
            model.create()
            try await wait("create") { !model.busy }
            guard model.error == nil, projects.last?.sources.map(\.url) == ready else {
                throw Failure.bad(model.error ?? "order")
            }
        }
        let allBad = ProjectSetupModel(store: store, kept: [m])
        try await wait("no usable media") { !allBad.loading }
        allBad.useCompatible()
        precondition(!allBad.canCreate && allBad.media == [m])
        print("PASS explicit mixed import both orders, all unsupported, no rating edits")
        var timeline = EditTimeline(try await EditTimeline.source(a), at: 0)
        timeline.settings.quarterTurns = 1
        timeline.settings.flipHorizontal = true
        timeline.settings.crop = CGRect(x: 0.125, y: 0.25, width: 0.75, height: 0.625)
        timeline.settings.audioIndex = 1
        let migrated = try await SequenceImport.migrate(timeline)
        let seq = migrated.sequences[0]
        precondition(seq.settings.width == 120 && seq.settings.height == 288)
        let transform = seq.tracks[0].clips[0].transform!
        precondition(transform.rotation == 90 && transform.flipX && transform.left == 0.25 &&
                     transform.top == 0.125 && transform.right == 0.125 && transform.bottom == 0.125)
        let sound = seq.tracks.first { $0.kind == .audio }!.clips[0]
        precondition(sound.audioIndex == 1 && sound.transform == nil)
        _ = try store.saveDraft(migrated)
        let quick = EditProject(timeline: timeline, expanded: false, zoom: 1)
        _ = try await quick.saveDraft()
        let (items, issues) = await RecoveryItem.discover(store: store, quick: try EditDraft.directory())
        guard issues.isEmpty, items.contains(where: { $0.kind == .quick }), items.contains(where: { $0.kind == .studio }),
              items.contains(where: { $0.kind == .backup }) else { throw Failure.bad("recovery \(items) \(issues)") }
        for (i, item) in items.enumerated() {
            let target = root.appending(path: "Restored \(i).vnedit")
            let status = try await item.status(store)
            precondition(status.hasPrefix("No missing"))
            try await item.restore(store, to: target)
            if item.kind == .quick {
                let restored = try await EditProject.readOffline(target)
                precondition(restored.timeline.settings.audioIndex == 1)
            } else {
                let old = try store.inspect(item.id), copy = try store.inspect(target)
                precondition(old.project.id != copy.project.id && old.project.sequences == copy.project.sequences)
            }
            do { try await item.restore(store, to: target); fatalError("overwrite") } catch {}
        }
        print("PASS Quick Edit rotation, crop, mirror, second audio track, three recovery types, collision protection")
        let temp = root.appending(path: "temp.mov")
        try fm.copyItem(at: b, to: temp)
        let stale = ProjectSetupModel(store: store, kept: [a, temp, m])
        stale.location = root
        stale.name = "Stale"
        try await wait("stale preflight") { !stale.loading }
        stale.useCompatible()
        try await wait("stale subset") { !stale.loading }
        try Data(contentsOf: a).write(to: temp, options: .atomic)
        stale.create()
        try await wait("stale rejected") { !stale.busy }
        precondition(stale.error != nil && !fm.fileExists(atPath: root.appending(path: "Stale.vnedit").path))
        print("PASS same-name replacement blocked between preflight and project creation")
        let p = Playback()
        defer { p.close() }
        p.player.isMuted = true
        p.open([temp])
        try await wait("ready") { p.phase == .ready && p.player.currentItem != nil }
        let original = p.player.currentItem
        try Data(contentsOf: b).write(to: temp, options: .atomic)
        try await wait("replace in Watch") { p.phase == .ready && p.player.currentItem != nil && p.player.currentItem !== original }
        precondition(p.isPaused && p.activeFile == temp && p.player.currentTime().seconds < 0.1)
        print("PASS Watch replacement with unchanged file name reloads paused at start")
    }
}
