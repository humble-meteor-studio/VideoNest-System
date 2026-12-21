// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

/// Compile once against final78/core with -D LEGACY78 to make the prior
/// version fixture and once against the 79 module in the same private folder.
@main enum Format79 {
    static func check(_ ok: Bool,_ reason:String) throws {
        if !ok { throw SequenceImport.Issue(reason) }
    }
    static func main() async {
        do { try await run() }
        catch { print("FAIL",error);exit(1) }
    }
    static func run() async throws {
        let cwd = URL.currentDirectory()
        let fm = FileManager.default
        let profile = cwd.appending(path:"profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else {
            throw SequenceImport.Issue("Sealed test profile required")
        }
        let store = NLEDocumentStore(directory:profile)
        let prior = cwd.appending(path:"prior.vnedit")
        let upgraded = cwd.appending(path:"copy.vnedit")
        let movie = cwd.appending(path:"sample.mov")
        #if LEGACY78
        if fm.fileExists(atPath:upgraded.path) {
            do {
                _ = try store.inspect(upgraded)
                throw SequenceImport.Issue("79 opened by 78")
            } catch NLEDocument.Failure.version {}
            _ = try store.inspect(prior)
            print("PASS 78 rejects 79 revision and reopens prior")
            return
        }
        let src = try await NLEImport.scan(movie)
        var clip = NLEClip(sourceID:src.id,start:0,sourceIn:0,sourceOut:src.duration)
        clip.pictureEffects = [.init(kind:.noir)]
        let seq = NLESequence(name:"prior",settings:.init(width:640,height:360),
                              tracks:[.init(name:"V1",kind:.video,clips:[clip])])
        let old = NLEProject(sources:[src],sequences:[seq],activeSequenceID:seq.id)
        _ = try store.save(old,to:prior)
        print("PASS created 78 fixture")
        #else
        let original = try Data(contentsOf:prior)
        let source = try Data(contentsOf:movie)
        let doc = try store.open(prior)
        try check(original.starts(with:Data("VNEDIT 9\n".utf8)) && doc.revision.v101 && !doc.revision.v102,"read prior")
        var changed = doc.project
        var mask = PictureMask(shape:.rectangle,effect:.cover)
        mask.box.rotation79 = 35
        changed.sequences[0].tracks[0].clips[0].masks = [mask]
        try check(changed.needsV102,"79 upgrade")
        do {
            _ = try store.save(changed,to:prior,replacing:doc.revision)
            throw SequenceImport.Issue("overwrite")
        } catch NLEDocument.Failure.version {}
        try check(try Data(contentsOf:prior) == original,"prior bytes")
        let fresh = try store.save(changed,to:upgraded)
        try check(try Data(contentsOf:upgraded).starts(with:Data("VNEDIT 10\n".utf8)),"header")
        let opened = try store.inspect(upgraded)
        try check(opened.revision.v102 && opened.project == changed,"round-trip")
        _ = try store.save(doc.project,to:upgraded,replacing:fresh.revision)
        let restored = try store.inspect(upgraded)
        try check(restored.revision.v102 && restored.previous == changed && restored.project == doc.project,"revision history")
        print("PASS VNEDIT 9 read, overwrite blocked, VNEDIT 10 copy, reopen and history")
        let plan = try await NLEPortable.prepare(changed,selected:Set(changed.sources.map(\.id)))
        try check(plan.manifest.starts(with:Data("VNPORT 7\n".utf8)),"portable version")
        let bundle = try await NLEPortable.collect(plan,to:cwd.appending(path:"bundle"))
        let loaded = try await NLEPortable.open(bundle)
        try check(loaded?.sequences == changed.sequences,"portable round-trip")
        print("PASS VNPORT 7 collect and verified reopen")
        let jobURL = cwd.appending(path:"never.mp4")
        let job = try NLEExportJob(project:changed,sequenceID:changed.sequences[0].id,to:jobURL,options:.init(mode:.mp4))
        let queue = NLEExportQueue(directory:profile)
        try await queue.pause()
        try await queue.enqueue(job)
        let journal = try Data(contentsOf:NLEExportQueue.journalURL(profile))
        let metadata = try JSONSerialization.jsonObject(with:journal.dropLast(32)) as? [String:Any]
        try check(metadata?["version"] as? Int == 7,"queue version")
        let read = try await NLEExportQueue(directory:profile).snapshot()
        try check(read.rows.count == 1 && read.paused && !fm.fileExists(atPath:jobURL.path),"resume")
        try check(try Data(contentsOf:prior) == original && Data(contentsOf:movie) == source,"source mutation")
        print("PASS queue 7 restored paused, source and prior file byte-identical")
        #endif
    }
}
