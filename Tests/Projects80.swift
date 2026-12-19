// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Projects80 {
    struct Issue: Error { let message: String }
    static let root = URL.currentDirectory().standardizedFileURL
    static let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
    static let media = root.appending(path: "A/Scene.mov")

    static func check(_ pass: Bool, _ why: String) throws {
        if !pass { throw Issue(message: why) }
    }
    static func wait(_ message: String, _ done: () -> Bool) async throws {
        for _ in 0..<1000 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: message)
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

    static func setup(_ preset: String, _ source: URL = media) async throws -> ProjectSetupModel {
        let m = ProjectSetupModel(defaults: UserDefaults(suiteName: UUID().uuidString)!, store: store)
        m.location = root
        m.name = preset
        m.addMedia([source])
        try await wait("Detect format") { !m.loading }
        m.selectPreset(m.presets.first(where: { $0.name == preset })!)
        return m
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        do {
            try await run()
            exit(0)
        } catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        guard root.lastPathComponent == "projects80-fixtures",
              ReviewStore.storageDirectory.standardizedFileURL == root.appending(path: "profile", directoryHint: .isDirectory).standardizedFileURL else { throw Issue(message: "Profile") }
        let legacy = root.appending(path: "Legacy.vnedit")
        #if LEGACY
        if CommandLine.arguments.last == "check" {
            let reopened = try store.inspect(legacy)
            let reference = try store.inspect(root.appending(path: "Legacy reference.vnedit"))
            try check(reference.project == reopened.project && reopened.project.sources.map(\.url) == [media],
                      "Legacy project changed")
            print("PASS 7.1 reopened unchanged 7.1 original including sources, duration and edits.")
            return
        }
        let m = try await setup("Video Podcast")
        try await image("71-podcast", ProjectSetupView(model: m))
        let old = try await ProjectLaunch.selection([media])
        let doc = try store.save(old, to: legacy)
        try FileManager.default.copyItem(at: legacy, to: root.appending(path: "Legacy reference.vnedit"))
        try await image("71-projects", ProjectManager(store: store, current: legacy) { _ in })
        let model = try SequenceEditor(old, file: doc, store: store)
        try await wait("legacy verification") { model.ready }
        try await image("71-delivery", SequenceDelivery(model: model, initialMode: .proRes) {})
        model.shutdown(discard: true)
        #else
        let old = try store.inspect(root.appending(path: "Legacy reference.vnedit"))
        try check(old.revision.requiresNewFile && NLEDocument.version == 4, "Expected legacy document")
        do {
            try store.save(old.project, to: old.revision.url, replacing: old.revision)
            throw Issue(message: "Legacy in-place update")
        } catch NLEDocument.Failure.conflict {}
        print("PASS 7.1 file refused for in-place update in 8.0")
        let copy = try store.duplicate(old.project, to: root.appending(path: "Imported.vnedit"))
        try check(copy.project.id != old.project.id && copy.project.sequences == old.project.sequences &&
                  copy.project.sources == old.project.sources, "Legacy import")
        let m = try await setup("Video Podcast")
        try await image("80-podcast", ProjectSetupView(model: m))
        let before = m.settings
        let plan = m.production
        try check(m.suggestedRate == "25 fps", "Expected 25 fps")
        let changes = m.recommendationChanges
        try check(changes.contains { $0.contains("Wide") } && changes.contains { $0.contains("Audio tracks") } &&
                  m.production == plan && m.settings == before && m.mode == .preset, "Non-mutating change preview")
        m.useSourceRate()
        var expected = before
        expected.fpsNumerator = 25
        try check(m.settings == expected && m.production == plan && m.name == "Video Podcast" && m.location == root &&
                  m.media == [media] && m.mode == .preset && m.startWorkspace == "Audio" && m.preferredDelivery == "mp4",
                  "Unexpected rate side effect")
        print("PASS U02", ProjectFormat.label(before), "→", ProjectFormat.label(m.settings), String(describing: m.production))
        let portrait = try await setup("Documentary", root.appending(path: "B/Scene.mov"))
        portrait.setMode(.custom)
        portrait.savePreset("Field")
        let custom = portrait.production
        _ = portrait.recommendationChanges
        try check(portrait.settings.width == 3840 && portrait.mode == .custom, "Preview cancelled")
        portrait.matchFrameSizeAndRate()
        try check(portrait.settings.width == 180 && portrait.settings.height == 320 && portrait.settings.fpsNumerator == 30 &&
                  portrait.production == custom && portrait.mode == .custom && portrait.settings.bitDepth == 10, "Match size and rate")
        print("PASS F02 custom portrait, change preview, size and rate only")
        let documentary = try await setup("Documentary")
        func make(_ setup: ProjectSetupModel) async throws -> SequenceEditor {
            var result: NLEDocument?
            setup.resolveMismatch = { _, _ in false }
            setup.onCreated = { result = $0 }
            setup.create()
            try await wait("Create") { !setup.busy }
            guard let result else { throw Issue(message: setup.error ?? "creation") }
            let model = try SequenceEditor(result.project, file: result, store: store)
            try await wait("Verify") { model.ready }
            return model
        }
        let a = try await make(m), b = try await make(documentary)
        let clip = ClipEditor()
        clip.activateProject(a)
        clip.activateProject(b)
        defer { a.shutdown(discard: true); b.shutdown(discard: true) }
        try await image("80-projects", ProjectManager(store: store, current: b.document?.revision.url, editor: clip) { _ in })
        try await image("80-delivery", SequenceDelivery(model: b, initialMode: .proRes) {})
        try await image("80-deliver-panel", StudioDeliveryPanel(model: b, mode: .constant(.proRes)) {}, .init(width: 310, height: 550))
        try await exports(a, b, clip)
        try await recovery(a)
        try await proxyRefusal(a.project)
        #endif
    }

    #if !LEGACY
    static func exports(_ a: SequenceEditor, _ b: SequenceEditor, _ clip: ClipEditor) async throws {
        func job(_ model: SequenceEditor, _ label: String) throws -> NLEExportJob {
            let seq = model.sequence
            guard let mode = model.initialDelivery else { throw Issue(message: "Missing profile") }
            let output = SequenceDeliveryPlan(sequence: seq, sources: model.project.sources, offline: model.offline,
                     scope: .whole, intervals: [(seq.name, 0..<seq.duration)], template: "{name}-{n}",
                     settings: seq.settings, mbps: 8, mode: mode, smart: .init())
            print(label, output.specification, output.audio, output.totalSeconds)
            return try output.job(project: model.project, sequenceIndex: model.sequenceIndex,
                                  to: root.appending(path: label + "." + mode.fileExtension))
        }
        let queue = NLEExportQueue.shared
        try await queue.pause()
        b.showLibrary = true
        for route in ["Toolbar", "Project", "Deliver", "Command-E", "Shift-Command-E"] {
            if route.hasSuffix("-E") {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: route.hasPrefix("Shift") ? [.command, .shift] : [.command], timestamp: 0,
                    windowNumber: 0, context: nil, characters: "e", charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14)!
                try check(b.handle(event), "Unhandled " + route)
            } else {
                // Three UI commands share the same action. Caller wiring is checked by the shell driver.
                b.reviewExport()
            }
            try check(b.exportOptions && !b.separateDelivery && b.initialDelivery == .proRes, "Route " + route)
            b.exportOptions = false
            let frozen = try job(b, route)
            let snapshot = await frozen.project, options = await frozen.options
            try check(snapshot == b.project && options.mode == .proRes, "Frozen " + route)
            if route == "Toolbar" || route == "Command-E" { try await queue.enqueue(frozen) }
        }
        clip.activateProject(a)
        try check(a.initialDelivery == .mp4 && a.sequence.settings.fpsNumerator == 25, "A settings")
        try await queue.enqueue(job(a, "Podcast"))
        b.deliveryChoice = "mp4"
        clip.activateProject(b)
        let pending = try await queue.snapshot()
        try check(pending.rows.map(\.mode) == ["proRes", "proRes", "mp4"], "Queue drift")
        let bytes = NLEExportOptions(mode: .proRes).estimatedBytes(seconds: 0.6, format: b.sequence.settings, hasAudio: true)
        try check(pending.rows[0].estimate == bytes && pending.rows[1].estimate == bytes, "Queue estimate includes safety margin")
        try await queue.resume()
        for _ in 0..<2000 {
            let result = try await queue.snapshot()
            if let error = result.error { throw Issue(message: error) }
            if result.rows.allSatisfy(\.done) {
                try await image("80-queue", NLEExportQueueView(), .init(width: 736, height: 460))
                print("PASS U01 two projects, 3 shared action calls and two keyboard events, frozen queue")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Issue(message: "Queue timeout")
    }

    static func proxyRefusal(_ project: NLEProject) async throws {
        var frozen = project
        let source = frozen.sources[0]
        let proxy = root.appending(path: "Preview.mov")
        let missing = root.appending(path: "Temporarily offline.mov")
        let destination = root.appending(path: "Proxy refusal.mov")
        let fm = FileManager.default
        try fm.copyItem(at: source.url, to: proxy)
        frozen.sources[0].variants = [NLEVariant(kind: .proxy, url: proxy, originalFingerprint: source.fingerprint!,
            fingerprint: try NLEMedia.fingerprint(proxy), duration: source.duration,
            segments: [.init(originalStart: 0, originalEnd: source.duration, copyStart: 0)])]
        let queue = NLEExportQueue(directory: root.appending(path: "Proxy queue"))
        try await queue.pause()
        let job = try NLEExportJob(project: frozen, sequenceID: frozen.sequences[0].id, to: destination)
        try await queue.enqueue(job)
        try fm.moveItem(at: source.url, to: missing)
        defer { try? fm.moveItem(at: missing, to: source.url) }
        try await queue.resume()
        for _ in 0..<300 {
            let snapshot = try await queue.snapshot()
            if let error = snapshot.error {
                try check(snapshot.paused && !fm.fileExists(atPath: destination.path) && fm.fileExists(atPath: proxy.path),
                          "Proxy used for delivery")
                print("PASS F11 original missing, proxy present and no output", error)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Issue(message: "Proxy refusal timeout")
    }

    static func recovery(_ model: SequenceEditor) async throws {
        let first = model.document!
        let url = first.revision.url
        let backupURL = store.backupURL(for: url)
        let previous = try Data(contentsOf: backupURL)
        let damaged = Data("damaged backup".utf8)
        try damaged.write(to: backupURL, options: .atomic)
        var saving = model.project
        saving.sequences[0].name = "Committed"
        try model.commit(saving)
        model.save(asNew: false)
        // Simulate a later edit arriving before the save task completes.
        var later = saving
        later.sequences[0].name = "Not yet saved"
        try model.commit(later)
        try await wait("Save plus later draft") { model.busy == nil && !model.draftPending }
        let saved = model.document!
        try check(model.dirty && saved.backupWarning != nil && saved.project.sequences[0].name == "Committed" &&
                  model.sequence.name == "Not yet saved", "Save consumed newer edits")
        try check(try Data(contentsOf: backupURL) == damaged, "Damaged backup overwritten")
        let draft = try store.inspect(model.draftRevision!.url)
        try check(draft.project.sequences[0].name == "Not yet saved", "Latest draft lost")
        try previous.write(to: backupURL, options: .atomic)
        model.retryBackup()
        try await wait("Retry") { !model.retryingBackup }
        let backup = try store.automaticBackup(for: url)!
        try check(model.document?.backupWarning == nil && backup.revision.checksum == saved.revision.checksum &&
                  model.dirty && model.draftRevision == draft.revision && model.document?.revision == saved.revision,
                  "Retry changed main or draft")
        model.retryBackup()
        try await wait("Retry again") { !model.retryingBackup }
        try check(try store.automaticBackup(for: url)?.revision == backup.revision, "Backup rewritten by repeated retry")
        try check(try store.inspect(url).revision == saved.revision, "Main rewritten by repeated retry")
        let copy = try store.duplicate(backup.project, to: root.appending(path: "Restored.vnedit"))
        try check(copy.project.id != saved.project.id && copy.project.sequences == saved.project.sequences, "Restore identity")
        let edited = try store.save(later, to: url, replacing: saved.revision)
        model.save(asNew: false)
        try await wait("Conflict") { model.busy == nil }
        try check(model.saveIssue != nil && model.dirty, "Conflict ignored")
        try check(try store.inspect(url).revision == edited.revision, "External edit overwritten")
        let refused = store.backedUp(saved)
        try check(refused.backupWarning != nil, "Outdated backup retry accepted")
        try check(try store.automaticBackup(for: url)?.revision.checksum == edited.revision.checksum, "Stale backup replaced latest")
        print("PASS U05/F05 committed save, damaged backup retained, later edit and draft, repeat retry, independent restore, external conflict, stale retry refused")
    }
    #endif
}
