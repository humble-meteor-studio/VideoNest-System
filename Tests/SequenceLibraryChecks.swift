// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SequenceLibraryChecks {
    struct Failure: Error { let why: String }
    static func check(_ result: Bool, _ why: String) throws {
        guard result else { throw Failure(why: why) }
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error); exit(1) }
    }

    @MainActor private final class Counter { var value = 0 }

    @MainActor static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-library.") else { exit(2) }
        let session = root.appendingPathComponent("session", isDirectory: true)
        let clips = root.appendingPathComponent("clips", isDirectory: true)
        let video = clips.appendingPathComponent("source.mov")
        let empty = NLEProject(sources: [], sequences: [.init(name: "Assembly", tracks: [
            .init(name: "V1", kind: .video), .init(name: "A1", kind: .audio)
        ])])
        var library = try SequenceLibrary.load(directory: session)
        try library.include([clips, video], hash: true)
        try library.rebuild(project: empty, offline: [])
        guard library.rows.count == 2, let item = library.rows.first(where: { $0.item.name == "source.mov" })?.item
        else { throw Failure(why: "missed subfolder, linked or duplicate file") }
        let group = SequenceLibrary.Group(kind: .collection, name: "Shots")
        let folder = SequenceLibrary.Group(kind: .folder, name: "Rushes")
        library.record.groups = [group, folder]
        try library.change(item) {
            $0.favorite = true
            $0.rating = 4
            $0.folder = folder.id
            $0.collections.insert(group.id)
        }
        try library.save(directory: session)
        let project = try await SequenceLibrary.append(item, range: 0.5..<1.5, name: "Park",
                                                       to: empty, sequence: 0, layer: 1)
        var loaded = try SequenceLibrary.load(directory: session)
        try loaded.rebuild(project: project, offline: [])
        try check(loaded.record == library.record && loaded.results(query: "park rushes", filter: .favorites,
                  group: group.id, stars: 4).map(\.id) == [item.id], "lost search, decisions or usage")
        try check(loaded.results(query: "assembly", filter: .used, group: folder.id, stars: 1).count == 1,
                  "missing clip usage")
        print("PASS files, directories, nested reference, symlink skip, named interval, search, collection, folder and rating")
        let moved = root.appendingPathComponent("moved.mov")
        let wrong = root.appendingPathComponent("wrong.mov")
        try fm.moveItem(at: video, to: moved)
        defer { try? fm.moveItem(at: moved, to: video) }
        var bytes = try Data(contentsOf: moved)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: wrong)
        try loaded.rebuild(project: project, offline: [])
        try check(loaded.results(query: "", filter: .missing, group: nil, stars: 0).count == 1, "not offline")
        do {
            _ = try loaded.relink(item, to: wrong, project: project)
            throw Failure(why: "accepted wrong media")
        } catch NLEImport.Failure.changed {}
        let revised = try loaded.relink(item, to: moved, project: project)
        try check(revised.sources[0].url == moved && revised.sources[0].id == project.sources[0].id, "wrong relink")
        try loaded.save(directory: session)
        do {
            try library.save(directory: session)
            throw Failure(why: "overwrote newer decisions")
        } catch NLEDocument.Failure.conflict {}
        print("PASS missing source, wrong bytes, verified relink and stale save")
        let changes = Counter()
        let watch = FolderWatch(root: clips, recursive: true) { changes.value += 1 }
        defer { withExtendedLifetime(watch) {} }
        for _ in 0..<50 where changes.value == 0 { try await Task.sleep(for: .milliseconds(50)) }
        let initial = changes.value
        let added = clips.appendingPathComponent("second/new.mov")
        try fm.copyItem(at: moved, to: added)
        for _ in 0..<100 where changes.value == initial { try await Task.sleep(for: .milliseconds(50)) }
        try check(initial > 0 && changes.value > initial, "nested watch missed new movie")
        let (rebuilt, _) = try await loaded.performing(.rebuild, directory: session, project: revised,
                                                       offline: [], sequence: 0, layer: 1)
        try check(rebuilt.rows.count == 3 && rebuilt.results(query: "moved", filter: .favorites,
                  group: group.id, stars: 4).count == 1, "rebuild lost decisions")
        print("PASS recursive watch, explicit index rebuild and retained decisions")
        var assets = SequenceLibrary()
        try assets.include([root.appendingPathComponent("assets")])
        guard let sound = assets.record.items.first(where: { $0.name == "music.wav" }),
              let photo = assets.record.items.first(where: { $0.name == "still.png" }),
              await SequenceLibrary.thumbnail(photo.url) != nil else { throw Failure(why: "media import") }
        var renamed = empty
        renamed.sequences[0].tracks[0].name = "Picture"
        renamed.sequences[0].tracks[1].name = "Sound"
        let music = try await SequenceLibrary.append(sound, range: nil, name: "Music", to: renamed, sequence: 0, layer: 1)
        let still = try await SequenceLibrary.append(photo, range: nil, name: "Still", to: music, sequence: 0, layer: 1)
        try check(still.sequences[0].tracks[0].clips.first?.duration == 5 * NLETime.scale &&
                  still.sequences[0].tracks[1].clips.first?.duration == NLETime.scale, "independent media")
        print("PASS still image, thumbnail, audio-only media, renamed track targets")
    }
}
