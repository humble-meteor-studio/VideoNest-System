// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// With no arguments this test creates only synthetic, incomplete camera candidates.
/// Pass a private fixture folder to include real paired recording checks. Never edit it.
@main enum CameraQueueTests {
    @MainActor static func checkWatch(_ root: URL, file: URL) async throws {
        var count = 0
        let watch = FolderWatch(root: root, recursive: false) { count += 1 }
        defer { withExtendedLifetime(watch) {} }
        func wait(_ prior: Int) async throws {
            for _ in 0..<120 {
                if count > prior { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw PreviewError("Missing folder refresh after INSV update.")
        }
        try await wait(0)
        try await Task.sleep(for: .milliseconds(400))
        let prior = count
        let writer = try FileHandle(forWritingTo: file)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data([2]))
        try writer.close()
        try await wait(prior)
        print("PASS live completion of a camera file with the same name")
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let mp4 = root.appendingPathComponent("01.mp4"), avi = root.appendingPathComponent("ZZZ.avi")
        let missing = root.appendingPathComponent("VID_20000101_010101_10_987.insv")
        for file in [mp4, avi, missing] { try Data([1]).write(to: file) }
        let incomplete = try await MediaQueue.open([mp4, missing, avi, missing])
        precondition(incomplete.files == [mp4, missing, avi] && incomplete.takes.count == 1)
        precondition(!incomplete.canReview(missing) && incomplete.take(for: missing)?.playable == false)
        let visible = VisibleMedia(files: incomplete.files, query: "", takes: incomplete.takes, reviewing: true)
        precondition(visible.files == [mp4, avi] && visible.videoCount == 2)
        precondition(visible.neighbor(of: 0, direction: 1) == avi)
        try await checkWatch(root, file: missing)
        try fm.removeItem(at: missing)
        print("PASS incomplete camera groups, mixed selection and counts")
        if CommandLine.arguments.count > 1 {
            let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
            let groups = try await TakeScan.scan(fixture)
            guard let source = groups.filter({ $0.reviewable && $0.members.count == 3 }).min(by: { $0.count < $1.count })
            else { throw PreviewError("Missing complete camera fixture.") }
            let paths = source.members.map { root.appendingPathComponent($0.lastPathComponent) }
            for (file, path) in zip(source.members, paths).prefix(2) { try fm.copyItem(at: file, to: path) }
            let pair = try await MediaQueue.open([paths[1]])
            precondition(pair.files == [mp4, paths[0], avi] && pair.current == paths[0] && pair.canReview(paths[0]))
            let saved = pair.currentTake!
            try fm.copyItem(at: source.members[2], to: paths[2])
            let listing = try await FolderListing.load(root, options: .init(), order: .name, reusing: pair.takes)
            let queue = listing.media!
            let complete = queue.take(for: paths[2])!
            precondition(complete.reviewable && complete.fingerprint == saved.fingerprint && complete.version != saved.version)
            precondition(TakeScan.stillCurrent(complete) && queue.selecting(paths[2])?.current == paths[0])
            let found = VisibleMedia(files: queue.files, query: paths[2].lastPathComponent, takes: queue.takes)
            precondition(found.files == [paths[0]] && found.totalVideoCount == 3)
            for path in paths {
                let single = try await MediaQueue.open([path], expandSingle: false)
                precondition(single.files == [paths[0]] && single.currentTake == complete)
            }
            let mixed = try await MediaQueue.open([avi, paths[2], mp4, paths[1], paths[0], mp4])
            precondition(mixed.files == [avi, paths[0], mp4] && mixed.takes.count == 1)
            let alias = root.appendingPathComponent("Alias", isDirectory: true)
            try fm.createSymbolicLink(at: alias, withDestinationURL: root)
            let repeated = try await MediaQueue.open([paths[1], alias.appendingPathComponent(paths[2].lastPathComponent)])
            precondition(repeated.files == [paths[0]] && repeated.currentTake == complete)
            try fm.removeItem(at: alias)
            let sub = root.appendingPathComponent("Nested", isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: false)
            for path in paths { try fm.copyItem(at: path, to: sub.appendingPathComponent(path.lastPathComponent)) }
            let other = paths[0].deletingPathExtension().appendingPathExtension("mp4")
            try Data([1]).write(to: other)
            let initial = try await FolderListing.load(root, options: .init(recursive: true), order: .name,
                                                       preferred: paths[2], fastStart: true)
            precondition(initial.deferredRecordings && initial.media?.current == paths[0])
            precondition(initial.media?.takes.count == 1 && initial.media?.currentTake?.reviewable == true)
            let direct = try await FolderListing.load(root, options: .init(recursive: true), order: .name,
                                                      preferred: mp4, fastStart: true)
            precondition(direct.deferredRecordings && direct.media?.files == [mp4] && direct.media?.takes.isEmpty == true)
            let deep = try await FolderListing.load(root, options: .init(recursive: true), order: .name,
                                                   reusing: initial.media!.takes)
            precondition(!deep.deferredRecordings && deep.media?.take(for: paths[2]) == initial.media?.currentTake)
            print("PASS preferred movie and verified lens first, complete listing reuses the selected recording")
            precondition(deep.media?.files.count == 5 && deep.media?.takes.count == 2)
            precondition(Set(deep.media!.takes.values.map(\.fingerprint)).count == 2)
            precondition(deep.media!.takes.values.allSatisfy(\.reviewable))
            let index = ArchiveIndex(directory: root.appendingPathComponent(".test-index"))
            let result = try await index.scan(LibrarySelection(roots: [root], recursive: true)) { _, _ in }
            precondition(Set(result.files) == Set(deep.media!.files))
            let metadata = await index.metadata(for: paths[0], take: complete)
            let bytes = paths.compactMap(CacheStamp.init).reduce(Int64.zero) { $0 + $1.size }
            precondition(metadata?.size == bytes && metadata?.duration == Double(complete.count) / frameRate)
            precondition(metadata?.width == nil && metadata?.height == nil)
            var filter = SmartFilter()
            filter.formats = "insv"
            filter.videoCodec = "h264"
            let matched = await filter.select(from: result.files, takes: deep.media!.takes) { _ in }
            precondition(matched == Set(deep.media!.takes.keys))
            let duplicate = try await DuplicateScan.scan(Array(deep.media!.takes.keys))
            precondition(duplicate.verified.isEmpty && duplicate.suggestions.isEmpty)
            try await index.clear()
            print("PASS archive index, grouped metadata, filter and duplicate exclusions")
            try fm.removeItem(at: paths[1])
            precondition(!TakeScan.stillCurrent(complete))
            let changed = try await FolderListing.load(root, options: .init(), order: .name, reusing: queue.takes)
            precondition(changed.media?.canReview(paths[0]) == false)
            print("PASS member open routes, late LRV, names, selection deduplication, nested copies and live refresh")
        }
        let bulk = root.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: bulk, withIntermediateDirectories: false)
        for i in 0..<10_000 {
            try Data().write(to: bulk.appendingPathComponent("test-\(i).mov"))
        }
        let started = ContinuousClock.now
        let all = try await FolderListing.load(root, options: .init(showArchive: true, recursive: true), order: .name)
        precondition(all.media?.files.count == (CommandLine.arguments.count > 1 ? 10_005 : 10_002))
        print("PASS mixed folder with 10,000 synthetic MOV files", started.duration(to: .now))
    }
}
