// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

@main @MainActor enum DuplicateFolderChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([
            "sidebarRecursive": false, "sidebarShowArchive": false, "sidebarAutoplay": false,
            "resumeFolder": false, PlayerPreferences.archiveFolder: "Done"
        ], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!,
                          isDirectory: true).standardizedFileURL
        func directory(_ name: String) throws -> URL {
            let path = scratch.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
            return path
        }
        let root = try directory("Clips")
        let nested = try directory("Clips/A/B")
        let sibling = try directory("Clips/Other")
        let outside = try directory("Outside")
        func file(_ folder: URL, _ name: String = "same.mp4", _ data: Data = Data([1, 2, 3])) throws -> URL {
            let path = folder.appendingPathComponent(name)
            try data.write(to: path, options: .withoutOverwriting)
            return path
        }
        let a = try file(root), b = try file(nested), c = try file(sibling)
        let d = try file(directory("Clips/DONE"))
        _ = try file(directory("Clips/Package.app"))
        _ = try file(directory("Clips/.Hidden"))
        _ = try file(nested, "separate.mp4", Data([1, 3, 2]))
        _ = try file(nested, "audio.m4a")
        _ = try file(nested, "camera.insv")
        let outsider = try file(outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link.mp4"), withDestinationURL: outsider)
        try fm.createSymbolicLink(at: nested.appendingPathComponent("loop"), withDestinationURL: root)
        try fm.createSymbolicLink(at: nested.appendingPathComponent("external"), withDestinationURL: outside)

        let scope = DuplicateScope(root: root, visible: [a], options: .current)
        let flat = try await scope.scan(includeSubfolders: false)
        precondition(flat.videoCount == 1 && flat.verified.isEmpty)
        let deep = try await scope.scan(includeSubfolders: true)
        precondition(deep.videoCount == 4 && deep.verified.count == 1)
        precondition(Set(deep.verified[0].files.map(\.url)) == [a, b, c])
        var options = scope.options
        options.showArchive = true
        let archives = try await DuplicateScope(root: root, visible: [a], options: options).scan(includeSubfolders: true)
        precondition(Set(archives.verified[0].files.map(\.url)) == [a, b, c, d])
        print("PASS identical names in subfolders, custom archive, links, packages, hidden, camera and audio exclusions")

        options.recursive = true
        let recursive = DuplicateScope(root: root, visible: [a, b], options: options)
        let filtered = try await recursive.scan(includeSubfolders: true)
        let narrowed = try await recursive.scan(includeSubfolders: false)
        precondition(recursive.recursiveList && filtered.videoCount == 2 && narrowed.videoCount == 1)
        let explicit = DuplicateScope(root: nil, visible: [b, c, b], options: options)
        let selected = try await explicit.scan(includeSubfolders: true)
        precondition(!explicit.recursiveList && selected.videoCount == 2)
        print("PASS recursive list keeps its filters, top-level restriction and explicit selections")

        // These are tiny byte fixtures. Exercise queue selection without opening a window.
        func wait(_ ready: () -> Bool) async throws {
            for _ in 0..<200 {
                if ready() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CocoaError(.fileReadUnknown)
        }
        let playback = Playback()
        playback.player.isMuted = true
        playback.open([a])
        try await wait { playback.activeFile == a }
        precondition(playback.canFindDuplicates && playback.duplicateScope.root == root)
        playback.openDuplicate(b)
        try await wait { playback.activeFile == b }
        precondition(playback.duplicateScope.root == nested)
        playback.open([b, c], expandSingle: false)
        try await wait { playback.browser.root == nil && playback.visibleFiles.count == 2 }
        precondition(playback.canFindDuplicates && playback.duplicateScope.root == nil)
        playback.browse(root)
        try await wait { playback.browser.preview?.root == root && !playback.browser.loading }
        precondition(playback.canFindDuplicates && playback.duplicateScope.visible == [a])
        let preview = try await playback.duplicateScope.scan(includeSubfolders: true)
        precondition(preview.videoCount == 4 && playback.browser.preview?.root == root)
        playback.openDuplicate(a)
        try await wait { playback.activeFile == a }
        playback.close()
        print("PASS folder selection, opening a nested match, explicit queue and sidebar preview")

        let task = Task {
            try await scope.scan(includeSubfolders: true) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await task.value
            preconditionFailure("Cancelled scan returned results")
        } catch is CancellationError {}
        print("PASS cancellation")
    }
}
