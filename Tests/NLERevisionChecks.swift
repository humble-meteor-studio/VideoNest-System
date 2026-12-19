// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CryptoKit

@main enum RevisionChecks {
    struct Failure: Error { let message: String }
    static func check(_ condition: Bool, _ why: String) throws {
        guard condition else { throw Failure(message: why) }
    }
    static func reject(_ reason: String, _ operation: () throws -> Void) throws {
        do { try operation() }
        catch { print("PASS refused", reason, error); return }
        throw Failure(message: reason)
    }
    static func main() {
        do { try run() } catch { print("FAIL", error); exit(1) }
    }

    static func run() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-revision."),
              let session = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] else { exit(2) }
        let store = NLEDocumentStore(directory: URL(fileURLWithPath: session, isDirectory: true))
        let url = root.appendingPathComponent("Assembly.vnedit")
        let source = NLESource(url: root.appendingPathComponent("missing.mov"), duration: 100,
                               presentationTimes: [0, 15, 20, 72, 90])
        let track = NLETrack(name: "V1", kind: .video, clips: [
            .init(sourceID: source.id, start: 0, sourceIn: 15, sourceOut: 90)
        ])
        let project = NLEProject(sources: [source], sequences: [.init(name: "A", tracks: [track])])
        switch CommandLine.arguments[1] {
        case "seed":
            let a = try store.saveDraft(project)
            var b = project
            b.sequences[0].name = "B"
            try store.saveDraft(b, replacing: a.revision)
            return
        case "crash":
            let b = try store.open(store.drafts()[0])
            var c = b.project
            c.sequences[0].name = "C"
            try store.saveDraft(c, replacing: b.revision)
            exit(2)
        default: break
        }
        let saved = try store.drafts()
        try check(saved.count == 1, "unexpected crash debris")
        let b = try store.open(saved[0])
        try check(b.project.sequences[0].name == "B" && b.previous?.sequences[0].name == "A", "torn recovery")
        print("PASS process exit after staging and sync, recovered current and previous offline revisions")
        let other = try store.saveDraft(b.project)
        let latest = try store.saveDraft(b.project, replacing: b.revision)
        try reject("stale discard") { try store.clearDraft(b.revision) }
        try reject("other project in same draft") { try store.saveDraft(project, replacing: latest.revision) }
        try store.clearDraft(latest.revision)
        try check(try store.drafts().count == 1 && fm.fileExists(atPath: other.revision.url.path), "session isolation")
        try store.clearDraft(other.revision)
        try check(try store.drafts().isEmpty && store.recent().isEmpty, "drafts leaked into recent")
        let one = try store.save(project, to: url)
        let copy = root.appendingPathComponent("Copy.vnedit")
        let otherDoc = try store.save(project, to: copy)
        try reject("discard project") { try store.clearDraft(one.revision) }
        try reject("new file over existing") { try store.save(project, to: url) }
        try reject("another project's save") { try store.save(b.project, to: url, replacing: one.revision) }
        try reject("wrong URL") { try store.save(project, to: url, replacing: otherDoc.revision) }
        var changed = project
        changed.sequences[0].name = "Changed"
        let two = try store.save(changed, to: url, replacing: one.revision)
        try reject("stale save") { try store.save(project, to: url, replacing: one.revision) }
        let restored = try store.open(url)
        try check(restored.previous == project && restored.project == changed && restored.revision == two.revision,
                  "wrong previous revision")
        try check(try store.recent() == [url, copy], "recent save order")
        _ = try store.inspect(copy)
        try check(try store.recent() == [url, copy], "Home preview changed the order")
        _ = try store.open(copy, remember: true)
        try check(try store.recent() == [copy, url], "editor open did not promote recent")
        try store.removeRecent(copy)
        try check(try store.recent() == [url], "forgot the wrong project")
        try check(try store.inspect(copy).revision == otherDoc.revision, "forget changed the file")
        try store.clearRecent()
        try check(try store.recent().isEmpty && store.inspect(url).revision == two.revision, "clear touched project")
        let three = try store.save(project, to: url, replacing: restored.revision)
        try check(try store.open(url).previous == changed && three.revision.previousID == two.revision.id, "revision roll")
        let bytes = try Data(contentsOf: url)
        try bytes.write(to: url, options: .atomic)
        try reject("external inode replacement") { try store.save(project, to: url, replacing: three.revision) }
        let external = try store.open(url)
        let modified = try fm.attributesOfItem(atPath: url.path)[.modificationDate]!
        var bad = bytes
        bad[bad.count / 2] ^= 1
        try bad.write(to: url)
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        try reject("edited bytes") { try store.save(project, to: url, replacing: external.revision) }
        try check(try Data(contentsOf: url) == bad, "damaged project overwritten")
        try reject("bad checksum") { _ = try store.open(url) }
        try Data("VNEDIT 99\n".utf8).write(to: url)
        try reject("future version") { _ = try store.open(url) }
        let link = root.appendingPathComponent("Link.vnedit")
        try fm.createSymbolicLink(at: link, withDestinationURL: copy)
        try reject("symlink") { _ = try store.open(link) }
        try reject("symlink write") { try store.save(project, to: link) }
        try check(try store.open(copy).revision == otherDoc.revision, "link target changed")
        print("PASS recent order, independent drafts and saved copies, offline PTS, external changes and integrity")
        // A v2/v3-compatible payload with each legacy envelope. The full
        // Projects80 test also uses an actual file written by the 7.1 core.
        for version in [2,3] {
            let url = root.appending(path: "Earlier\(version).vnedit")
            var bytes = try Data(contentsOf: copy).dropLast(32)
            bytes.replaceSubrange(0..<NLEDocument.header.count, with: Data("VNEDIT \(version)\n".utf8))
            bytes.append(contentsOf: SHA256.hash(data: bytes))
            try bytes.write(to: url, options: .withoutOverwriting)
            let doc = try store.inspect(url)
            try check(doc.revision.requiresNewFile && doc.project == project, "earlier project")
            try reject("VNEDIT \(version) in-place upgrade") {
                try store.save(doc.project, to: url, replacing: doc.revision)
            }
            try check(try Data(contentsOf: url) == bytes, "earlier file changed")
            let current = try store.duplicate(doc.project, to: root.appending(path: "Upgrade\(version).vnedit"))
            try check(!current.revision.requiresNewFile && current.project.id != doc.project.id, "copy")
        }
        try capacity(project, store, root)
    }

    static func capacity(_ project: NLEProject, _ store: NLEDocumentStore, _ root: URL) throws {
        for (clips, marks) in [(1000, 100), (1001, 101), (10_000, 10_000)] {
            var large = project
            let id = project.sources[0].id
            large.sequences[0].tracks[0].clips = (0..<clips).map {
                .init(sourceID: id, start: Int64($0), sourceIn: 0, sourceOut: 1)
            }
            large.sequences[0].marks = (0..<marks).map {
                .init(anchor: .sequence, start: Int64($0), end: Int64($0 + 1), text: "Marker")
            }
            let location = root.appendingPathComponent("Count-\(clips).vnedit")
            try store.save(large, to: location)
            try check(try store.open(location).project == large, "count truncation")
            print("PASS round trip", clips, "clips", marks, "marks")
            if clips == NLEDocument.clipLimit {
                large.sequences[0].marks.append(.init(anchor: .sequence, start: 0, end: 1, text: "limit"))
                try reject("mark limit + 1") { try NLEDocument.validate(large) }
                large.sequences[0].marks.removeLast()
                large.sequences[0].tracks[0].clips.append(.init(sourceID: id, start: Int64(clips), sourceIn: 0, sourceOut: 1))
                try reject("clip limit + 1") { try NLEDocument.validate(large) }
            }
        }
        var large = project
        large.sequences[0].name = ""
        let empty = try JSONEncoder().encode(NLEDocument.Snapshot(id: UUID(), project: large)).count
        for size in [4_194_304, 4_194_305, NLEDocument.payloadLimit, NLEDocument.payloadLimit + 1] {
            large.sequences[0].name = String(repeating: "A", count: size - empty)
            let location = root.appendingPathComponent("Size-\(size).vnedit")
            if size > NLEDocument.payloadLimit {
                try reject("revision size + 1") { try store.save(large, to: location) }
                try check(!FileManager.default.fileExists(atPath: location.path), "oversized file published")
            } else {
                try store.save(large, to: location)
                try check(try store.open(location).project == large, "byte truncation")
                let actual = try Data(contentsOf: location, options: .mappedIfSafe).count
                try check(actual == size + NLEDocument.header.count + 40, "wrong boundary")
                print("PASS encoded revision bytes", size, "document bytes", actual)
            }
        }
    }
}
