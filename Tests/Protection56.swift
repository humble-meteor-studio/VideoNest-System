// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum Protection56 {
    @MainActor static func main() async throws {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let dir = ReviewStore.storageDirectory
        guard cwd.lastPathComponent.hasPrefix("vn-protect."), dir.deletingLastPathComponent().path == cwd.path else { exit(2) }
        let queued = cwd.appendingPathComponent("clip.mov")
        let archived = cwd.appendingPathComponent("source.mov")
        let mode = CommandLine.arguments[1]
        if mode == "seed" || mode == "enqueue" {
            let video = try await NLEImport.scan(mode == "seed" ? archived : queued)
            let track = NLETrack(name: "V1", kind: .video, clips: [.init(sourceID: video.id, start: 0, sourceIn: 0, sourceOut: video.duration)])
            let sequence = NLESequence(name: "Synthetic", settings: .init(width: 384, height: 192), tracks: [track])
            let project = NLEProject(sources: [video], sequences: [sequence])
            if mode == "seed" {
                _ = try NLEDocumentStore(directory:dir).save(project, to:cwd.appendingPathComponent("old.vnedit"))
            } else {
                let job = try NLEExportJob(project:project,sequenceID:sequence.id,to:cwd.appendingPathComponent("out.mov"))
                try await NLEExportQueue.shared.pause()
                try await NLEExportQueue.shared.enqueue(job)
            }
            return
        }
        let reader = SequenceDependencies.shared
        func protected(_ url: URL, incomplete: Bool = false) throws {
            do {
                try reader.check(url)
                fatalError("Missing source warning for " + url.lastPathComponent)
            } catch let warning as SequenceDependencies.Warning {
                precondition(incomplete ? warning.unchecked : !warning.affected.isEmpty)
            }
        }
        if mode == "corrupt" {
            try protected(queued, incomplete:true)
            print("PASS corrupt export journal fails closed")
            return
        }
        try protected(queued)
        let rows = try await NLEExportQueue.shared.snapshot().rows
        precondition(rows.count == 1)
        try protected(queued)
        print("PASS paused export protected before and after snapshot on cold launch")
        try reader.check(archived)
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain(["protectEarlierStudioProfiles":true], forName: UserDefaults.argumentDomain)
        try protected(archived)
        defaults.setVolatileDomain(["protectAdditionalStudioFolders":[cwd.path]], forName: UserDefaults.argumentDomain)
        try protected(archived)
        defaults.setVolatileDomain(["protectAdditionalStudioFolders":[cwd.path + "/Missing"]], forName: UserDefaults.argumentDomain)
        try protected(archived, incomplete: true)
        print("PASS opt-in legacy reference, chosen folder, disconnected folder")
    }
}
