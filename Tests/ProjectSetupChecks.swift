// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
@testable import PlayerCore

@main @MainActor enum ProjectSetupChecks {
    struct Issue: Error { let message: String }
    static func wait(_ title: String, _ condition: () -> Bool) async throws {
        for _ in 0..<750 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: title)
    }
    static func require<T>(_ object: T?, _ message: String) throws -> T {
        guard let object else { throw Issue(message: message) }
        return object
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.set(false, forKey: ProjectSetupModel.skipKey)
        UserDefaults.standard.removeObject(forKey: ProjectSetupModel.defaultKey)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: PlayerPreferences.startPaused)
        defaults.set(false, forKey: "reviewAdvance")
        let fs = FileManager.default
        let root = URL(fileURLWithPath: fs.currentDirectoryPath, isDirectory: true).standardizedFileURL
        let a = root.appending(path: "A/Source.mov")
        let b = root.appending(path: "B/Source.mov")
        let p = Playback()
        p.player.isMuted = true
        defer { p.close() }
        p.requestProject()
        let item = try require(p.projectSetup, "Home setup")
        p.requestProject()
        precondition(p.projectSetup === item && p.isHome)
        item.cancel()
        precondition(p.projectSetup == nil && p.isHome && p.clipEditor == nil)
        p.requestProject()
        let setup = try require(p.projectSetup, "Second setup")
        setup.name = "Coast"
        setup.location = root
        setup.addMedia([a, a])
        try await wait("First frame") { !setup.loading && setup.preview != nil }
        precondition(setup.settings.width == 320 && setup.settings.fpsNumerator == 25 && setup.media == [a])
        setup.setMode(.custom)
        setup.settings.width = 333
        precondition(!setup.canCreate)
        setup.setMode(.automatic)
        precondition(setup.canCreate && setup.settings.width == 320)
        setup.setMode(.custom)
        precondition(setup.settings.width == 333)
        setup.settings.width = 1440
        setup.settings.height = 1080
        setup.settings.channels = 1
        setup.videoTracks = 4
        setup.audioTracks = 3
        setup.autoSave = false
        setup.savePreset("Field")
        setup.savePreset("field")
        precondition(setup.error != nil && setup.presets.count == ProjectPreset.standard.count + 1)
        setup.setMode(.preset)
        setup.selectPreset(setup.presets[2])
        precondition(setup.settings.width == 1080 && setup.settings.height == 1920)
        setup.setMode(.custom)
        precondition(setup.settings.width == 1440 && setup.media == [a] && setup.location == root && setup.name == "Coast")
        setup.resolveMismatch = { _, _ in nil }
        setup.create()
        precondition(!setup.busy && p.projectSetup === setup && !fs.fileExists(atPath: root.appending(path: "Coast.vnedit").path))
        setup.makeDefault = true
        setup.skipNext = true
        setup.resolveMismatch = { _, _ in false }
        setup.create()
        try await wait("Create") { !setup.busy }
        let editor = try require(p.clipEditor, setup.error ?? "Open editor")
        let original = try require(editor.sequenceEditor, "Open sequence")
        precondition(original.sequence.settings.width == 1440 && original.sequence.tracks.count == 7)
        precondition(original.project.sources.count == 1 && original.project.autoSave == false && !original.dirty)
        precondition(editor.returnsHome && p.projectSetup == nil)
        print("PASS Home, tabs, image, duplicate selection, preset, validation, mismatch cancel and keep")
        original.update { project, index in project.sequences[index].name = "Pending" }
        precondition(original.dirty)
        editor.requestProject()
        let blank = try require(editor.sequenceEditor, "Shortcut")
        precondition(blank !== original && blank.project.sources.isEmpty && blank.sequence.settings.width == 1440)
        precondition(editor.projects.count == 2 && !defaults.bool(forKey: ProjectSetupModel.skipKey))
        editor.requestProject()
        let next = try require(editor.projectSetup, "Shortcut only once")
        precondition(next.hasLast && next.mode == .custom && next.settings.channels == 1 && next.presets.last?.name == "Field")
        next.deletePreset(next.presets.last!)
        precondition(ProjectSetupModel().presets.count == ProjectPreset.standard.count)
        next.location = root
        next.name = "Coast"
        next.create()
        try await wait("Refuse collision") { !next.busy }
        precondition(next.error != nil && editor.projects.count == 2)
        next.name = "Island"
        next.addMedia([b])
        try await wait("Read next") { !next.loading }
        next.resolveMismatch = { _, _ in true }
        next.create()
        try await wait("Match") { !next.busy }
        let second = try require(editor.sequenceEditor, next.error ?? "Create in editor")
        precondition(second.sequence.settings.width == 480 && second.sequence.settings.fpsNumerator == 30)
        precondition(editor.projects.count == 3 && original.dirty && original.sequence.name == "Pending")
        p.endEditing(nil)
        precondition(p.isHome)
        print("PASS preferences, one-shot shortcut, collisions, match, new tab and dirty tab preservation")
        let changed = root.appending(path: "Changed.mov")
        try fs.copyItem(at: a, to: changed)
        let test = ProjectSetupModel()
        test.name = "Changed"
        test.location = root
        test.setMode(.automatic)
        test.addMedia([changed])
        try await wait("Read original") { test.preview != nil }
        try fs.removeItem(at: changed)
        try fs.copyItem(at: b, to: changed)
        test.create()
        try await wait("Changed check") { !test.busy }
        precondition(test.error != nil && !fs.fileExists(atPath: root.appending(path: "Changed.vnedit").path))
        test.clearMedia()
        test.addMedia([a])
        test.clearMedia()
        test.addMedia([b])
        try await wait("Latest preview") { !test.loading && test.preview != nil }
        precondition(test.settings.width == 480 && test.media == [b])
        test.cancel()
        print("PASS replaced preview rejected and latest media wins")
        p.openFromHome(a.deletingLastPathComponent(), action: .review)
        try await wait("Review") { p.canRate && !p.openingFromHome }
        try await wait("Ready for playback") { p.phase == .ready && p.canStartProject }
        if p.isPaused { p.togglePlaying() }
        try await wait("Playing before setup") { !p.isPaused }
        p.requestProject()
        let whilePlaying = try require(p.projectSetup, "Setup during playback")
        try await wait("Setup pauses player") { p.isPaused }
        whilePlaying.cancel()
        try await wait("Resume after cancel") { !p.isPaused && p.projectSetup == nil }
        p.togglePlaying()
        precondition(p.activeFile == a && p.reviewing)
        print("PASS setup pauses and Cancel resumes the same video")
        p.rate(.keep)
        precondition(p.homeKeptVideos == [a])
        defaults.set(true, forKey: ProjectSetupModel.skipKey)
        p.requestProject(kept: [a])
        let kept = try require(p.projectSetup, "Review setup")
        kept.clearMedia()
        kept.addMedia([b])
        precondition(kept.fromReview && kept.media == [a])
        kept.location = root
        kept.setMode(.automatic)
        kept.copyMedia = true
        try await wait("Kept loaded") { !kept.loading }
        kept.create()
        try await wait("Kept saved") { !kept.busy }
        let keptEditor = try require(p.clipEditor, kept.error ?? "Kept editor")
        precondition(keptEditor.returnsToReview && keptEditor.sequenceEditor?.project.sources.count == 1)
        precondition(fs.fileExists(atPath: root.appending(path: "Kept Videos/Kept Videos.vnedit").path))
        p.endEditing(nil)
        precondition(p.reviewing && p.activeFile == a)
        print("PASS kept video copy, ignore shortcut, protected selection and return to Review")
    }
}
