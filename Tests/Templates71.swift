// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Templates71 {
    struct Issue: Error { let message: String }
    static func settle(_ model: ProjectSetupModel) async throws {
        for _ in 0..<750 {
            if !model.busy && !model.loading { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: "Timed out")
    }

    static func create(_ model: ProjectSetupModel) async throws -> NLEDocument {
        var result: NLEDocument?
        model.onCreated = { result = $0 }
        model.create()
        try await settle(model)
        guard let result else { throw Issue(message: model.error ?? "No project") }
        precondition(result.backupWarning == nil)
        return result
    }

    static func checkWorkspace(_ session: SequenceEditor, plan: ProductionPlan) async throws {
        let editor = ClipEditor()
        editor.activateProject(session)
        let panel = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 800),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: SequenceWorkspace(editor: editor, model: session,
                                                             player: session.player, close: {}))
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(30))
            host.layoutSubtreeIfNeeded()
            if (session.workspaceChoice ?? "Edit") == plan.workspace &&
                session.deliveryChoice == plan.delivery &&
                session.showLibrary == (plan.workspace == "Media") &&
                (session.mode == .quick) == (plan.workspace == "Cut") { return }
        }
        throw Issue(message: "Studio did not apply " + plan.workspace + " / " + plan.delivery)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
        let store = NLEDocumentStore(directory: root)
        let movie = root.appending(path: "Sample.mov")
        let templates = ProjectPreset.standard.filter { $0.production != nil }
        precondition(templates.count == 12)
        func setup() -> ProjectSetupModel {
            let item = ProjectSetupModel(defaults: defaults, store: store)
            item.location = root
            return item
        }
        for item in templates {
            let model = setup()
            model.name = item.name
            model.selectPreset(item)
            let file = try await create(model)
            let project = try store.inspect(file.revision.url).project
            let sequence = project.sequences[0]
            let plan = item.production!
            precondition(sequence.settings == item.settings && project.autoSave == true)
            precondition(sequence.tracks.map(\.name) == plan.videoNames + plan.audioNames)
            precondition(sequence.tracks.filter { $0.kind == .video }.count == item.videoTracks)
            let session = try SequenceEditor(project, file: file, store: store)
            precondition(session.initialWorkspace?.rawValue == plan.workspace)
            precondition(session.initialDelivery?.rawValue == plan.delivery && session.proxyEnabled == item.proxies)
            try await checkWorkspace(session, plan: plan)
            session.workspaceChoice = "Color"
            session.deliveryChoice = "mp4"
            precondition(session.initialWorkspace == .color && session.initialDelivery == .mp4)
            session.shutdown(discard: true)
            let backup = try store.automaticBackup(for: file.revision.url)
            precondition(backup?.project == project && backup?.revision.checksum == file.revision.checksum)
        }
        let model = setup()
        precondition(model.recentNames == Array(templates.reversed().prefix(10).map(\.name)))
        print("PASS 12 templates and actual saved projects, editor defaults, overrides, proxies, backups, recent limit")
        let doc = templates.first { $0.name == "Documentary" }!
        model.toggleFavorite(doc)
        model.settings.fpsNumerator = 48
        model.settings.channels = 1
        model.selectPreset(doc)
        model.selectPreset(ProjectPreset.standard[0])
        precondition(model.settings.fpsNumerator == 48 && model.settings.channels == 1 && model.production == nil)
        model.selectPreset(doc)
        model.setMode(.automatic)
        precondition(model.production == nil && model.videoTracks == 2)
        model.setMode(.preset)
        precondition(model.production == doc.production)
        model.duplicatePreset(doc)
        precondition(model.mode == .custom && model.suggestedName == "Documentary Copy")
        model.videoTracks = 5
        model.audioTracks = 4
        model.startWorkspace = "Color"
        model.preferredDelivery = "proResHQ"
        model.savePreset(model.suggestedName)
        let custom = model.presets.last!
        precondition(custom.production?.videoNames.last == "V5" && custom.production?.audioNames.count == 4)
        let json = root.appending(path: "preset.json")
        try custom.write(to: json)
        let text = try String(contentsOf: json, encoding: .utf8)
        precondition(!text.contains(root.path) && !text.contains("Sample.mov"))
        let fresh = setup()
        precondition(fresh.favoriteNames.contains(doc.name) && fresh.presets.last == custom)
        fresh.importFile(json)
        try await settle(fresh)
        precondition(fresh.presetName == "Documentary Copy Copy" && fresh.production == custom.production)
        fresh.deletePreset(fresh.presets.last!)
        precondition(setup().presets.last == custom)
        let bad = root.appending(path: "invalid.json")
        try Data("{}".utf8).write(to: bad)
        fresh.importFile(bad)
        try await settle(fresh)
        precondition(fresh.error != nil && fresh.presets.last == custom)
        var unicode = custom
        unicode.name = String(repeating: "🇸🇪", count: 30)
        let long = root.appending(path: "long.json")
        try unicode.write(to: long)
        for _ in 0..<2 { fresh.importFile(long); try await settle(fresh) }
        precondition(fresh.error == nil && fresh.presets.last!.valid && fresh.presetName.hasSuffix(" Copy"))
        print("PASS favorites, original options, duplicate, save, JSON collisions and Unicode, rejection, deletion")
        let media = setup()
        media.addMedia([movie])
        try await settle(media)
        media.selectPreset(templates.first { $0.name == "Shorts & Reels" }!)
        precondition(media.mismatch?.contains("Aspect ratio") == true)
        media.selectRecommendation()
        precondition(media.mismatch == nil && media.settings.fpsNumerator == 30)
        media.selectPreset(doc)
        precondition(media.mismatch?.contains("Frame rate") == true)
        media.resolveMismatch = { _, _ in nil }
        media.create()
        precondition(!media.busy && setup().recentNames == model.recentNames)
        media.resolveMismatch = { _, _ in true }
        media.copyMedia = true
        media.name = "Camera"
        media.makeDefault = true
        let file = try await create(media)
        let seq = file.project.sequences[0]
        precondition(seq.settings.width == 320 && seq.settings.fpsNumerator == 30 && seq.settings.bitDepth == 10)
        precondition(file.project.sources[0].url != movie && seq.tracks.filter { !$0.clips.isEmpty }.count == 2)
        precondition(seq.tracks.first?.name == "Interview" && file.project.openingWorkspace == "Media")
        precondition(setup().production == doc.production && setup().recentNames.first == doc.name)
        print("PASS first-clip suggestion, aspect and fps warnings, cancellation, match plus copied media and production tracks")
        let url = file.revision.url
        var changed = file.project
        changed.sequences[0].name = "Revision two"
        let second = try store.save(changed, to: url, replacing: file.revision)
        let backup = try store.automaticBackup(for: url)!
        precondition(backup.project == changed && backup.previous == file.project && second.backupWarning == nil)
        let recent = try store.recent()
        precondition(recent.first == url && !recent.contains(backup.revision.url))
        let copy = try store.duplicate(backup.project, to: root.appending(path: "Restored.vnedit"))
        precondition(copy.project.id != changed.id && copy.project.sequences == changed.sequences)
        let disabled = setup()
        disabled.name = "No backup"
        disabled.autoSave = false
        let other = try await create(disabled)
        let none = try store.automaticBackup(for: other.revision.url)
        precondition(none == nil)
        let foreign = Data("Do not overwrite".utf8)
        try foreign.write(to: backup.revision.url, options: .atomic)
        changed.sequences[0].name = "Revision three"
        let third = try store.save(changed, to: url, replacing: second.revision)
        let actual = try store.inspect(url)
        let untouched = try Data(contentsOf: backup.revision.url)
        precondition(third.backupWarning != nil && untouched == foreign && actual.project == changed)
        print("PASS rolling backup, previous revision, independent recovery, disabled backups and safe partial failure")
    }
}
