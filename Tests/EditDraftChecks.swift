// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Darwin

@MainActor @main enum EditDraftChecks {
    struct Failure: Error { let message: String }
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(message: message) }
    }

    static func reject(_ reason: String, _ block: () async throws -> Void) async throws {
        do { try await block() } catch { return }
        throw Failure(message: "unexpected success: " + reason)
    }

    static func settle(_ editor: ClipEditor) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(30))
        while editor.busy != nil {
            try check(.now < end, "editor timeout")
            try await Task.sleep(for: .milliseconds(10))
        }
        try check(editor.error == nil, editor.error ?? "editor failed")
        await editor.draft.flush()
    }

    static func checkMissingDocument(_ offline: EditProject, root: URL) async throws {
        let file = root.appendingPathComponent("Lost.vnedit")
        let rescue = root.appendingPathComponent("Offline Rescue.vnedit")
        try await offline.saveOfflineCopy(to: file)
        let editor = ClipEditor()
        defer { editor.shutdown() }
        editor.loadProject(file)
        try await settle(editor)
        try check(!editor.dirty && editor.offlineProject != nil, "offline document should be clean")
        try FileManager.default.removeItem(at: file)
        try check(editor.dirty, "close after deletion would discard the only copy")
        editor.loadProject(file)
        try await settle(editor)
        guard let backup = editor.draft.current else { throw Failure(message: "missing deleted document draft") }
        let draft = try await EditProject.readOffline(backup.url)
        try check(editor.dirty && editor.detachedDocument && draft.timeline == offline.timeline, "retry lost deleted document")
        editor.saveProject(to: backup.url)
        try await reject("draft overwrite") { try await settle(editor) }
        try check(editor.dirty && editor.draft.current?.url == backup.url, "failed offline save lost recovery draft")
        editor.saveProject(to: rescue)
        try await settle(editor)
        let result = try await EditProject.readOffline(rescue)
        try check(!editor.dirty && !editor.detachedDocument && editor.projectURL == rescue &&
                  editor.draft.current == nil && result.timeline == offline.timeline &&
                  !FileManager.default.fileExists(atPath: file.path), "offline rescue failed")
        print("PASS offline close detects deleted project, Retry checkpoints, failed save retains draft, Save Offline Copy resets state")
    }

    static func checkDifferentDevice(_ project: EditProject, root: URL, source: URL) async throws {
        // Simulate a remount where only st_dev differs. Keep path, inode,
        // length and modification time identical to the reachable original.
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as! [String: Any]
        var timeline = object["timeline"] as! [String: Any]
        var clips = timeline["clips"] as! [[String: Any]]
        var stamp = clips[0]["stamp"] as! [String: Any]
        stamp["device"] = (stamp["device"] as! NSNumber).int32Value ^ 1
        clips[0]["stamp"] = stamp
        timeline["clips"] = clips
        object["timeline"] = timeline
        let file = root.appendingPathComponent("Changed Disk.vnedit")
        let copy = root.appendingPathComponent("Changed Disk Copy.vnedit")
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let offline = try await EditProject.readOffline(file)
        try check(await offline.unavailableSources() == [source], "different device accepted")
        let editor = ClipEditor()
        defer { editor.shutdown() }
        for _ in 1...2 {
            editor.loadProject(file)
            try await settle(editor)
            try check(editor.offlineProject?.timeline == offline.timeline && editor.timeline == nil &&
                      editor.unavailable == [source] && editor.prepared == nil, "automatic relinking after disk change")
        }
        editor.saveProject(to: copy)
        try await settle(editor)
        let rescued = try await EditProject.readOffline(copy)
        try check(rescued.timeline == offline.timeline, "save rewrote disk identity")
        try await reject("changed disk accepted on reopen") { _ = try await EditProject.read(copy) }
        try await reject("changed disk accepted for export") { _ = try await ClipExport.prepare(rescued.timeline.clips) }
        print("PASS changed disk identifier blocks Retry and export, offline save retains the original device stamp")
    }

    static func main() async {
        do {
            let fm = FileManager.default
            guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil,
                  CommandLine.arguments.count == 2 else { exit(2) }
            let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            try check(root.lastPathComponent.hasPrefix("vn-edit-draft."), "Run via EditDraft.sh")
            NSApplication.shared.setActivationPolicy(.prohibited)
            let disk = ProcessInfo.processInfo.environment["VN_EDIT_DRAFT_DISK"] == "1"
            let volume = root.appendingPathComponent("volume", isDirectory: true)
            let media = disk ? volume : root
            let source = media.appendingPathComponent("Sample.mp4")
            let detached = media.appendingPathComponent("Unmounted.mp4")
            func imageCommand(_ arguments: [String]) throws {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                process.arguments = arguments
                try process.run()
                process.waitUntilExit()
                try check(process.terminationStatus == 0, "test disk command failed")
            }
            let folder = try EditDraft.directory()
            let writer = EditDraft()
            var warnings = [String]()

            if CommandLine.arguments[1] == "capture" {
                let clip = try await EditTimeline.source(source)
                var state = EditTimeline(clip, at: 1.5)
                state.start = 0.5
                writer.capture(EditProject(timeline: state, expanded: false, zoom: 1)) { warnings.append($0) }
                await writer.flush()
                try check(writer.current != nil && warnings.isEmpty, "first checkpoint")
                if disk {
                    try imageCommand(["detach", volume.path])
                    try check(!fm.fileExists(atPath: source.path), "disk still mounted")
                } else {
                    try fm.moveItem(at: source, to: detached)
                }
                state.ranges = [EditRange(id: UUID(), start: 0.5, end: 1.75)]
                state.settings.quarterTurns = 2
                for n in 1...100 {
                    state.end = 2.0 + Double(n) / 100
                    writer.capture(EditProject(timeline: state, expanded: true, zoom: 4)) { warnings.append($0) }
                }
                await writer.flush()
                try check(warnings.isEmpty && writer.current != nil, "offline checkpoint")
                _exit(88)
            }

            try check(CommandLine.arguments[1] == "recover", "expected recovery mode")
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            try check(files.count == 1 && EditDraft.contains(files[0]), "one checkpoint")
            let url = files[0]
            var info = stat()
            try check(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "draft permissions")
            let offline = try await EditProject.readOffline(url)
            let timeline = offline.timeline
            try check(timeline.start == 0.5 && timeline.end == 3 && timeline.time == 1.5 &&
                      timeline.settings.quarterTurns == 2 && timeline.ranges.first?.end == 1.75 &&
                      offline.expanded && offline.zoom == 4, "restored decisions")
            let editor = ClipEditor()
            defer { editor.shutdown() }
            editor.loadProject(url)
            try await settle(editor)
            try check(editor.offlineProject?.timeline == timeline && editor.unavailable == [source] &&
                      editor.timeline == nil && editor.prepared == nil, "offline editor")
            editor.confirmSave()
            try check(!editor.confirming, "offline export confirmation")
            try check(await offline.unavailableSources() == [source], "missing source")
            try await reject("strict read while offline") { _ = try await EditProject.read(url) }
            try await reject("offline export") { _ = try await ClipExport.prepare(timeline.clips) }
            print("PASS forced exit, offline recovery, coalescing and missing original blocks export")
            try await checkMissingDocument(offline, root: root)

            let copy = root.appendingPathComponent("Recovered.vnedit")
            let recovered = ClipEditor()
            defer { recovered.shutdown() }
            recovered.loadProject(url)
            try await settle(recovered)
            recovered.saveProject(to: copy)
            try await settle(recovered)
            let stored = try await EditProject.readOffline(copy)
            try check(recovered.projectURL == copy && stored.timeline == timeline && stored.expanded && stored.zoom == 4,
                      "offline copy lost its settings")
            try await reject("offline copy accepted for playback") { _ = try await EditProject.read(copy) }
            try await reject("overwrote offline copy") { try await stored.saveOfflineCopy(to: copy) }
            var other = timeline
            other.start = 0.25
            other.settings.quarterTurns = 1
            let replacement = EditProject(timeline: other, expanded: false, zoom: 1)
            // Simulate another app replacing the document after it was opened.
            try JSONEncoder().encode(replacement).write(to: copy, options: .atomic)
            try check(recovered.dirty, "offline close ignored replaced project before Retry")
            recovered.loadProject(copy)
            try await settle(recovered)
            try check(recovered.offlineProject?.timeline == timeline && recovered.unavailable == [source] &&
                      recovered.dirty && recovered.draft.current != nil,
                      "retry silently opened another offline project")

            if disk {
                try fm.createDirectory(at: volume, withIntermediateDirectories: true)
                try imageCommand(["attach", "-nobrowse", "-mountpoint", volume.path, root.appendingPathComponent("image.dmg").path])
                try check(fm.fileExists(atPath: source.path), "disk did not return")
                try check(CacheStamp(source) == timeline.clips.first?.stamp, "remounted file identity changed")
                print("PASS detach and reattach temporary APFS image across process restart")
            } else {
                try fm.copyItem(at: detached, to: source)
                try check(await offline.unavailableSources() == [source], "wrong inode with same path and size")
                let suspect = root.appendingPathComponent("Substitute.vnedit")
                try await reject("strict save accepted substitute") { try await offline.save(to: suspect) }
                try await offline.saveOfflineCopy(to: suspect)
                let reference = try await EditProject.readOffline(suspect)
                try check(reference.timeline == timeline, "offline copy adopted a replacement file")
                try await reject("substitute accepted after offline save") { _ = try await EditProject.read(suspect) }
                try await reject("substitute export") { _ = try await ClipExport.prepare(timeline.clips) }
                try fm.removeItem(at: source)
                try fm.createSymbolicLink(at: source, withDestinationURL: detached)
                try check(await offline.unavailableSources() == [source], "symlink substitute")
                try fm.removeItem(at: source)
                try fm.moveItem(at: detached, to: source)
                print("PASS reject substitute and symlink")
            }
            editor.loadProject(url)
            try await settle(editor)
            try check(editor.unavailable.isEmpty && editor.offlineProject == nil && editor.timeline == timeline &&
                      editor.projectURL == nil, "editor retry")
            recovered.loadProject(copy)
            try await settle(recovered)
            try check(recovered.timeline == timeline && recovered.expanded && recovered.zoom == 4 &&
                      recovered.offlineProject == nil && recovered.dirty && recovered.projectURL == nil,
                      "reconnect lost or marked unsaved project as clean")
            guard let checkpoint = recovered.draft.current else { throw Failure(message: "missing snapshot after Retry") }
            let snapshot = try await EditProject.read(checkpoint.url)
            try check(snapshot.timeline == timeline && snapshot.expanded && snapshot.zoom == 4, "wrong Retry checkpoint")
            let revision = root.appendingPathComponent("Reconnected.vnedit")
            recovered.saveProject(to: revision)
            try await settle(recovered)
            let restoredRevision = try await EditProject.read(revision)
            try check(!recovered.dirty && recovered.projectURL == revision && recovered.draft.current == nil &&
                      restoredRevision.timeline == timeline, "reconnected document failed to save separately")
            let diskCopy = try await EditProject.read(copy)
            try check(diskCopy.timeline == other, "reconnect overwrote external changes")
            print("PASS offline Save Copy, no overwrite, Retry keeps original project after file replacement")
            try await checkDifferentDevice(offline, root: root, source: source)
            editor.select(start: 0.6, end: 1.4)
            await editor.draft.flush()
            try check(editor.draft.current != nil && editor.dirty, "editor did not capture change")
            try fm.moveItem(at: source, to: detached)
            editor.select(start: 0.8, end: 1.6)
            await editor.draft.flush()
            guard let backup = editor.draft.current else { throw Failure(message: "missing editor checkpoint") }
            let saved = try await EditProject.readOffline(backup.url)
            try check(saved.timeline.start == 0.8 && saved.timeline.end == 1.6, "offline automatic capture")
            let blocked = root.appendingPathComponent("Blocked Drafts", isDirectory: true)
            try fm.moveItem(at: folder, to: blocked)
            try Data([42]).write(to: URL(fileURLWithPath: folder.path, isDirectory: false))
            editor.select(start: 0.9, end: 1.7)
            await editor.draft.flush()
            try check(editor.error != nil && editor.dirty && editor.draft.current?.url == backup.url,
                      "offline autosave failure did not preserve draft")
            let rescue = root.appendingPathComponent("Rescue.vnedit")
            editor.saveProject(to: copy)
            try await reject("failed save reported success") { try await settle(editor) }
            try check(editor.error != nil && editor.dirty && editor.draft.current?.url == backup.url,
                      "collision erased last good draft")
            editor.saveProject(to: rescue)
            try await settle(editor)
            let rescued = try await EditProject.readOffline(rescue)
            try check(!editor.dirty && rescued.timeline == editor.timeline && rescued.timeline.start == 0.9 &&
                      rescued.timeline.end == 1.7, "failed to rescue unsaved decisions")
            try await reject("rescued copy accepted missing source") { _ = try await EditProject.read(rescue) }
            try fm.removeItem(at: URL(fileURLWithPath: folder.path, isDirectory: false))
            try fm.moveItem(at: blocked, to: folder)
            let retained = try await EditProject.readOffline(backup.url)
            try check(retained.timeline == saved.timeline, "previous revision damaged")
            try fm.moveItem(at: detached, to: source)
            let restored = try await EditProject.read(rescue)
            try check(restored.timeline == rescued.timeline, "restored source missing after offline save")
            print("PASS rescue active edit after disk loss and draft failure, reject collision, restore original")
            editor.select(start: 0.8, end: 1.6)
            await editor.draft.flush()
            try check(editor.draft.current != nil && editor.dirty, "draft did not resume")
            editor.saveProject(to: root.appendingPathComponent("New.vnedit"))
            try await settle(editor)
            try check(!editor.dirty && editor.draft.current == nil, "explicit save must retire draft")
            print("PASS ClipEditor offline state, retry, automatic offline checkpoint and explicit save")
            let online = try await EditProject.read(url)
            try check(await online.unavailableSources().isEmpty && online.timeline == timeline, "reconnected original")
            _ = try await ClipExport.prepare(online.timeline.clips)
            print("PASS reconnect unchanged original and prepare export")

            writer.capture(online) { warnings.append($0) }
            await writer.flush()
            guard let prior = writer.current else { throw Failure(message: "missing new checkpoint") }
            let bytes = try Data(contentsOf: prior.url)
            let renamed = root.appendingPathComponent("Saved Drafts", isDirectory: true)
            try fm.moveItem(at: folder, to: renamed)
            try Data([42]).write(to: URL(fileURLWithPath: folder.path, isDirectory: false))
            writer.capture(online) { warnings.append($0) }
            await writer.flush()
            try check(warnings.count == 1 && writer.lastError != nil, "draft failure must warn")
            try fm.removeItem(at: URL(fileURLWithPath: folder.path, isDirectory: false))
            try fm.moveItem(at: renamed, to: folder)
            try check(try Data(contentsOf: prior.url) == bytes, "previous revision lost")
            writer.capture(online) { warnings.append($0) }
            await writer.flush()
            try check(writer.lastError == nil && !fm.fileExists(atPath: prior.url.path), "writer failed to resume")
            writer.capture(online) { warnings.append($0) }
            writer.discard()
            await writer.flush()
            try check(writer.current == nil && fm.fileExists(atPath: url.path), "other session damaged")
            let bad = root.appendingPathComponent("Bad.vnedit")
            var props = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            props["version"] = 99
            try JSONSerialization.data(withJSONObject: props).write(to: bad)
            try await reject("future version offline") { _ = try await EditProject.readOffline(bad) }
            print("PASS failed write retains previous draft, retry, discard isolation and invalid version")
        } catch { print("FAIL", error); exit(1) }
    }
}
