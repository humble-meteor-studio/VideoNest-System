// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
@testable import PlayerCore

@MainActor @main enum FirstClip {
    struct Issue: Error { let message: String }

    static func wait(_ message: String, _ complete: () -> Bool) async throws {
        for _ in 0..<600 {
            if complete() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Issue(message: message)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let portrait = cwd.appending(path: "portrait.mov")
        let landscape = cwd.appending(path: "landscape.mov")
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let source = try await NLEImport.scan(portrait)
        let format = try await ProjectFormat.detect(portrait)
        precondition(format.width == 360 && format.height == 640 && format.fpsNumerator == 30000 && format.fpsDenominator == 1001)
        let legacy = ProjectLaunch.emptyProject()
        let raw = try JSONEncoder().encode(legacy)
        let json = String(decoding: raw, as: UTF8.self)
        precondition(!json.contains("autoSave") && !json.contains("autoProxies") && !json.contains("matchFirstVideo"))
        let read = try JSONDecoder().decode(NLEProject.self, from: raw)
        precondition(read == legacy)
        let old = try SequenceEditor(read, store: store, pristine: true)
        old.append([portrait])
        try await wait("Legacy import") { old.busy == nil }
        precondition(old.sequence.settings == legacy.sequences[0].settings && old.sequence.duration > 0)
        try await wait("Legacy recovery") { (try? store.drafts().count) == 1 }
        old.shutdown(discard: true)
        try await wait("Legacy discard") { (try? store.drafts().count) == 0 }
        print("PASS older schema round trip, legacy import keeps format and auto recovery")

        var project = legacy
        project.autoSave = false
        project.autoProxies = false
        project.sequences[0].matchFirstVideo = true
        project.sequences[0].settings.sampleRate = 44_100
        project.sequences[0].settings.channels = 1
        project.sequences[0].settings.background = NLEBackground(blur: true)
        let file = cwd.appending(path: "New.vnedit")
        _ = try store.save(project, to: file)
        let doc = try store.open(file)
        precondition(doc.project == project)
        let worker = SequenceProxyController.shared
        worker.automatic = true
        let auto = try SequenceEditor(doc.project, file: doc, store: store)
        auto.append([portrait, landscape])
        try await wait("Auto import") { auto.busy == nil && auto.offline.isEmpty }
        let settings = auto.sequence.settings
        precondition(ProjectFormat.matches(settings, format) && auto.sequence.matchFirstVideo == nil)
        precondition(settings.sampleRate == 44_100 && settings.channels == 1 && settings.background?.blur == true)
        precondition(auto.dirty && auto.project.sources.count == 2)
        try await Task.sleep(for: .milliseconds(500))
        let drafts = try store.drafts()
        precondition(drafts.isEmpty && !auto.proxyEnabled && auto.autoProxyAttempts.isEmpty)
        auto.undo(redo: false)
        precondition(auto.project == project && !auto.dirty)
        auto.undo(redo: true)
        precondition(auto.sequence.settings == settings && auto.dirty)
        auto.append([landscape])
        try await wait("Additional clip") { auto.busy == nil }
        precondition(auto.sequence.settings == settings)
        auto.save(asNew: false)
        try await wait("Manual save") { auto.busy == nil }
        let saved = try store.open(file)
        precondition(!auto.dirty && saved.project.sequences[0].settings == settings)
        auto.shutdown()
        worker.automatic = false
        print("PASS automatic first rotated 29.97 clip, one undo, redo, stable later imports, project overrides and manual save")

        project.sequences[0].matchFirstVideo = false
        let manual = try SequenceEditor(project, store: store, pristine: true)
        var imported = project
        imported.sources = [source]
        imported.sequences[0].tracks[0].clips = [
            NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        ]
        let generation = manual.generation
        do {
            try await manual.commitImport(imported, baseline: generation) { _, _ in nil }
            throw Issue(message: "Cancelled import committed")
        } catch is CancellationError {}
        precondition(!manual.dirty)
        try await manual.commitImport(imported, baseline: generation) { current, video in
            precondition(video == format && current == project.sequences[0].settings)
            return false
        }
        precondition(manual.sequence.settings == project.sequences[0].settings && manual.sequence.matchFirstVideo == nil)
        manual.undo(redo: false)
        do {
            try await manual.commitImport(imported, baseline: generation) { _, _ in true }
            throw Issue(message: "Committed stale import")
        } catch NLEDocument.Failure.conflict {}
        try await manual.commitImport(imported, baseline: manual.generation) { _, _ in true }
        precondition(ProjectFormat.matches(manual.sequence.settings, format) && manual.sequence.settings.channels == 1)
        manual.shutdown()
        print("PASS Cancel, Keep Project Settings, Match Video and stale generation protection")

        project.autoProxies = true
        project.autoSave = true
        project.sequences[0].matchFirstVideo = true
        let on = try SequenceEditor(project, store: store, pristine: true)
        on.append([portrait])
        try await wait("Automatic proxy") { on.project.sources.first?.variants.contains { $0.kind == .proxy } == true }
        precondition(on.proxyEnabled && !worker.automatic)
        try await wait("Recovery draft") { (try? store.drafts().count) == 1 }
        on.shutdown(discard: true)
        print("PASS automatic verified proxy generated and linked, recovery enabled, global policy unchanged")
    }
}
