// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import AppKit

@main @MainActor enum StudioDelivery75 {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory().standardizedFileURL
        let profile = root.appending(path: "profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path,
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == root.appending(path:"home").path
        else { exit(2) }
        let store = NLEDocumentStore(directory: profile)
        let setup = ProjectSetupModel(store: store)
        func reopen(_ name: String, _ project: NLEProject, _ expected: NLEExportOptions.Mode?) throws {
            let url = root.appending(path: name + ".vnedit")
            _ = try store.save(project, to: url)
            let file = try store.inspect(url)
            let editor = try SequenceEditor(file.project, file: file, store: store)
            defer { editor.shutdown(discard: true) }
            precondition(file.project.preferredDelivery == expected?.rawValue && editor.initialDelivery == expected)
            precondition(editor.studioCheckInput.mode == (expected ?? .mp4))
            precondition(file.project.sequences == project.sequences)
            print("PASS", name, "stored", file.project.preferredDelivery ?? "nil", "quality check", editor.studioCheckInput.mode)
        }
        try reopen("Automatic", setup.blankProject(), .render)
        setup.setMode(.custom)
        for mode in [NLEExportOptions.Mode.mp4, .render, .hevc, .proRes, .proResHQ] {
            setup.preferredDelivery = mode.rawValue
            try reopen(mode.rawValue, setup.blankProject(), mode)
        }
        setup.setMode(.preset)
        for name in ["Documentary", "Video Podcast"] {
            guard let preset = setup.presets.first(where: { $0.name == name }),
                  let delivery = preset.production?.delivery else { exit(3) }
            setup.selectPreset(preset)
            try reopen(name, setup.blankProject(), NLEExportOptions.Mode(rawValue: delivery))
        }
        try reopen("No preference", ProjectLaunch.emptyProject(), nil)
    }
}
