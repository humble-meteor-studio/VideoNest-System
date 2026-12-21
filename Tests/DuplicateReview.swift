// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

@main @MainActor enum DuplicateReviewChecks {
    static func wait(_ title: String, _ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: title, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(["resumeFolder": false, "archiveSubtitles": true],
                                                 forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!,
                       isDirectory: true).standardizedFileURL
        let disk = root.appendingPathComponent("DuplicateReview-v1.plist")
        let clips = root.appendingPathComponent("Movies", isDirectory: true)
        let protected = clips.appendingPathComponent("Keep", isDirectory: true)
        let a = clips.appendingPathComponent("Keep/Nested/A.mp4")
        let b = clips.appendingPathComponent("KeepMore/B.mp4")
        let c = clips.appendingPathComponent("Other/C.mp4")
        let d = clips.appendingPathComponent("Other/D.mp4")
        let e = clips.appendingPathComponent("Other/E.mp4")
        let f = clips.appendingPathComponent("Other/F.mp4")
        let sidecar = clips.appendingPathComponent("Other/D.en.srt")
        let all = [a, b, c, d, e, f]
        let playback = Playback()
        let review = playback.duplicates
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func group(_ url: URL) -> Int { review.groups.firstIndex { $0.files.contains { $0.url == url } }! }
        func scan() async throws {
            let input = DuplicateScope(root: clips, visible: [], options: FolderOptions())
            review.start(scope: input, recursive: true, visual: false, reviews: playback.reviews)
            try await wait("scan") { review.work == nil }
            precondition(review.exactCount == 2 && review.page == .groups && review.groups.count == 2)
        }
        func resume() async throws {
            precondition(review.hasCheckpoint && !review.remembered && review.scan == nil && exists(disk))
            review.resume(reviews: playback.reviews)
            try await wait("resume") { review.work == nil }
            precondition(review.remembered && review.exactCount == 2 && review.page == .groups)
            precondition(review.scope.contains(clips.path) && !review.canUndo && !playback.canUndoTrash)
            precondition(review.decisions.protected == [DuplicateFact.canonical(protected)])
            precondition(review.decisions.facts[e]?.rating == .keep)
        }

        switch CommandLine.arguments[1] {
        case "save":
            precondition(DuplicateText.count(0, "group") == "0 groups")
            precondition(DuplicateText.count(1, "protected keeper") == "1 protected keeper")
            precondition(DuplicateText.count(2, "video") == "2 videos")
            for (i, url) in all.enumerated() {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(i < 3 ? [1, 2, 3] : [4, 5]).write(to: url, options: .withoutOverwriting)
                let date = Date(timeIntervalSince1970: i < 2 ? 1_600_000_000 : 1_700_000_000)
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            }
            try Data([1]).write(to: sidecar, options: .withoutOverwriting)
            precondition(playback.reviews.setStatus(.keep, for: e))
            try await scan()
            precondition(review.decisions.facts[d]?.sidecars == [sidecar.lastPathComponent])
            let first = group(a), second = group(d)
            review.apply(.oldest)
            precondition(review.choices[first]?.keep == [a, b] && review.choices[first]?.remove == [c])
            precondition(review.choices[second] == nil)
            review.undo()
            precondition(review.choices.isEmpty && !review.canUndo)
            review.apply(.newest)
            precondition(review.choices[first]?.keep == [c] && review.choices[first]?.remove == [a, b])
            review.undo()
            review.apply(.folder, folder: protected)
            precondition(review.choices[first]?.keep == [a] && review.choices[first]?.remove == [b, c])
            precondition(review.choices[second] == nil)
            review.undo()
            review.apply(.volume)
            precondition(review.choices[first]?.keep.count == 1 && review.choices[first]?.remove.count == 2)
            review.undo()
            // Simulate two volume IDs without mounting anything or requiring another disk.
            var rules = review.decisions
            let fact = rules.facts[c]!
            rules.facts[c] = DuplicateFact(identity: fact.identity, device: fact.device! == 0 ? 1 : 0,
                                          sidecars: [], folder: fact.folder, current: true, rating: .unreviewed)
            let perVolume = rules.suggestion(.volume, files: review.groups[first].files)!
            precondition(perVolume.keep.contains(c) && perVolume.keep.count == 2 && perVolume.remove.count == 1)
            rules.facts[a]?.drive = "disk1"
            rules.facts[b]?.drive = "disk1"
            rules.facts[c]?.drive = "disk2"
            precondition(rules.suggestion(.drive, files: review.groups[first].files)?.keep.count == 2)
            rules.facts[c]?.drive = "disk1"
            precondition(rules.suggestion(.drive, files: review.groups[first].files)?.keep.count == 1)
            precondition(rules.suggestion(.volume, files: review.groups[first].files)?.keep.count == 2)
            precondition(rules.lock(DuplicateFile(a)!, exact: false) != nil)
            print("PASS oldest tie, newest, folder boundaries, one and two volume IDs, exact/visual overlap")

            review.show(first)
            review.choose(b, keep: false)
            review.confirm(advance: false)
            precondition(review.plan.isEmpty && review.choice.state == .pending)
            review.choose(a, keep: true)
            review.confirm(advance: false)
            precondition(review.plan.map(\.file.url) == [b]) // c is unmarked.
            review.skip(advance: true)
            precondition(review.index == second && review.plan.isEmpty)
            review.undo()
            precondition(review.index == first && review.plan.map(\.file.url) == [b])
            review.apply(.redundant)
            precondition(review.choices[second]?.keep == [d, e] && review.choices[second]?.remove == [f])
            precondition(review.choices[first]?.remove == [b])
            review.protect(b.deletingLastPathComponent())
            precondition(review.choices[first] == DuplicateDecision(keep: [a]) && !review.canUndo)
            precondition(review.recheck == [first])
            review.choose(b, keep: false)
            precondition(review.choice.remove.isEmpty)
            review.protect(nil)
            review.apply(.redundant)
            precondition(review.choices[first] == DuplicateDecision(keep: [a]) && review.recheck == [first])
            review.protect(root)
            precondition(review.recheck == [first, second])
            review.nextRecheck()
            precondition(review.index == second)
            review.nextRecheck()
            precondition(review.index == first)
            review.protect(nil)
            review.skip(advance: false)
            precondition(review.recheck == [second])
            review.undo()
            precondition(review.recheck == [first, second])
            review.show(second)
            precondition(review.choice == DuplicateDecision(keep: [d, e]) && !review.needsRescan)
            review.choose(f, keep: false)
            review.confirm(advance: false)
            precondition(review.recheck == [first])
            print("PASS recheck navigation, protection, Quick Picks exclusion, skip, undo and confirmation")
            review.show(second)
            review.choose(e, keep: false)
            precondition(review.choice.keep == [d, e] && review.choice.remove == [f])
            review.keepAll(advance: false)
            precondition(review.plan.isEmpty)
            review.undo()
            review.protect(protected)
            review.show(first)
            review.select(c)
            review.keepThis(advance: false)
            precondition(review.choice.keep == [a, c] && review.choice.remove == [b])
            precondition(Set(review.plan.map(\.file.url)) == [b, f] && review.reviewed == 2)
            precondition(review.recheck.isEmpty)
            print("PASS explicit keep, unmarked files, skip, undo, protected folders, subtitles and Review Keep")

            await review.shutdown()
            precondition(!review.remembered && !exists(disk))
            review.remember(true)
            try await wait("opt in") { review.hasCheckpoint && exists(disk) }
            review.remember(false)
            try await wait("opt out") { !review.hasCheckpoint && !exists(disk) }
            review.remember(true)
            review.show(second)
            review.select(f)
            await review.shutdown()
            playback.reviews.flush()
            precondition(exists(disk) && review.saveError == nil && all.allSatisfy(exists))
            print("PASS no default checkpoint, opt in, opt out and flush last selection on quit")

        case "resume":
            // Simulate a v1 checkpoint saved before recheck markers existed.
            let data = try Data(contentsOf: disk)
            var old = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
            old.removeValue(forKey: "recheck")
            try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0).write(to: disk, options: .atomic)
            try await resume()
            precondition(review.recheck.isEmpty)
            precondition(review.index == group(d) && review.selected == f && review.reviewed == 2)
            precondition(Set(review.plan.map(\.file.url)) == [b, f] && all.allSatisfy(exists))
            await review.shutdown()
            try fm.moveItem(at: b, to: root.appendingPathComponent("Prior.mp4"))
            try Data([1, 2, 3]).write(to: b, options: .withoutOverwriting)
            print("PASS new process reads saved selection, decisions, rating and protection without moving files")

        case "changed":
            try await resume()
            precondition(review.decisions.facts[b]?.current == false && review.notice != nil)
            precondition(review.notice?.hasPrefix("1 file changed") == true && review.recheck == [group(a)])
            review.nextRecheck()
            precondition(review.index == group(a))
            await review.shutdown()
            let resumed = DuplicateReview(directory: root)
            resumed.resume(reviews: playback.reviews)
            try await wait("recheck after restart") { resumed.work == nil }
            precondition(resumed.recheck == [group(a)] && resumed.plan.map(\.file.url) == [f])
            await resumed.shutdown()
            print("PASS single reset persists through another restart, unaffected plan intact")
            precondition(review.choice == DuplicateDecision(keep: [a, c]) && review.reviewed == 1 && review.plan.map(\.file.url) == [f])
            precondition(review.needsRescan && resumed.needsRescan)
            review.choose(c, keep: true) // Uncheck the saved Keep, then try to mark C.
            review.choose(c, keep: false)
            precondition(review.choice.remove.isEmpty && review.removalLock(DuplicateFile(c)!) != nil)
            review.keepThis(advance: true)
            precondition(review.notice == DuplicateReview.rescanMessage && review.index == group(a))
            review.confirm(advance: true)
            precondition(review.choice.state == .pending && review.recheck == [group(a)])
            precondition(review.notice == DuplicateReview.rescanMessage && review.plan.map(\.file.url) == [f])
            review.skip(advance: false)
            precondition(review.choice.state == .skipped && review.recheck.isEmpty)
            review.undo()
            review.keepAll(advance: false)
            precondition(review.choice.keep == [a,b,c] && review.recheck.isEmpty)
            review.undo()
            precondition(review.recheck == [group(a)] && review.plan.map(\.file.url) == [f])
            print("PASS stale triple blocks staging and confirmation, allows Skip and Keep All, preserves unrelated plan")
            review.reviewPlan(playback.reviews)
            precondition(review.page == .confirm && all.allSatisfy(exists))
            review.move(playback, archive: "Done")
            try await wait("archive") { review.work == nil && !playback.fileOperation && !review.moving }
            let archived = clips.appendingPathComponent("Other/Done/F.mp4")
            precondition(review.page == .report && review.report.count == 1 && review.report[0].canUndo)
            precondition(review.report[0].url == f && !exists(f) && exists(archived) && exists(sidecar))
            precondition(playback.canUndoTrash && !review.canUndo && review.plan.isEmpty)
            precondition(review.canUndoCleanup(playback) && review.restored.isEmpty)
            playback.undoTrash()
            try await wait("undo archive") { !playback.fileOperation }
            precondition(!playback.canUndoTrash && all.allSatisfy(exists) && !exists(archived) && exists(sidecar))
            precondition(!review.canUndoCleanup(playback) && review.restored == [f])
            print("PASS replacement after restart invalidates only its group, confirmation, archive, report and undo")
            review.clear()
            precondition(review.recheck.isEmpty)
            await review.shutdown()
            precondition(review.scan == nil && review.groups.isEmpty && review.report.isEmpty)
            precondition(!review.available && !review.remembered && !exists(disk))
            precondition(review.index == 0 && review.scope.isEmpty && review.selected == nil && review.partner == nil)
        case "cleared":
            precondition(!review.hasCheckpoint && !review.available && !exists(disk))
            review.resume(reviews: playback.reviews)
            precondition(review.work == nil && review.scan == nil && all.allSatisfy(exists) && exists(sidecar))
            print("PASS Clear persists across relaunch and leaves media intact")

            try await scan()
            review.apply(.redundant)
            precondition(review.plan.contains { $0.file.url == f })
            precondition(playback.reviews.setStatus(.keep, for: f))
            review.reviewPlan(playback.reviews)
            precondition(!review.plan.contains { $0.file.url == f } && review.choices[group(d)] == DuplicateDecision(keep: [d,e]))
            precondition(review.page == .groups && review.index == group(d) && review.notice?.contains("protection changed") == true)
            precondition(review.recheck == [group(d)])
            review.remember(true)
            await review.shutdown()
            let fresh = DuplicateReview(directory: root)
            precondition(fresh.hasCheckpoint && !fresh.remembered)
            fresh.start(scope: DuplicateScope(root: clips, visible: [], options: FolderOptions()),
                        recursive: true, visual: false, reviews: playback.reviews)
            try await wait("new scan replaces old checkpoint") { fresh.work == nil && !fresh.hasCheckpoint }
            await fresh.shutdown()
            playback.reviews.flush()
            precondition(fresh.exactCount == 2 && fresh.choices.isEmpty && !fresh.remembered && !exists(disk))
            print("PASS late Keep rating invalidates a plan and a fresh unsaved scan retires the old checkpoint")
        default: preconditionFailure("Unknown test phase")
        }
    }
}
