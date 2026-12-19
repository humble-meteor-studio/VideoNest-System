// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main @MainActor enum ProductionUpgrade {
    static func main() async throws {
        let fm = FileManager.default
        let scratch = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).resolvingSymlinksInPath()
        let support = scratch.appending(path: "home/Library/Application Support", directoryHint: .isDirectory)
        // Fail closed on hosts that ignore the redirected home. Never open a live profile.
        guard scratch.deletingLastPathComponent().path == URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath().path,
              scratch.lastPathComponent.hasPrefix("vn-production-upgrade."),
              URL.applicationSupportDirectory.resolvingSymlinksInPath().path == support.path,
              ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == nil,
              Bundle.main.bundleIdentifier == "app.humblemeteor.videonest.system" else {
            print("FAIL expected an isolated home and the production identifier")
            exit(2)
        }

        let action = CommandLine.arguments[1]
        let seed = action == "seed"
        #if !VN_SHARED_PROFILE
        let old = seed || action == "rollback"
        #endif
        let changed = action == "relaunch"
        #if VN_SHARED_PROFILE
        precondition(SystemStorage.folder == "VideoNest System 3")
        #else
        precondition(SystemStorage.folder == (old ? "VideoNest System" : "VideoNest System 3"))
        #endif
        let a = scratch.appending(path: "review", directoryHint: .isDirectory)
        let b = scratch.appending(path: "ordinary", directoryHint: .isDirectory)
        let movie = a.appending(path: "one.mov")
        let second = a.appending(path: "two.mov")
        let other = b.appending(path: "three.mov")

        // Persist the old build's actual preference keys only in our fixture.
        // Never ask the macOS preferences daemon to write the production domain.
        let settings = scratch.appending(path: "settings.plist")
        if seed {
            let values: [String: Any] = [
                PlayerPreferences.skipInterval: 17, PlayerPreferences.startPaused: true,
                PlayerPreferences.archiveFolder: "saved", PlayerPreferences.archiveShortcut: "z",
                PlayerPreferences.loadMatchingSubtitles: false, PlayerPreferences.preferredAudioLanguage: "sv",
                "reviewAdvance": false, "resumeFolder": true
            ]
            try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0).write(to: settings)
            for dir in [a, b] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
            for file in [movie, second, other] { try Data([1]).write(to: file) }
        }
        let stored = try PropertyListSerialization.propertyList(from: Data(contentsOf: settings), format: nil) as! [String: Any]
        let defaults = UserDefaults.standard
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(stored, forName: UserDefaults.argumentDomain)
        PlayerPreferences.registerDefaults()
        precondition(PlayerPreferences.skipSeconds == 17 && defaults.bool(forKey: PlayerPreferences.startPaused))
        precondition(ArchiveShortcut.current == "z" && defaults.string(forKey: PlayerPreferences.archiveFolder) == "saved")
        precondition(!defaults.bool(forKey: PlayerPreferences.loadMatchingSubtitles))
        precondition(defaults.string(forKey: PlayerPreferences.preferredAudioLanguage) == "sv")
        precondition(!defaults.bool(forKey: "reviewAdvance") && defaults.bool(forKey: "resumeFolder"))

        let store = ReviewStore()
        precondition(store.storageError == nil)
        await store.prepare([movie, second, other])
        let firstID = store.cachedID(for: movie)!
        let secondID = store.cachedID(for: second)!
        let ids = Set([firstID, secondID])
        if seed {
            precondition(store.setStatus(.keep, for: movie))
            precondition(store.setStatus(.again, for: second))
            precondition(store.setStatus(.removeLater, for: other))
            store.save(ReviewSession(file: movie, position: 13.25, sort: "Name", search: "one",
                                     reviewFilter: .again, smartFilters: nil, sidebarVisible: true,
                                     reviewEnabled: true, scope: "again", recursive: true,
                                     finished: false, samples: true, skippedIDs: [secondID],
                                     lastRatedID: firstID, knownIDs: ids, includeArchive: true,
                                     passIDs: ids, remaining: 1), for: a)
            store.save(ReviewSession(file: other, position: 6.5, sort: "Name", search: "",
                                     reviewFilter: nil, smartFilters: nil, sidebarVisible: false), for: b)
        }
        precondition(store.status(for: movie) == (changed ? .again : .keep))
        precondition(store.status(for: second) == .again && store.status(for: other) == .removeLater)
        let saved = store.session(for: a)!
        precondition(saved.position == 13.25 && saved.fileIdentity == firstID && saved.reviewEnabled == true)
        precondition(saved.knownIDs == ids && saved.passIDs == ids && saved.skippedIDs == [secondID])
        precondition(saved.scope == "again" && saved.lastRatedID == firstID && saved.remaining == 1)
        precondition(saved.recursive == true && saved.includeArchive == true && saved.samples == true)
        precondition(saved.reviewFilter == .again && saved.search == "one" && saved.sidebarVisible)
        precondition(store.restoredFile(saved, in: [second, movie]) == movie)
        let history = store.session(for: b)!
        precondition(history.position == (changed ? 9 : 6.5) && history.file == other && !history.sidebarVisible)
        #if VN_SHARED_PROFILE
        if action == "interrupt" { _exit(74) }
        #endif
        if action == "upgrade" {
            precondition(store.setStatus(.again, for: movie))
            store.save(ReviewSession(file: other, position: 9, sort: "Name", search: "",
                                     reviewFilter: nil, smartFilters: nil, sidebarVisible: false), for: b)
        }
        store.flush()
        precondition(store.storageError == nil)
        #if VN_SHARED_PROFILE
        try await checkProfile(at: scratch, action: action)
        #endif
        print("PASS", action, "production storage routing, preference fixture, three decisions, history and review session")
    }
}
