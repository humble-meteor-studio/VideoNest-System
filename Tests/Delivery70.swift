// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum Delivery70 {
    static func main() async throws {
        let dir = URL.currentDirectory()
        let ten = CommandLine.arguments.contains("--ten")
        var project = try await ProjectLaunch.selection([dir.appending(path: ten ? "gradient.mov" : "source.mov")])
        if ten { project.sequences[0].settings.bitDepth = 10 }
        try NLEDocument.validate(project)
        var failed = false
        for mode in [NLEExportOptions.Mode.hevc, .proRes, .proResHQ] {
            do {
                let job = try NLEExportJob(project: project, sequenceID: project.sequences[0].id,
                    to: dir.appending(path: mode.rawValue + (ten ? "-ten.mov" : ".mov")), options: NLEExportOptions(mode: mode))
                try await job.start()
                _ = try await job.wait()
                print(mode, "PASS")
            } catch {
                print(mode, error)
                failed = true
            }
        }
        if failed { exit(1) }
    }
}
