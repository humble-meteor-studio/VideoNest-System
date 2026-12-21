// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main enum Protection78 {
    struct Issue: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws { if !ok { throw Issue(message: why) } }
    static func main() async {
        do { try await exercise() } catch { print("FAIL", error); exit(1) }
    }
    static func exercise() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL
        let p = cwd.appending(path: "profile")
        func isolated(_ key: String, _ path: URL) -> Bool {
            guard let raw = ProcessInfo.processInfo.environment[key], raw.hasPrefix("/") else { return false }
            return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path == path.resolvingSymlinksInPath().path
        }
        guard isolated("VIDEONEST_REGRESSION_DIR", p), isolated("CFFIXED_USER_HOME", cwd.appending(path:"home")),
              !FileManager.default.fileExists(atPath:p.appending(path:"set-0").path) else { throw Issue(message:"isolation") }
        let d = UserDefaults.standard
        d.set([String](),forKey:SequenceDependencies.foldersKey)
        let key = SequenceDependencies.legacyKey
        let fm = FileManager.default
        let source = cwd.appending(path:"follow.mov")
        let bytes = try Data(contentsOf:source)
        let history = ["VideoNest 9.0 Development 75", "VideoNest 10.0 Development 77", "VideoNest 10.1 Development 78"]
        for (index, previous) in history.enumerated() {
            let folder = p.appending(path:"set-\(index)")
            let prior = folder.appending(path:previous)
            let live = folder.appending(path:"VideoNest System 3")
            let dev = folder.appending(path:history[2])
            let projectURL = folder.appending(path:"saved.vnedit")
            let projectSource = folder.appending(path:"index.mov")
            let queuedSource = folder.appending(path:"queue.mov")
            try fm.createDirectory(at:prior,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            func project(_ url: URL) async throws -> NLEProject {
                try bytes.write(to:url,options:.withoutOverwriting)
                let video = try await NLEImport.scan(url)
                var clip = NLEClip(sourceID:video.id,start:0,sourceIn:0,sourceOut:video.duration)
                if index > 0 { clip.pictureEffects = [.init(kind:index == 2 ? .noir : .grain)] }
                let seq = NLESequence(name:"Edit",settings:.init(width:320,height:192),
                                      tracks:[.init(name:"V1",kind:.video,clips:[clip])])
                return NLEProject(sources:[video],sequences:[seq],activeSequenceID:seq.id)
            }
            let store = NLEDocumentStore(directory:prior)
            let edit = try await project(projectSource)
            let jobProject = try await project(queuedSource)
            let job = try NLEExportJob(project:jobProject,sequenceID:jobProject.sequences[0].id,to:folder.appending(path:"Never.mp4"),options:.init(mode:.mp4))
            let queue = NLEExportQueue(directory:prior)
            try await queue.pause()
            try await queue.enqueue(job)
            let queueFile = NLEExportQueue.journalURL(prior)
            let queued = try Data(contentsOf:queueFile)
            let doc = try store.save(edit,to:projectURL)
            let original = try Data(contentsOf:projectURL)
            let indexDir = prior.appending(path:"NLE Projects/References")
            let refs = try fm.contentsOfDirectory(at:indexDir, includingPropertiesForKeys:nil)
            try check(!refs.isEmpty,"no index")
            let reference = try Data(contentsOf:refs[0])
            for endpoint in index < 2 ? [live,dev] : [live] {
                d.removeObject(forKey:key)
                let protection = SequenceDependencies(directory:endpoint,preferences:true,active:{[]})
                try check(protection.needsProtectionChoice,"no opt-in")
                try protection.check(projectSource)
                d.set(false,forKey:key)
                try check(!protection.needsProtectionChoice,"repeat prompt")
                try protection.check(projectSource)
                try protection.check(queuedSource)
                d.set(true,forKey:key)
                for file in [projectSource,queuedSource] {
                    do { try protection.check(file); throw Issue(message:"ignored prior source") }
                    catch let warning as SequenceDependencies.Warning {
                        let description = warning.affected.joined()
                        try check(!warning.unchecked && description.contains(file == queuedSource ? "export" : "saved"),description)
                    }
                }
                try protection.check(source)
                d.set(false,forKey:key)
                try protection.check(queuedSource)
                print("PASS",previous,"→",endpoint.lastPathComponent,"project + paused queue, consent on/off")
            }
            try check(try Data(contentsOf:queueFile) == queued && Data(contentsOf:refs[0]) == reference &&
                      !fm.fileExists(atPath:folder.appending(path:"Never.mp4").path),"prior state changed")
            let unknown = folder.appending(path:"VideoNest 10.1 Development 789")
            try fm.createSymbolicLink(at:unknown,withDestinationURL:prior)
            let reader = SequenceDependencies(directory:live,preferences:true,active:{[]})
            d.set(true,forKey:key)
            try reader.check(source)
            let redirected = folder.appending(path:"VideoNest 9.0 Development 64")
            try fm.createSymbolicLink(at:redirected,withDestinationURL:prior)
            do { try reader.check(source); throw Issue(message:"redirect not refused") }
            catch let warning as SequenceDependencies.Warning { try check(warning.unchecked,"untrusted earlier profile") }
            d.set(false,forKey:key)
            try reader.check(source)
            if index == 1 {
                var changed = edit
                changed.sequences[0].tracks[0].clips[0].pictureEffects = [.init(kind:.noir)]
                do { try store.save(changed,to:projectURL,replacing:doc.revision);throw Issue(message:"overwrote 77") }
                catch NLEDocument.Failure.version {}
                let copy = folder.appending(path:"copy.vnedit")
                let newer = try store.save(changed,to:copy)
                try check(try newer.revision.v101 && store.inspect(copy).project == changed,"new format")
                try store.save(edit,to:copy,replacing:newer.revision)
                let reopened = try store.inspect(copy)
                try check(reopened.revision.v101 && reopened.previous == changed,"older revision lost")
                let bundle = try await NLEPortable.prepare(changed,selected:Set(changed.sources.map(\.id)))
                try check(bundle.manifest.starts(with:Data("VNPORT 6\n".utf8)),"portable version")
                var excessive = edit
                excessive.sequences[0].marks = (0...NLEDocument.markLimit).map { _ in
                    .init(anchor:.sequence,start:0,end:1,text:"Limit")
                }
                do { try store.save(excessive,to:projectURL,replacing:doc.revision);throw Issue(message:"oversized") }
                catch NLEDocument.Failure.capacity {}
                print("PASS 77 overwrite blocked, 78 saves and recovers, portable, capacity refusal")
            }
            try check(try Data(contentsOf:projectURL) == original && Data(contentsOf:queuedSource) == bytes &&
                      Data(contentsOf:projectSource) == bytes,"original changed")
        }
    }
}
