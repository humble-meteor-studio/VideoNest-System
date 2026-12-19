// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

@main enum PortableChecks {
    typealias Portable = NLEPortable
    struct Failure: Error { let message: String }
    static var fm: FileManager { FileManager.default }
    static let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func reject<T>(_ why: String, _ op: () async throws -> T) async throws {
        do { _ = try await op() }
        catch { print("PASS refused", why, error.localizedDescription); return }
        throw Failure(message: why)
    }
    static func main() async {
        do {
            if CommandLine.arguments[1] == "collect" {
                guard root.lastPathComponent.hasPrefix("vn-portable.") else { exit(2) }
                try await collect()
            } else {
                guard root.lastPathComponent == "away",
                      root.deletingLastPathComponent().lastPathComponent.hasPrefix("vn-portable.") else { exit(2) }
                try await reopen()
            }
        } catch { print("FAIL", error); exit(1) }
    }

    static func collect() async throws {
        let original = root.appendingPathComponent("originals/Film å #1.mov")
        let proxy = root.appendingPathComponent("originals/proxy.mov")
        var source = try await NLEImport.scan(original)
        source.recoveredFrom = String(repeating: "a", count: 64)
        let variant = NLEVariant(kind: .proxy, url: proxy, originalFingerprint: source.fingerprint!,
                                 fingerprint: try NLEMedia.fingerprint(proxy), duration: source.duration,
                                 segments: [.init(originalStart: 0, originalEnd: source.duration, copyStart: 0)])
        source.variants = [variant]
        let lost = NLESource(url: root.appendingPathComponent("missing.mov"), duration: 10)
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
        let mark = NLEMark(anchor: .source(source.id), start: 0, end: NLETime.scale, text: "Title", isTitle: true)
        let seq = NLESequence(name: "Travel", settings: .init(width: 384, height: 192),
                              tracks: [.init(name: "V1", kind: .video, clips: [clip])], marks: [mark])
        let project = NLEProject(sources: [source, lost], sequences: [seq], activeSequenceID: seq.id,
                                 playhead: NLETime.scale)
        let items = try await Portable.inventory(project)
        try check(items.count == 3 && items[0].required && !items[1].required && !items[2].available, "inventory")
        let selected = Set([source.id, variant.id])
        try await reject("missing optional file") { try await Portable.prepare(project, selected: selected.union([lost.id])) }
        try await reject("missing mandatory choice") { try await Portable.prepare(project, selected: []) }
        let plan = try await Portable.prepare(project, selected: selected)
        try check(plan.bytes == Int64(plan.manifest.count) + 2 * items[0].bytes!, "size")
        let payload = String(decoding: plan.manifest.dropLast(32), as: UTF8.self)
        try check(!payload.contains("originals") && !payload.contains("file:") && !payload.contains("missing.mov"), "absolute fallback")
        let cancel = root.appendingPathComponent("Interrupted")
        do {
            _ = try await Task {
                try await Portable.collect(plan, to: cancel, progress: { _ in withUnsafeCurrentTask { $0?.cancel() } })
            }.value
            throw Failure(message: "cancel ignored")
        } catch is CancellationError {}
        try check(!fm.fileExists(atPath: cancel.path) && !(try fm.contentsOfDirectory(atPath: root.path)).contains {
            $0.hasPrefix(".vn-collect-")
        }, "partial copy")
        print("PASS canceled after first write, no leftovers")
        let target = root.appendingPathComponent("Collected", isDirectory: true)
        let url = try await Portable.collect(plan, to: target)
        try await reject("occupied destination") { try await Portable.collect(plan, to: target) }
        try check(try Data(contentsOf: url) == plan.manifest, "overwrite")
        var wrong = project
        wrong.sources[0].variants[0].fingerprint = String(repeating: "b", count: 64)
        let conflict = try await Portable.prepare(wrong, selected: selected)
        try await reject("incorrect source digest") { try await Portable.collect(conflict, to: cancel) }
        let standard = root.appendingPathComponent("normal.vnedit")
        try NLEDocument.encode(.init(id: UUID(), project: project), previous: nil).write(to: standard)
        try check(try await Portable.open(standard) == nil, "regular project")
        if !CommandLine.arguments[2].isEmpty {
            let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let sample = try await Portable.collect(plan, to: folder)
            print("Fixture:", sample.path)
        }
        print("PASS inventory, exact size, selection, relative manifest, normal format")
    }

    static func reopen() async throws {
        let folder = root.appendingPathComponent("New Place")
        let file = folder.appendingPathComponent(Portable.document)
        guard let project = try await Portable.open(file), let source = project.sources.first,
              let variant = source.variants.first else { throw Failure(message: "open") }
        try check(project.sources.count == 1 && project.playhead == NLETime.scale &&
                  project.sequences[0].marks[0].isTitle && source.recoveredFrom == String(repeating: "a", count: 64),
                  "restored metadata")
        let reimport = try await NLEImport.scan(source.url)
        try check(reimport.presentationTimes == source.presentationTimes && reimport.presentationTimes.count == 50,
                  "read moved video")
        print("PASS isolated reopen without originals, 50 real frames, proxy, title, recoveredFrom, playhead")
        let outside = root.appendingPathComponent("outside.mov")
        try fm.moveItem(at: variant.url, to: outside)
        try fm.createSymbolicLink(at: variant.url, withDestinationURL: outside)
        try await reject("variant symlink") { try await Portable.open(file) }
        try fm.removeItem(at: variant.url)
        try fm.moveItem(at: outside, to: variant.url)
        let media = folder.appendingPathComponent("Media")
        try fm.moveItem(at: media, to: outside)
        try fm.createSymbolicLink(at: media, withDestinationURL: outside)
        try await reject("Media symlink") { try await Portable.open(file) }
        try fm.removeItem(at: media)
        try fm.moveItem(at: outside, to: media)
        let data = try Data(contentsOf: file)
        var hostile = try JSONDecoder().decode(NLEProject.self, from: data.dropFirst(Portable.header.count).dropLast(32))
        for path in [["..", "outside.mov"], ["Media", "../outside.mov"], ["Media", "%2e%2e%2foutside.mov"]] {
            hostile.sources[0].portablePath = path
            hostile.sources[0].url = URL(string: path.joined(separator: "/"))!
            var altered = try Portable.header + JSONEncoder().encode(hostile)
            altered.append(contentsOf: SHA256.hash(data: altered))
            try altered.write(to: file)
            try await reject("traversal with valid checksum") { try await Portable.open(file) }
        }
        try data.write(to: file)
        var modified = try Data(contentsOf: source.url)
        modified[0] ^= 1
        try modified.write(to: source.url)
        try await reject("same-size copy tampering") { try await Portable.open(file) }
    }
}
