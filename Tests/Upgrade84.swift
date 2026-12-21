// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

extension ProductionUpgrade {
    struct UpgradeIssue: Error { let message: String }

    static func checkStudio(at root: URL, action: String) async throws {
        let fm = FileManager.default
        let profile = ReviewStore.storageDirectory
        let store = NLEDocumentStore(directory: profile)
        let q = NLEExportQueue(directory: profile)
        let source = root.appending(path: "clip.mp4")
        let prior = root.appending(path: "Studio61.vnedit")
        let newer = root.appending(path: "Studio84.vnedit")
        let result = root.appending(path: "Queued.mp4")
        func check(_ ok: Bool, _ why: String) throws {
            if !ok { throw UpgradeIssue(message: why) }
        }
        let tick = NLETime.scale / 25
        #if READER61
        if action == "seed" {
            let video = try await NLEImport.scan(source)
            var clip = NLEClip(sourceID: video.id, start: 0, sourceIn: tick * 20, sourceOut: tick * 45)
            clip.masks = [PictureMask(shape: .rectangle, effect: .cover)]
            let seq = NLESequence(name: "Återkomst", settings: .init(width: 320, height: 180),
                                  tracks: [.init(name: "V1", kind: .video, clips: [clip])])
            var project = NLEProject(sources: [video], sequences: [seq], activeSequenceID: seq.id)
            let first = try store.save(project, to: prior)
            project.sequences[0].name = "Sjö"
            _ = try store.save(project, to: prior, replacing: first.revision)
            let job = try NLEExportJob(project: project, sequenceID: seq.id, to: result, options: .init(mode: .mp4))
            try await q.pause()
            try await q.enqueue(job)
        }
        if fm.fileExists(atPath: newer.path) {
            do {
                _ = try store.inspect(newer)
                throw UpgradeIssue(message: "61 accepted VNEDIT 10")
            } catch NLEDocument.Failure.version {}
            print("PASS 61 refused VNEDIT 10")
        }
        #endif
        let doc = try store.inspect(prior)
        let seq = doc.project.sequences[0]
        let clip = seq.tracks[0].clips[0]
        try check(try Data(contentsOf: prior).starts(with: Data("VNEDIT 6\n".utf8)), "old header")
        try check(seq.name == "Sjö" && doc.previous?.sequences[0].name == "Återkomst" &&
                  doc.project.sources[0].url == source && clip.sourceIn == tick * 20 &&
                  clip.sourceOut == tick * 45 && clip.masks?.first?.effect == .cover, "old edit changed")
        print("PASS VNEDIT 6 source, trim, mask and prior revision")
        #if READER61
        if action == "relaunch" {
            do {
                _ = try await q.snapshot()
                throw UpgradeIssue(message: "61 accepted new receipt ledger")
            } catch NLEExportQueue.Failure.journal {}
            print("PASS 61 refused upgraded queue, restore backup for full rollback")
            return
        }
        #endif
        let snap = try await q.snapshot()
        try check(snap.current == nil && snap.rows.count == 1 && snap.rows[0].destination == result &&
                  snap.rows[0].mode == "mp4" && snap.rows[0].name == "Sjö", "lost export plan")
        if action != "relaunch" {
            let bytes = try Data(contentsOf: NLEExportQueue.journalURL(profile))
            let meta = try JSONSerialization.jsonObject(with: bytes.dropLast(32)) as? [String: Any]
            try check(meta?["version"] as? Int == 3 && snap.paused && !snap.rows[0].done, "job changed")
            try check(!fm.fileExists(atPath: result.path), "automatic export")
            print("PASS queued v3 MP4 still paused, no output")
        }
        #if !READER61
        if action == "upgrade" {
            var changed = doc.project
            changed.sequences[0].tracks[0].clips[0].masks![0].box.rotation79 = 35
            try check(changed.needsV102, "expected new format")
            do {
                _ = try store.save(changed, to: prior, replacing: doc.revision)
                throw UpgradeIssue(message: "overwrote VNEDIT 6")
            } catch NLEDocument.Failure.version {}
            _ = try store.save(changed, to: newer)
            try check(try store.open(newer).project == changed, "new copy")
            print("PASS incompatible overwrite refused and new copy reopened")
            try await q.resume()
            for _ in 0..<600 {
                let state = try await q.snapshot()
                if state.current == nil && (state.rows[0].done || state.error != nil) { break }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        if action == "relaunch" || action == "upgrade" {
            let copy = try store.inspect(newer)
            try check(copy.revision.v102 && copy.project.sequences[0].tracks[0].clips[0].masks?[0].box.rotation79 == 35,
                      "rotation missing on reopen")
            let finished = try await q.snapshot()
            try check(finished.rows[0].done && finished.error == nil, finished.error ?? "export did not complete")
            let receipts = try await q.deliveries(for: doc.project.id)
            try check(receipts.count == 1 && receipts[0].url == result, "receipt missing")
            try check(try await receipts[0].verify(), "receipt mismatch")
            let output = try await NLEImport.scan(result)
            try check(output.presentationTimes.count == 25 && output.duration == tick * 25, "export duration")
            print("PASS explicit resume, 25 frames, 1 second, one verified delivery and VNEDIT 10")
        }
        #endif
    }
}
