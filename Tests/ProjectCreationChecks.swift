// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
@testable import PlayerCore

@main enum ProjectCreationChecks {
    struct Issue: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Issue(message: why) }
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let store = NLEDocumentStore(directory: root.appendingPathComponent("profile"))
        let a = root.appendingPathComponent("A/Source.mov")
        let b = root.appendingPathComponent("B/Source.mov")
        let target = root.appendingPathComponent("Projects", isDirectory: true)
        let custom = NLESettings(width: 720, height: 1280, fpsNumerator: 30000, fpsDenominator: 1001,
                                 sampleRate: 44_100, channels: 1)
        func request(_ name: String, _ urls: [URL] = [], copy: Bool = false, auto: Bool = true,
                     ids: [URL: String]? = nil, directory: URL? = nil) -> ProjectCreation {
            ProjectCreation(name: name, location: directory ?? target, settings: custom, videoTracks: 3,
                            audioTracks: 1, autoSave: false, proxies: true, automatic: auto,
                            copyMedia: copy, media: urls, expectedIDs: ids)
        }
        func reject(_ item: ProjectCreation) async throws {
            do {
                _ = try await item.create(store: store)
                throw Issue(message: "Unexpected creation of " + item.name)
            } catch let failure as Issue { throw failure } catch { }
        }
        for name in [" ", "..", "../Project", "A/B", ".hidden", "A:B", "test.VNEDIT", String(repeating: "A", count: 241)] {
            try await reject(request(name))
        }
        for (v, s) in [(0, 1), (9, 1), (1, 0), (1, Int.max)] {
            try check(ProjectCreation.validation(name: "New", settings: custom, videoTracks: v, audioTracks: s) != nil, "tracks")
        }
        for bad in [NLESettings(width: 555), NLESettings(height: 8194), NLESettings(fpsDenominator: 0),
                    NLESettings(colorSpace: "HDR"), NLESettings(channels: 9), NLESettings(sampleRate: 12000),
                    NLESettings(background: NLEBackground(red: .nan))] {
            try check(ProjectCreation.validation(name: "New", settings: bad, videoTracks: 1, audioTracks: 1) != nil, "format")
        }
        let blank = try await request("  Lake Roxen  ").create(store: store)
        let blankSequence = blank.project.sequences[0]
        try check(blankSequence.name == "Lake Roxen" && blankSequence.matchFirstVideo == true &&
                  blankSequence.tracks.map(\.name) == ["V1", "V2", "V3", "A1"] && blankSequence.duration == 0 &&
                  blank.project.autoSave == false && blank.project.autoProxies == true, "blank layout")
        try check(blank.revision.url == target.appendingPathComponent("Lake Roxen.vnedit"), "filename")
        try await reject(request("Lake Roxen"))
        try check(try store.inspect(blank.revision.url).revision == blank.revision, "overwrite")
        try check(try await request("Custom", auto: false).create(store: store).project.sequences[0].matchFirstVideo == false,
                  "custom prompt missing")
        print("PASS blank tracks, settings, autosave, proxy preference, validation and overwrite protection")

        let kept = [a: ReviewStore.identity(for: a)!, b: ReviewStore.identity(for: b)!]
        let linked = try await request("Review", [b, a], ids: kept).create(store: store)
        let sequence = linked.project.sequences[0]
        try check(sequence.settings.width == 240 && sequence.settings.height == 320 && sequence.settings.fpsNumerator == 30 &&
                  sequence.settings.sampleRate == 44_100 && sequence.settings.channels == 1, "matched format")
        try check(sequence.matchFirstVideo == nil && sequence.tracks[0].clips.count == 2 &&
                  sequence.tracks[3].clips.count == 1 && sequence.tracks[3].clips[0].start == 3 * NLETime.scale &&
                  sequence.tracks[3].clips[0].linkID == sequence.tracks[0].clips[1].linkID, "linked audio offset")
        try check(linked.project.sources.map(\.url) == [b, a], "link changed paths")
        var stalePreview = request("Invalid", [a], copy: true)
        stalePreview.previewIdentity = NLEImport.identity(b)
        try await reject(stalePreview)
        try await reject(request("Invalid", [a], copy: true, ids: [a: "changed"]))
        try await reject(request("Invalid", [b, root.appendingPathComponent("missing.mov")], copy: true))
        try await reject(request("Invalid", [a, blank.revision.url], copy: true))
        try check(!FileManager.default.fileExists(atPath: target.appendingPathComponent("Invalid").path), "partial output")
        print("PASS kept import order, source identity, first clip matching, audio offset and all-or-nothing failures")

        let copied = try await request("Copied", [a, b], copy: true, auto: false).create(store: store)
        try check(copied.project.sequences[0].settings == custom, "custom settings changed")
        try check(copied.revision.url == target.appendingPathComponent("Copied/Copied.vnedit"), "copy location")
        let paths = copied.project.sources.map(\.url)
        try check(paths[0] != paths[1], "collision")
        for (url, input) in zip(paths, [a, b]) {
            try check(url.deletingLastPathComponent().path == target.appendingPathComponent("Copied/Media").path, "media path")
            try check(try NLEMedia.fingerprint(url) == NLEMedia.fingerprint(input), "copied bytes")
        }
        var update = try store.open(copied.revision.url).project
        update.sequences[0].name = "Edited"
        let saved = try store.save(update, to: copied.revision.url, replacing: copied.revision)
        try await reject(request("Copied", [a], copy: true))
        try check(try store.open(saved.revision.url).revision == saved.revision, "second save")
        try check(try store.recent().first == copied.revision.url, "recents")
        print("PASS editable copied project, two identical basenames, verified hashes, recents and second save")

        let cancelled = request("Cancelled", [a,b], copy: true)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await cancelled.create(store: store)
        }
        do { _ = try await task.value; throw Issue(message: "Cancelled import committed") }
        catch is CancellationError { }
        let alias = root.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        try await reject(request("AliasFile", [a], directory: alias))
        try await reject(request("AliasFolder", [a], copy: true, directory: alias))
        let all = try FileManager.default.contentsOfDirectory(atPath: target.path)
        try check(all.count == 4, "unexpected leftovers: " + all.joined(separator: ", "))
        print("PASS cancellation and symbolic link protection")

        let fast = try await request("Fast", [root.appendingPathComponent("Fast.mov")]).create(store: store)
        try check(fast.project.sequences[0].settings.fpsNumerator == 120, "120 fps import")
        let movie = root.appendingPathComponent("Render.mov")
        try await NLEWriter.write(fast.project, sequenceID: fast.project.sequences[0].id, to: movie)
        let result = try await NLEImport.scan(movie)
        try check(result.presentationTimes.count == 120, "120 fps output")
        print("PASS 120 fps automatic import and rendered 120 frames")
    }
}
