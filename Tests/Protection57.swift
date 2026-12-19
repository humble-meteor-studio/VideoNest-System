// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main @MainActor enum Protection57 {
    struct Failure: Error { let message: String }

    static func require(_ value: Bool, _ why: String) throws {
        if !value { throw Failure(message: why) }
    }

    static func blocked(_ expected: String? = nil, _ action: () throws -> Void) throws {
        do { try action() }
        catch let warning as SequenceDependencies.Warning {
            if let expected {
                try require(!warning.unchecked && warning.affected.contains { $0.contains(expected) }, warning.localizedDescription)
            } else {
                try require(warning.unchecked && warning.affected.isEmpty, warning.localizedDescription)
            }
            return
        }
        throw Failure(message: "Missing warning for " + (expected ?? "unreadable project"))
    }

    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        func path(_ file: String) -> URL { cwd.appendingPathComponent(file) }
        let profile = ReviewStore.storageDirectory
        let seed = CommandLine.arguments[1] == "seed"
        guard cwd.lastPathComponent.hasPrefix("vn-protection57."),
              profile.path == path(seed ? "VideoNest System 8.0 Development" : "VideoNest System 3").path else { exit(2) }
        let active = path("active.mov"), old = path("old.mov"), proxy = path("proxy.mov")
        let queued = path("queued.mov"), independent = path("independent.mov"), quick = path("quick.mov")
        let file = path("projects/Edit.vnedit")
        let portable = path("Portable/Project.vnedit")
        let quickFile = path("projects/Quick.vnedit")
        let reader = SequenceDependencies.shared
        if seed {
            let store = NLEDocumentStore(directory: profile)
            var initial = try await ProjectLaunch.selection([old])
            let source = initial.sources[0]
            let variant = NLEVariant(kind: .proxy, url: proxy, originalFingerprint: source.fingerprint!,
                                     fingerprint: try NLEMedia.fingerprint(proxy), duration: source.duration,
                                     segments: [.init(originalStart: 0, originalEnd: source.duration, copyStart: 0)])
            initial.sources[0].variants = [variant]
            let before = try store.save(initial, to: file)
            var current = try await ProjectLaunch.selection([active])
            current.id = initial.id
            _ = try store.save(current, to: file, replacing: before.revision)
            let pending = try await ProjectLaunch.selection([queued])
            let job = try NLEExportJob(project: pending, sequenceID: pending.sequences[0].id, to: path("out.mov"))
            try await NLEExportQueue.shared.pause()
            try await NLEExportQueue.shared.enqueue(job)
            let timeline = EditTimeline(try await EditTimeline.source(quick), at: 0)
            _ = try await EditProject(timeline: timeline, expanded: false, zoom: 1).save(to: quickFile)
            let plan = try await NLEPortable.prepare(initial, selected: [source.id, variant.id])
            _ = try await NLEPortable.collect(plan, to: cwd.appending(path: "Portable", directoryHint: .isDirectory))
            return
        }
        if CommandLine.arguments[1] == "corrupt" {
            try blocked { try reader.check(independent) }
            print("PASS S05 corrupt export journal fails closed")
            return
        }
        let user = UserDefaults.standard
        func protect(_ enabled: Bool, _ folders: [String] = []) {
            user.setVolatileDomain(["protectEarlierStudioProfiles": enabled,
                                    "protectAdditionalStudioFolders": folders.map { path($0).path }],
                                   forName: UserDefaults.argumentDomain)
        }
        #if VN_BASELINE56
        protect(true)
        for url in [active, old, queued] { try reader.check(url) }
        try fm.moveItem(at: quickFile, to: path("Quick.vnedit"))
        protect(false, ["projects"])
        try blocked("Edit") { try reader.check(active) }
        try reader.check(old)
        try fm.moveItem(at: path("Quick.vnedit"), to: quickFile)
        try blocked { try reader.check(independent) }
        protect(false, ["Portable"])
        try blocked { try reader.check(independent) }
        print("PASS reproduced 56 missing profile and revision protections, Quick Edit and portable false warnings")
        #else
        try require(reader.needsProtectionChoice, "No first-run choice")
        protect(true)
        try require(!reader.needsProtectionChoice, "Choice repeated")
        for url in [active, old, proxy] { try blocked("Edit") { try reader.check(url) } }
        try blocked("active export") { try reader.check(queued) }
        try reader.check(independent)
        protect(false)
        try require(!reader.needsProtectionChoice, "Explicit opt-out ignored")
        for url in [active, old, proxy, queued] { try reader.check(url) }
        print("PASS S01 S03 public cold start, explicit on/off, active, previous, variant and paused job")
        protect(false, ["projects", "Portable"])
        for url in [active, old, proxy] { try blocked("Edit") { try reader.check(url) } }
        try blocked("Quick") { try reader.check(quick) }
        try reader.check(queued)
        try reader.check(independent)
        guard let manifest = try await NLEPortable.open(portable), let first = manifest.sources.first,
              let variant = first.variants.first else { throw Failure(message: "Missing portable fixture") }
        for url in [first.url, variant.url] { try blocked("Project") { try reader.check(url) } }
        protect(false, ["Portable"])
        for url in [old, proxy] { try reader.check(url) }
        print("PASS S02 S04 mixed folders, Quick Edit, Studio revisions, variants, portable copies only")
        protect(false, ["projects"])
        let moved = path("Moved.vnedit")
        try fm.moveItem(at: quickFile, to: moved)
        try reader.check(quick)
        try fm.copyItem(at: file, to: quickFile)
        try reader.check(quick)
        try Data(contentsOf: moved).write(to: quickFile, options: .atomic)
        try blocked("Quick") { try reader.check(quick) }
        try Data("unknown".utf8).write(to: quickFile)
        try blocked { try reader.check(independent) }
        try Data(contentsOf: moved).write(to: quickFile, options: .atomic)
        try reader.check(independent)
        let offline = path("Offline")
        try fm.moveItem(at: path("projects"), to: offline)
        try blocked { try reader.check(independent) }
        try fm.moveItem(at: offline, to: path("projects"))
        try reader.check(independent)
        try blocked("Quick") { try reader.check(quick) }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: quickFile.path)
        try blocked { try reader.check(independent) }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: quickFile.path)
        try reader.check(independent)
        print("PASS S05 moved, replaced and corrupt document, folder disconnection, lost and restored access")
        let target = VideoFileTarget(url: old, selection: try MediaSelection(old), session: UUID())
        try blocked("Edit") { _ = try MediaArchive.move(old, toFolderNamed: "Protected") }
        try blocked("Edit") { _ = try MediaMove.trash(old) { throw Failure(message: "Reached Trash") } }
        try blocked("Edit") { _ = try MediaMove.relocate(target, to: path("renamed.mov"), renaming: true) }
        try blocked("Edit") { _ = try MediaMove.relocate(target, to: path("target/old.mov"), renaming: false) }
        guard let id = ReviewStore.identity(for: old), let duplicate = DuplicateFile(old),
              let keeper = DuplicateFile(independent) else { throw Failure(message: "Missing identity") }
        let candidate = try ReviewCleanup.Candidate(old, identity: id, archiveName: "Protected", includeSRT: false, protection: .init())
        let review = await ReviewCleanup.perform([candidate], trash: false, directory: profile,
                                                 approved: { _ in true }, progress: { _ in })
        let rows = try CleanupJournal(directory: profile).history()
        try require(review.error == nil && review.removed.isEmpty && rows.first?.state == .skipped &&
                    rows.first?.message.contains("Edit") == true, "Review cleanup")
        let duplicates = await DuplicateCleanup.perform([(duplicate, keeper, false)], archiveFolder: "Protected",
                                                         isKept: { _ in false }, progress: { _ in })
        try require(duplicates.moves.isEmpty && duplicates.results.first?.message.contains("Edit") == true,
                    "Duplicate cleanup")
        let original = try MediaSelection(independent)
        let archive = path("target")
        let late = path("projects/Late.vnedit")
        let timeline = EditTimeline(try await EditTimeline.source(independent), at: 0)
        let lateDocument = try JSONEncoder().encode(EditProject(timeline: timeline, expanded: false, zoom: 1))
        try blocked("Late") {
            _ = try MediaMove.archive(independent, subtitles: [], into: archive) {
                try lateDocument.write(to: late, options: .withoutOverwriting)
            }
        }
        try fm.moveItem(at: late, to: path("Late.vnedit"))
        let parked = path("parked.mov")
        do {
            _ = try MediaMove.archive(independent, subtitles: [], into: archive) {
                try fm.moveItem(at: independent, to: parked)
                try fm.copyItem(at: parked, to: independent)
            }
            throw Failure(message: "Moved replacement")
        } catch MediaMove.MoveError.changed {}
        try require(try MediaIdentity(independent) != original.file && MediaIdentity(parked) == original.file,
                    "Missing replacement or original")
        try fm.moveItem(at: independent, to: path("replacement.mov"))
        try fm.moveItem(at: parked, to: independent)
        let move = try MediaMove.archive(independent, subtitles: [], into: archive)
        try require(try MediaIdentity(move.destination) == original.file, "Moved wrong copy")
        try move.restore()
        try require(try MediaSelection(independent) == original && MediaSelection(old) == target.selection, "Wrong restored copy")
        print("PASS S06 archive, Trash preflight, rename, move, Review, duplicates, new project or replacement before commit, independent Undo")
        #endif
    }
}
