// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum NLEVariantChecks {
    struct Failure: Error { let why: String }

    static func main() async throws {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let fm = FileManager.default
        let first = dir.appendingPathComponent("first", isDirectory: true)
        let next = dir.appendingPathComponent("next", isDirectory: true)
        let d = NLETime.scale
        let movie = first.appendingPathComponent("media/film.mov")
        let original = try await NLEImport.scan(movie)
        let spans = [
            NLEVariant.Segment(originalStart: 0, originalEnd: d, copyStart: 0),
            .init(originalStart: 2*d, originalEnd: 3*d, copyStart: d)
        ]
        var source = try await NLEVariants.attaching(first.appendingPathComponent("repair.mov"),
            to: original, kind: .repaired, segments: spans)
        source = try await NLEVariants.attaching(first.appendingPathComponent("proxy.mov"), to: source, kind: .proxy)
        source = try await NLEVariants.attaching(first.appendingPathComponent("temporary.mov"), to: source, kind: .remux)
        let repair = source.variants[0]
        guard repair.copyTime(at: d-1) == d-1, repair.copyTime(at: d) == nil,
              repair.copyTime(at: 2*d) == d, repair.originalTime(at: d) == 2*d,
              repair.originalTime(at: 2*d) == nil else { throw Failure(why: "Damage mapping") }
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 2*d, sourceOut: 3*d)
        let damaged = NLEClip(sourceID: source.id, start: 0, sourceIn: d-1, sourceOut: 2*d+1)
        guard NLEVariants.allowedExportSources(for: clip, source: source) == [source.id,repair.id],
              NLEVariants.allowedExportSources(for: damaged, source: source) == [source.id]
        else { throw Failure(why: "Variant policy") }
        let sequence = NLESequence(name:"Proof", settings: .init(width:384, height:192), tracks:[
            .init(name:"V1", kind:.video, clips:[clip])], marks:[
                .init(anchor:.source(source.id), start:2*d, end:2*d + d/5, text:"OK", isTitle:true)])
        let project = NLEProject(sources:[source], sequences:[sequence])
        let relative = try NLEVariants.references(in: project, under: first)
        let portable = try JSONDecoder().decode(NLEProject.self, from: JSONEncoder().encode(relative))
        guard portable == relative, portable.sources[0].portablePath == ["media","film.mov"] else {
            throw Failure(why: "Portable snapshot")
        }
        var bad = portable
        bad.sources[0].portablePath = ["..", "film.mov"]
        do { try bad.validate(); throw Failure(why: "Traversal") }
        catch NLEProject.Failure.invalidSource {}
        bad = portable
        bad.sources[0].variants[0].segments[1].copyStart = 0
        do { try bad.validate(); throw Failure(why: "Overlapping copy") }
        catch NLEProject.Failure.invalidSource {}
        print("PASS per-clip policy, damage gap, portable snapshot, malformed path and overlap")

        let target = dir.appendingPathComponent("final.mov")
        let absent = first.appendingPathComponent("media/moved.mov")
        try fm.moveItem(at: movie, to: absent)
        let backup = dir.appendingPathComponent("spare.mov")
        let temporary = dir.appendingPathComponent("spare-remux.mov")
        try fm.moveItem(at: repair.url, to: backup)
        try fm.moveItem(at: source.variants[2].url, to: temporary)
        guard fm.fileExists(atPath: source.variants[1].url.path) else { throw Failure(why: "Missing proxy fixture") }
        do {
            _ = try NLEExportJob(project: portable, sequenceID: sequence.id, to: target)
            throw Failure(why: "Missing original")
        } catch NLEExportJob.Failure.source {}
        for variant in source.variants where variant.kind != .repaired {
            do {
                _ = try await NLEExportJob.usingRepairs(project: portable, sequenceID: sequence.id,
                                                       to: target, repairs: [clip.id: variant.id])
                throw Failure(why: "Wrong export kind")
            } catch NLEVariants.Failure.selection {}
        }
        print("PASS only proxy available, no implicit fallback or explicit proxy export")
        try fm.moveItem(at: temporary, to: source.variants[2].url)
        try fm.copyItem(at: source.variants[1].url, to: repair.url)
        do {
            _ = try await NLEExportJob.usingRepairs(project: portable, sequenceID: sequence.id,
                                                   to: target, repairs: [clip.id: repair.id])
            throw Failure(why: "Tampered repair")
        } catch NLEVariants.Failure.selection {}
        try fm.moveItem(at: repair.url, to: dir.appendingPathComponent("rejected.mov"))
        try fm.moveItem(at: backup, to: repair.url)
        let job = try await NLEExportJob.usingRepairs(project: portable, sequenceID: sequence.id,
                                                      to: target, repairs: [clip.id: repair.id])
        guard job.sources.count == 1, job.sources.first?.url == repair.url,
              job.project.sequences[0].tracks[0].clips[0].sourceIn == d,
              job.project.sequences[0].marks(at: 0).map(\.text) == ["OK"],
              job.project.sequences[0].marks(at: d/5).isEmpty,
              portable.sources[0].url == movie else { throw Failure(why: "Mapped repair") }
        try await job.start()
        _ = try await job.wait()
        print("PASS offline original blocked, proxy and remux rejected, explicit repair and source title mapped")

        try fm.moveItem(at: absent, to: movie)
        try fm.moveItem(at: first, to: next)
        let relocated = next.appendingPathComponent("media/film.mov")
        let bytes = try Data(contentsOf: relocated)
        var wrong = bytes
        wrong[wrong.count-1] ^= 1
        try wrong.write(to: relocated, options: .atomic)
        do {
            _ = try await NLEVariants.resolve(portable, under: next)
            throw Failure(why: "Accepted same-size substitute")
        } catch NLEImport.Failure.changed {}
        try bytes.write(to: relocated, options: .atomic)
        let moved = try await NLEVariants.resolve(portable, under: next)
        guard moved.sources[0].url.resolvingSymlinksInPath() == relocated.resolvingSymlinksInPath(),
              moved.sources[0].variants.map({ $0.url.resolvingSymlinksInPath() }) ==
              source.variants.map({ next.appendingPathComponent($0.url.lastPathComponent).resolvingSymlinksInPath() }),
              moved.sources[0].fingerprint == original.fingerprint else {
            print("RELINK", moved.sources[0].url, relocated, moved.sources[0].variants.map(\.url))
            throw Failure(why: "Relink")
        }
        let restored = try NLEExportJob(project: moved, sequenceID: sequence.id, to: dir.appendingPathComponent("restored.mov"))
        try await restored.start()
        _ = try await restored.wait()
        print("PASS same-name and size substitution rejected, folder moved, original and variants verified and relinked")
    }
}
