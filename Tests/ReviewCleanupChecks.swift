// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CryptoKit

@main @MainActor enum ReviewCleanupChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(["archiveSubtitles": true, "resumeFolder": false,
            PlayerPreferences.archiveFolder: "Done"], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!,
                       isDirectory: true).resolvingSymlinksInPath()
        func file(_ path: String, _ bytes: String = "fixture") throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes.utf8).write(to: url, options: .withoutOverwriting)
            return url
        }
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func hash(_ url: URL) -> SHA256.Digest { SHA256.hash(data: try! Data(contentsOf: url)) }
        func plan(_ url: URL) throws -> ReviewCleanup.Candidate {
            try .init(url, identity: ReviewStore.identity(for: url)!, archiveName: "Done",
                      includeSRT: true, protection: .init())
        }
        func journal() throws -> CleanupJournal { try CleanupJournal(directory: root) }
        func latest(_ source: URL) -> CleanupReceipt {
            let folder = try! MediaIdentity(source.deletingLastPathComponent(), directory: true)
            return try! journal().history().first {
                $0.source.lastPathComponent == source.lastPathComponent && $0.expected.folder == folder
            }!
        }
        var removed = Set<URL>()
        func restore(_ rows: [CleanupReceipt]) throws {
            try journal().restore(Set(rows.map(\.id)), removing: &removed)
        }
        func run(_ items: [ReviewCleanup.Candidate], exclude: URL? = nil) async -> Set<URL> {
            let result = await ReviewCleanup.perform(items, trash: false, directory: root,
                                                    approved: { $0.id != exclude }, progress: { _ in })
            precondition(result.error == nil, result.error ?? "")
            return result.removed
        }
        let a = try file("Clips/A.mp4"), b = try file("Clips/B.mp4"), c = try file("Clips/C.mp4")
        let s = try file("Clips/A.en.srt", "subtitle")
        let selected = try [plan(a), plan(b)]
        let before = [a,b,c,s].map(hash)
        let extra = try file("Clips/Incoming.mov")
        let moved = await run(selected)
        precondition(moved == [a,b] && exists(c) && exists(extra) && !exists(s))
        let rows = try journal().history()
        precondition(rows.count == 3 && rows.allSatisfy { $0.state == .moved })
        try restore([latest(a)])
        precondition(exists(a) && !exists(b) && !exists(s))
        try restore(rows)
        precondition(before == [a,b,c,s].map(hash))
        print("PASS subset, new and unselected files untouched, subtitle, reopen, individual + batch restore, SHA-256")

        let item = try plan(a)
        var row = CleanupReceipt(batch: UUID(), date: Date(), source: a, expected: item.video.selection, folder: item.folder)
        row.state = .pending
        row.destinationFolder = item.existing
        try journal().save([row], new: true)
        precondition(latest(a).state == .queued && exists(a))
        let move = try MediaMove.archive(a, subtitles: [], into: item.folder)
        precondition(latest(a).state == .moved && !exists(a))
        let conflict = try file("Clips/A.mp4", "different")
        let different = hash(conflict)
        try restore([row])
        precondition(hash(a) == different && exists(move.destination))
        try fm.moveItem(at: conflict, to: root.appendingPathComponent("Conflict.mp4"))
        let old = root.appendingPathComponent("Offline")
        try fm.moveItem(at: item.folder, to: old)
        precondition(latest(a).restoreIssue != nil && !exists(a))
        try fm.moveItem(at: old, to: item.folder)
        try restore([row])
        // A legacy receipt has no evidence that A.en.srt was left here intentionally.
        precondition(!exists(a) && !latest(a).canRestore && latest(a).message.contains("A.en.srt"))
        let held = root.appendingPathComponent("Held.srt")
        try fm.moveItem(at: s, to: held)
        try restore([row])
        precondition(hash(a) == before[0])
        try fm.moveItem(at: held, to: s)
        print("PASS pre/post rename interruptions, no auto-restore, collision and unavailable directory")

        let changed = try plan(a), subtitleChanged = try plan(b)
        try Data("changed".utf8).write(to: a)
        _ = try file("Clips/B.srt")
        let skipped = await run([changed, subtitleChanged, try plan(c)], exclude: c)
        precondition(skipped.isEmpty && [a,b,c].allSatisfy { latest($0).state == .skipped })
        let d = try file("Clips/D.mov")
        let linked = try plan(d)
        try fm.linkItem(at: d, to: root.appendingPathComponent("Hard.mov"))
        let e = try file("Clips/E.mov")
        let name = try file("Clips/Done/E.mov", "conflict")
        let untouched = hash(name)
        let blocked = await run([linked, try plan(e)])
        precondition(blocked.isEmpty && exists(d) && exists(e) && untouched == hash(name))
        let group = try file("Clips/G.insv")
        precondition((try? plan(group)) == nil)
        print("PASS changed source, new subtitle, changed rating, hard link, occupied destination and grouped camera")

        let f = try file("Clips/F.mp4")
        _ = await run([try plan(f)])
        let changedArchive = latest(f)
        try Data("replacement".utf8).write(to: changedArchive.destination!)
        try restore([changedArchive])
        precondition(!exists(f) && latest(f).restoreIssue != nil)
        // No real Trash access. Model a successful receipt whose destination disappeared.
        let g = try file("Clips/G.mp4")
        var gone = CleanupReceipt(batch: UUID(), date: Date(), source: g, expected: try MediaSelection(g), folder: nil)
        let mock = try MediaMove.archive(g, subtitles: [], into: item.folder)
        try gone.recordMove(to: mock.destination)
        try journal().save([gone], new: true)
        try fm.moveItem(at: mock.destination, to: root.appendingPathComponent("Elsewhere"))
        try restore([gone])
        precondition(!exists(g) && latest(g).restoreIssue?.contains("Emptied Trash") == true)
        try journal().clear()
        let empty = try journal().history()
        precondition(empty.isEmpty && exists(c))
        print("PASS changed destination, simulated missing Trash item and clearing history only")

        let first = try file("Review/First.mov"), second = try file("Review/Second.mov")
        let kept = try file("Review/Kept.mov")
        let playback = Playback()
        playback.player.isMuted = true
        playback.open([first,second,kept], expandSingle: false)
        for _ in 0..<300 where playback.visibleFiles.count != 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(playback.visibleVideoCount == 3)
        precondition(playback.reviews.setStatus(.removeLater, for: first))
        precondition(playback.reviews.setStatus(.removeLater, for: second))
        precondition(playback.reviews.setStatus(.keep, for: kept))
        var preview = try await ReviewCleanup.preview(playback)
        precondition(preview.totals[.removeLater]?.count == 2 && preview.totals[.keep]?.bytes == 7)
        precondition((try? preview.selection([first,kept])) == nil)
        let frozen = try preview.selection([first,second])
        preview.totals[.removeLater]?.count += 1
        precondition((try? preview.selection([first])) == nil)
        print("PASS visible list, totals by rating and rejection of mismatched counts or unexpected selections")

        let work = Task {
            await ReviewCleanup.perform(frozen, trash: false, directory: root, approved: {
                playback.reviews.duplicateRating($0.identity) == .removeLater
            }, progress: { message in
                if message.contains("Checking 2") { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let stopped = await work.value
        let one = frozen[0].id, two = frozen[1].id
        precondition(stopped.removed == [one] && exists(kept) && exists(two))
        precondition(latest(one).state == .moved && latest(two).state == .queued)
        try restore([latest(one),latest(two)])
        precondition(exists(one) && exists(two))
        playback.close()
        print("PASS cancellation between videos, remaining and moved counts after reopening")

        let duplicate = (DuplicateFile(first)!, DuplicateFile(kept)!, true)
        let report = await DuplicateCleanup.perform([duplicate], archiveFolder: "Done",
                                                     isKept: { _ in false }, progress: { _ in })
        precondition(report.moves.count == 1 && exists(kept) && latest(first).duplicate)
        try restore([latest(first)])
        precondition(exists(first) && hash(first) == hash(kept))
        print("PASS Duplicate Review history and restore with a verified keeper")

        let movie = try file("Pair/Film.mov", "movie")
        let english = try file("Pair/Film.en.srt", "english")
        let swedish = try file("Pair/Film.sv.srt", "swedish")
        let other = try file("Other/Film.mov", "independent")
        let otherSub = try file("Other/Film.srt", "independent subtitle")
        let originals = [movie, english, swedish, other, otherSub]
        let hashes = originals.map(hash)
        let archived = await run([try plan(movie), try plan(other)])
        precondition(archived == [movie,other] && !originals.contains(where: exists))
        let batch = latest(movie).batch
        func current() throws -> [CleanupReceipt] { try journal().history().filter { $0.batch == batch } }
        let frozenRows = try current()
        precondition(frozenRows.count == 5 && frozenRows.allSatisfy(\.canRestore))
        let replacement = try file("Pair/Film.mov", "other movie")
        let replacementHash = hash(replacement)
        let eligible = try current().filter(\.canRestore)
        precondition(eligible.count == 2 && eligible.allSatisfy { $0.videoSource == other })
        precondition(latest(english).message.contains(movie.path))
        try restore(eligible)
        precondition(hash(other) == hashes[3] && hash(otherSub) == hashes[4])
        precondition(!exists(english) && !exists(swedish) && hash(movie) == replacementHash)
        try fm.moveItem(at: replacement, to: root.appendingPathComponent("Replacement.mov"))
        let sameStem = try file("Pair/Film.mp4", "different container")
        let incomingHash = hash(sameStem)
        let blockedRows = try current().filter { $0.videoSource == movie }
        precondition(blockedRows.count == 3 && blockedRows.allSatisfy {
            !$0.canRestore && $0.message.contains("Film.mp4") && $0.message.contains("Film.mov")
        })
        try restore(frozenRows)
        precondition(!exists(movie) && !exists(english) && !exists(swedish) && hash(sameStem) == incomingHash)
        try fm.moveItem(at: sameStem, to: root.appendingPathComponent("OtherContainer.mp4"))
        print("PASS alternate movie extension blocks both linked subtitles and stale selections")
        let wrong = try file("Pair/Film.sv.srt", "different subtitle")
        let wrongHash = hash(wrong)
        try restore(frozenRows)
        precondition(!exists(movie) && !exists(english) && hash(wrong) == wrongHash && !latest(movie).canRestore)
        try fm.moveItem(at: wrong, to: root.appendingPathComponent("Replacement.srt"))
        try restore([latest(english)])
        precondition(!exists(english))
        try restore(try current().filter(\.canRestore))
        precondition(originals.map(hash) == hashes)
        print("PASS linked video and two subtitles, conflicts in either direction, late conflict, independent folder, retry and SHA-256")

        _ = await run([try plan(movie)])
        let oldBatch = latest(movie).batch
        var legacy = try journal().history().filter { $0.batch == oldBatch }
        for i in legacy.indices { legacy[i].videoSource = nil }
        try journal().save(legacy)
        precondition(latest(english).videoSource == movie)
        try restore([latest(movie)])
        precondition(exists(movie) && latest(english).canRestore)
        let parked = root.appendingPathComponent("Parked.mov")
        try fm.moveItem(at: movie, to: parked)
        _ = try file("Pair/Film.mov", "substitute")
        try restore(legacy)
        precondition(!exists(english) && !exists(swedish) && !latest(english).canRestore)
        try fm.moveItem(at: movie, to: root.appendingPathComponent("Substitute.mov"))
        try fm.moveItem(at: parked, to: movie)
        try restore(legacy)
        precondition(originals.map(hash) == hashes)
        print("PASS legacy receipt without videoSource, individual video restore, replacement isolation and recovery")

        let episode = try file("Series/Episode.01.mp4", "episode")
        let base = try file("Series/Episode.mov", "trailer")
        let sub = try file("Series/Episode.01.srt", "episode subtitle")
        let region = try file("Series/Episode.01.sv-SE.srt", "regional")
        let vtt = try file("Series/Episode.01.vtt", "WEBVTT")
        let series = [episode, base, sub, region, vtt]
        let seriesHashes = series.map(hash)
        let numbered = try plan(episode), trailer = try plan(base)
        // Foundation can report /tmp and /private/tmp for the same directory.
        let moving = try Set(numbered.included.map { try MediaIdentity($0) })
        let expectedMoving = try Set([sub,region].map { try MediaIdentity($0) })
        let listed = Set(numbered.subtitles.map { $0.selection.file })
        let expectedListed = try Set([sub,region,vtt].map { try MediaIdentity($0) })
        precondition(moving == expectedMoving && trailer.subtitles.isEmpty && listed == expectedListed)
        let sent = await run([trailer, numbered])
        precondition(sent == [episode,base] && !exists(sub) && !exists(region) && exists(vtt))
        let episodeBatch = latest(episode).batch
        var oldRows = try journal().history().filter { $0.batch == episodeBatch }
        precondition(oldRows.count == 4)
        for i in oldRows.indices { oldRows[i].videoSource = nil }
        try journal().save(oldRows)
        precondition(latest(sub).videoSource == episode && latest(region).videoSource == episode)
        try restore(oldRows)
        precondition(series.map(hash) == seriesHashes)
        print("PASS numbered episode, regional SRT, VTT stays, legacy grouping, 5 SHA-256")

        let clip = try file("Conflicts/Clip.mp4", "original")
        let sidecar = try file("Conflicts/Clip.sv-SE.srt", "caption")
        let independent = try file("Conflicts/Independent.mp4", "independent")
        let occupied = try file("Conflicts/Done/Clip.mov", "prior movie")
        let saved = [clip,sidecar,independent,occupied].map(hash)
        let conflictItem = try plan(clip), ok = try plan(independent)
        precondition(conflictItem.archiveIssue?.contains(occupied.path) == true && ok.archiveIssue == nil)
        var mixed = ReviewCleanup.Plan()
        mixed.files = [clip,independent]
        mixed.candidates = [conflictItem,ok]
        mixed.totals[.removeLater] = .init(count: 2)
        let archiveOnly = try mixed.selection(Set(mixed.files))
        let trashOnly = try mixed.selection(Set(mixed.files), trash: true)
        precondition(archiveOnly.map(\.id) == [independent] && trashOnly.map(\.id) == mixed.files)
        try conflictItem.check(trash: true)
        let safe = await run([conflictItem,ok])
        precondition(safe == [independent] && latest(clip).state == .skipped && latest(sidecar).state == .skipped)
        try restore([latest(independent)])
        precondition([clip,sidecar,independent,occupied].map(hash) == saved)
        print("PASS archive conflict isolated, independent video restored, Trash unchanged, 4 SHA-256")

        let parkedClip = root.appendingPathComponent("ParkedClip.mov")
        try fm.moveItem(at: occupied, to: parkedClip)
        let approvedItem = try plan(clip)
        precondition(approvedItem.archiveIssue == nil)
        let late = try file("Conflicts/Done/Clip.sv-SE.mov", "late arrival")
        let lateHash = hash(late)
        let lateResult = await run([approvedItem])
        precondition(lateResult.isEmpty && latest(clip).state == .skipped && latest(clip).message.contains(late.path))
        precondition(exists(clip) && exists(sidecar) && hash(late) == lateHash)
        try fm.moveItem(at: late, to: root.appendingPathComponent("Late.mov"))
        do {
            _ = try MediaMove.archive(clip, subtitles: [sidecar], into: approvedItem.folder) {
                try fm.moveItem(at: parkedClip, to: occupied)
            }
            preconditionFailure("Conflict introduced during final validation")
        } catch let problem as ReviewCleanup.Problem {
            precondition(problem.localizedDescription.contains(occupied.path))
        }
        precondition([clip,sidecar,independent,occupied].map(hash) == saved)
        try fm.moveItem(at: occupied, to: parkedClip)
        let retry = await run([try plan(clip)])
        precondition(retry == [clip] && !exists(sidecar))
        try restore([latest(clip),latest(sidecar)])
        precondition([clip,sidecar,independent,parkedClip].map(hash) == saved)
        print("PASS conflict after preview and during final validation, refresh, archive and restore")

        let incoming = try file("Reverse/Scene.mp4", "incoming")
        let free = try file("Reverse/Scene.01.mp4", "other")
        let owner = try file("Reverse/Done/Scene.mov", "existing")
        let picked = try plan(incoming)
        let external = try file("Reverse/Done/Scene.sv-SE.srt", "for existing only")
        let unchanged = [incoming,free,owner,external].map(hash)
        let clash = try plan(incoming)
        precondition(clash.included.isEmpty && picked.archiveIssue == nil)
        precondition(clash.archiveIssue?.contains(owner.lastPathComponent) == true && clash.archiveIssue?.contains(external.path) == true)
        let mixedResult = await run([picked,try plan(free)])
        precondition(mixedResult == [free] && latest(incoming).state == .skipped && latest(incoming).message.contains(external.path))
        try restore([latest(free)])
        precondition([incoming,free,owner,external].map(hash) == unchanged)
        try fm.moveItem(at: owner, to: root.appendingPathComponent("Away.mov"))
        let alone = try plan(incoming)
        precondition(alone.archiveIssue?.contains(external.path) == true)
        try alone.check(trash: true)
        let outside = root.appendingPathComponent("Away.srt")
        try fm.moveItem(at: external, to: outside)
        do {
            _ = try MediaMove.archive(incoming, subtitles: [], into: alone.folder) {
                try fm.moveItem(at: outside, to: external)
            }
            preconditionFailure("An SRT appeared after the final approval")
        } catch let problem as ReviewCleanup.Problem {
            precondition(problem.localizedDescription.contains(external.path))
        }
        try fm.moveItem(at: external, to: outside)
        for ext in ["vtt","webvtt","ssa","ass"] {
            let extraTrack = try file("Reverse/Done/Scene.en." + ext)
            let warning = try plan(incoming).archiveIssue
            precondition(warning?.contains(extraTrack.path) == true)
            try fm.moveItem(at: extraTrack, to: root.appendingPathComponent("Outside." + ext))
        }
        print("PASS reverse archive conflicts, independent moves, numbered name, last check, all five subtitle formats")

        let baseline = try file("Reverse/Scene.en.vtt", "known")
        let runResult = await run([try plan(incoming),try plan(free)])
        precondition(runResult == [incoming,free] && exists(baseline))
        let ticket = latest(incoming)
        let savedTrack = try MediaIdentity(baseline)
        precondition(ticket.canRestore && ticket.retainedSubtitles?[baseline.lastPathComponent] == savedTrack)
        let arrival = try file("Reverse/Scene.srt", "unrelated")
        let arrivalHash = hash(arrival)
        precondition(!latest(incoming).canRestore && latest(incoming).message.contains(arrival.path))
        do {
            try MediaMove.restoreReceipts([ticket], family: [ticket])
            preconditionFailure("Stale restore should not attach a new subtitle")
        } catch let problem as ReviewCleanup.Problem {
            precondition(problem.localizedDescription.contains(arrival.path))
        }
        try restore([ticket,latest(free)])
        precondition(!exists(incoming) && hash(free) == unchanged[1] && hash(arrival) == arrivalHash)
        try fm.moveItem(at: arrival, to: root.appendingPathComponent("Unrelated.srt"))
        let backup = root.appendingPathComponent("Saved.vtt")
        try fm.moveItem(at: baseline, to: backup)
        try fm.copyItem(at: backup, to: baseline)
        try restore([ticket])
        precondition(!exists(incoming) && !latest(incoming).canRestore)
        try fm.moveItem(at: baseline, to: root.appendingPathComponent("Copy.vtt"))
        try fm.moveItem(at: backup, to: baseline)
        try restore([ticket])
        precondition(hash(incoming) == unchanged[0] && hash(baseline) == hash(root.appendingPathComponent("Copy.vtt")))
        print("PASS known VTT, newly arrived SRT, final restore guard, independent restore, identical replacement refused, original accepted")

        typealias UI = ReviewCleanupView
        precondition(UI.confirmationTitle(1) == "Confirm 1 selected video")
        precondition(UI.confirmationTitle(2) == "Confirm 2 selected videos")
        precondition(UI.destinationLabel("/A", confirming: false, trash: false) == "If archived → /A")
        precondition(UI.destinationLabel("/A", confirming: true, trash: true) == "→ Trash")
        precondition(UI.destinationLabel("/A", confirming: true, trash: false) == "→ /A")
        precondition(UI.subtitleLabel(included: true, confirming: false, trash: false) == " · Moves only if archived")
        precondition(UI.subtitleLabel(included: true, confirming: true, trash: false) == " → Archive with video")
        precondition(UI.subtitleLabel(included: true, confirming: true, trash: true) == " · Stays here")
        precondition(UI.subtitleLabel(included: false, confirming: false, trash: false) == " · Stays here")
        print("PASS Review Cleanup selection, singular and plural, archive and Trash destinations, subtitle labels")
    }
}
