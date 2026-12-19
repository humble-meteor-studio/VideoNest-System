// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SequenceDependencyChecks {
    struct Failure: Error { let message: String }

    static func check(_ condition: Bool, _ why: String) throws {
        guard condition else { throw Failure(message: why) }
    }

    static func blocked(_ names: [String], stale: Bool = false, _ action: () throws -> Void) throws {
        do { try action() }
        catch let warning as SequenceDependencies.Warning {
            let text = warning.localizedDescription
            try check(warning.unchecked == stale && names.allSatisfy(text.contains)
                      && text.contains("Unregistered projects"), text)
            return
        }
        throw Failure(message: "Unprotected file")
    }

    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    @MainActor static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let session = ReviewStore.storageDirectory
        guard root.lastPathComponent.hasPrefix("vn-dependencies."),
              session.path == root.appendingPathComponent("session").path else { exit(2) }
        let video = root.appendingPathComponent("source.mov")
        let alias = root.appendingPathComponent("link", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        let similar = root.appendingPathComponent("copies/source.mov")
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let deps = SequenceDependencies.shared
        let store = NLEDocumentStore(directory: session)
        let owner = UUID()
        let source = try await NLEImport.scan(video)
        let track = NLETrack(name: "V1", kind: .video, clips: [
            .init(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        ])
        let sequence = NLESequence(name: "Assembly", settings: .init(width: 384, height: 192), tracks: [track])
        let project = NLEProject(sources: [source], sequences: [sequence])
        let job = try NLEExportJob(project: project, sequenceID: sequence.id, to: root.appendingPathComponent("out.mov"))
        try await job.start()
        try blocked(["active export"]) { try deps.check(video) }
        try blocked(["active export"]) { try deps.check(alias.appendingPathComponent("source.mov")) }
        try deps.check(similar)
        await job.cancel()
        _ = try? await job.wait()
        try deps.check(video)
        deps.setOpen(project, owner: owner)
        try blocked(["open project", "Assembly"]) { try deps.check(video) }
        deps.close(owner: owner)
        let draft = try store.saveDraft(project)
        try blocked(["recovery draft"]) { try deps.check(video) }
        try store.clearDraft(draft.revision)
        try deps.check(video)
        print("PASS live export by path and inode, cancellation, open editor and recovery draft")

        let url = root.appendingPathComponent("One.vnedit")
        try store.save(project, to: url)
        try store.save(project, to: root.appendingPathComponent("Two.vnedit"))
        let names = ["One", "Two"]
        let cold = SequenceDependencies(directory: session, active: { [] })
        try blocked(names) { try cold.check(video) }
        try Data(contentsOf: url).write(to: url, options: .atomic)
        try blocked(names, stale: true) { try deps.check(video) }
        _ = try store.open(url)
        try blocked(names) { try deps.check(video) }
        try deps.check(similar)
        print("PASS shared source, cold index, external change, reopen, independent same-name identical media")

        let target = VideoFileTarget(url: video, selection: try MediaSelection(video), session: UUID())
        try blocked(names) { _ = try MediaArchive.move(video, toFolderNamed: "Protected") }
        try blocked(names) { _ = try MediaMove.trash(video) { throw Failure(message: "Reached Trash") } }
        try blocked(names) { _ = try MediaMove.relocate(target, to: root.appendingPathComponent("renamed.mov"), renaming: true) }
        try blocked(names) { _ = try MediaMove.relocate(target, to: archive.appendingPathComponent("source.mov"), renaming: false) }
        guard let id = ReviewStore.identity(for: video), let original = DuplicateFile(video),
              let keeper = DuplicateFile(similar) else { throw Failure(message: "Missing test identity") }
        let candidate = try ReviewCleanup.Candidate(video, identity: id, archiveName: "Protected", includeSRT: false, protection: .init())
        let review = await ReviewCleanup.perform([candidate], trash: false, directory: session,
                                                 approved: { _ in true }, progress: { _ in })
        let rows = try CleanupJournal(directory: session).history()
        try check(review.error == nil && review.removed.isEmpty && rows.first?.state == .skipped &&
                  rows.first?.message.contains("One") == true, "Review cleanup")
        let duplicates = await DuplicateCleanup.perform([(original, keeper, false)], archiveFolder: "Protected",
                                                         isKept: { _ in false }, progress: { _ in })
        try check(duplicates.moves.isEmpty && duplicates.results.first?.message.contains("Two") == true &&
                  !fm.fileExists(atPath: root.appendingPathComponent("Protected").path), "Duplicate cleanup")
        print("PASS Archive, Trash preflight, Rename, Move, Review Cleanup and Duplicate Review")

        try blocked(["collection", "Draft"]) {
            _ = try MediaMove.archive(similar, subtitles: [], into: archive) {
                deps.setCollection(name: "Draft", urls: [similar], owner: owner)
            }
        }
        deps.close(owner: owner)
        let cancelled = Task {
            try MediaMove.archive(similar, subtitles: [], into: archive) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { _ = try await cancelled.value; throw Failure(message: "Moved after cancellation") }
        catch is CancellationError {}
        let move = try MediaMove.archive(similar, subtitles: [], into: archive)
        deps.setCollection(name: "New", urls: [move.destination], owner: owner)
        try blocked(["collection", "New"]) { try move.restore() }
        deps.close(owner: owner)
        try move.restore()
        print("PASS registration during confirmation, interrupted transfer, guarded Undo and successful Undo")
        try await checkScenes(session, video, similar)
    }

    static func checkScenes(_ directory: URL, _ video: URL, _ other: URL) async throws {
        var collection = try SceneCollection.load(directory: directory)
        collection.name = "Rain"
        let a = try collection.add(url: video, start: 0, end: 1, name: "One")
        let b = try collection.add(url: other, start: 1, end: 2, name: "Two")
        try collection.move(b, to: 0)
        try collection.rename(a, to: "Another")
        try collection.update(b, start: 0.5, end: 1.5, name: "First")
        collection.lastSource = video
        collection.lastSeconds = 1.25
        try collection.save(directory: directory)
        let cold = SequenceDependencies(directory: directory, active: { [] })
        try blocked(["collection", "Rain"]) { try cold.check(other) }
        var restored = try SceneCollection.load(directory: directory)
        try check(restored.scenes == collection.scenes && restored.selected == b && restored.duration == 2 &&
                  restored.lastSource == video && restored.lastSeconds == 1.25, "Lost collection state")
        let project = try await restored.makeProject()
        try check(project.sequences.first?.name == "Rain" &&
                  project.sequences[0].tracks[0].clips.map(\.name) == ["First", "Another"], "Lost names or order")
        try restored.remove(b)
        try restored.save(directory: directory)
        try cold.check(other)
        do {
            try collection.save(directory: directory)
            throw Failure(message: "Overwrote newer selection")
        } catch NLEDocument.Failure.conflict {}
        let copy = try Data(contentsOf: other)
        try copy.write(to: other, options: .atomic)
        do {
            _ = try await collection.makeProject()
            throw Failure(message: "Accepted replaced file")
        } catch SceneCollection.Failure.changed {}
        print("PASS scene order and names, resume, cold move protection, conflict and replaced media")
    }
}
