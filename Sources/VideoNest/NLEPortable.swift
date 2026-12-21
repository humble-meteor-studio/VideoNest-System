// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Darwin
import Foundation

/// A portable snapshot is opened as an independent project. Its URLs on disk
/// are relative, with no fallback to the originating computer's paths.
enum NLEPortable {
    static let header = Data("VNPORT 2\n".utf8)
    static let document = "Project.vnedit"
    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct Item: Identifiable, Sendable {
        let id: UUID
        let parent: UUID?
        let kind: String
        let url: URL
        let hash: String?
        let required: Bool
        let bytes: Int64?
        var available: Bool { bytes != nil && hash?.count == 64 }
        var name: String {
            func safe(_ string: String, _ limit: Int) -> String {
                String(string.unicodeScalars.prefix(limit).map {
                    $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "_"
                })
            }
            let stem = safe(url.deletingPathExtension().lastPathComponent, 80)
            let ext = safe(url.pathExtension, 16)
            return "\(stem)-\(id.uuidString)" + (ext.isEmpty ? "" : "." + ext)
        }
    }

    @concurrent static func inventory(_ project: NLEProject) async throws -> [Item] {
        try NLEDocument.validate(project)
        var used = Set<UUID>()
        for sequence in project.sequences {
            for mark in sequence.marks {
                if case .source(let id) = mark.anchor { used.insert(id) }
            }
            for track in sequence.tracks { used.formUnion(track.clips.map(\.sourceID)) }
        }
        var items = [Item]()
        func add(_ id: UUID, _ parent: UUID?, _ kind: String, _ url: URL, _ hash: String?) {
            items.append(.init(id: id, parent: parent, kind: kind, url: url, hash: hash,
                               required: used.contains(id), bytes: NLEImport.identity(url)?[2]))
        }
        for source in project.sources {
            try Task.checkCancellation()
            add(source.id, nil, "Source", source.url, source.fingerprint)
            for variant in source.variants {
                add(variant.id, source.id, variant.kind.rawValue.capitalized, variant.url, variant.fingerprint)
            }
        }
        return items
    }

    struct Plan: Sendable {
        let files: [Item]
        let manifest: Data
        let bytes: Int64
        // New projects with copied media use the same staged transaction
        // but commit a named editable document instead of a portable snapshot.
        var documentName = NLEPortable.document
        var report: Data? = nil
    }

    @concurrent static func prepare(_ project: NLEProject, selected: Set<UUID>) async throws -> Plan {
        let items = try await inventory(project)
        guard items.allSatisfy({ !$0.required || selected.contains($0.id) }) else {
            throw Issue("The selection must include all sources used by clips and markers.")
        }
        let files = items.filter { selected.contains($0.id) }
        let byID = Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0) })
        var total: Int128 = 0
        for item in files {
            guard item.available, let size = item.bytes, item.parent.map(selected.contains) ?? true else {
                throw Issue("Missing or unverified file: \(item.url.lastPathComponent). Check its source and try again.")
            }
            total += Int128(size)
        }
        var copy = project
        copy.id = UUID()
        // A private project may embed a LUT without granting permission to
        // redistribute it. Keep the name and digest for an exact local relink.
        for s in copy.sequences.indices {
            for t in copy.sequences[s].tracks.indices {
                for c in copy.sequences[s].tracks[t].clips.indices {
                    guard var a = copy.sequences[s].tracks[t].clips[c].adjustments,
                          let cube = a.cube, !cube.allowPortable else { continue }
                    a.cube?.rgba = nil
                    copy.sequences[s].tracks[t].clips[c].adjustments = a
                }
            }
        }
        copy.sources.removeAll { !selected.contains($0.id) }
        copy.sources = try copy.sources.map { original in
            var source = original
            func portable(_ id: UUID) throws -> (URL, [String]) {
                guard let name = byID[id]?.name, let url = URL(string: "Media/" + name) else {
                    throw NLEDocument.Failure.invalid
                }
                return (url, ["Media", name])
            }
            (source.url, source.portablePath) = try portable(source.id)
            source.variants.removeAll { !selected.contains($0.id) }
            for i in source.variants.indices {
                (source.variants[i].url, source.variants[i].portablePath) = try portable(source.variants[i].id)
            }
            return source
        }
        let payload = try JSONEncoder().encode(copy)
        guard payload.count <= NLEDocument.payloadLimit else { throw NLEDocument.Failure.capacity }
        var data = (copy.needsV102 ? Data("VNPORT 7\n".utf8) : copy.needsV101 ? Data("VNPORT 6\n".utf8) : copy.needsV10 ? Data("VNPORT 5\n".utf8) : copy.needsStudioFormat ? Data("VNPORT 4\n".utf8) : copy.needsCreativeFormat ? Data("VNPORT 3\n".utf8) : header) + payload
        data.append(contentsOf: SHA256.hash(data: data))
        guard let bytes = Int64(exactly: total + Int128(data.count)) else { throw NLEDocument.Failure.capacity }
        let clips = project.sequences.flatMap(\.tracks).flatMap(\.clips)
        let units = Set(clips.compactMap { $0.audio?.studio?.insert?.name })
        let cubes = Set(clips.compactMap { clip -> String? in
            guard let lut = clip.adjustments?.cube else { return nil }
            return lut.name + (lut.allowPortable && lut.rgba != nil ? " (included)" : " (relink locally)")
        })
        var lines = ["VideoNest · Handoff", "Open Project.vnedit with its Media folder.", "",
                     "Audio Units · install locally and approve on this Mac"]
        lines += units.isEmpty ? ["None"] : units.sorted()
        lines += ["", "Color LUTs"] + (cubes.isEmpty ? ["None"] : cubes.sorted())
        lines += ["", "Media and recordings · SHA-256"]
        for file in files { lines.append(file.kind + " · " + file.name + " · " + (file.hash ?? "unknown")) }
        let report = Data(lines.joined(separator: "\n").utf8)
        return Plan(files: files, manifest: data, bytes: bytes + Int64(report.count), report: report)
    }

    private static let directory = O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW
    private static let input = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK

    @concurrent static func open(_ url: URL) async throws -> NLEProject? {
        guard url.pathExtension.lowercased() == NLEDocument.ext else { return nil }
        // Avoid loading a normal project's full revision history twice.
        let fd = Darwin.open(url.path, input)
        guard fd >= 0 else { throw NLEDocument.Failure.invalid }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? reader.close() }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else {
            throw NLEDocument.Failure.invalid
        }
        guard try reader.read(upToCount: 7) == Data("VNPORT ".utf8) else { return nil }
        let (data, _) = try NLERevisionFile(url).read()
        return try decode(url, data: data, verifyContents: true)
    }

    /// The caller needs paths only. Validate the manifest and contained file
    /// locations, but never stream the media or hand out an unverified project.
    static func protectedPaths(_ url: URL, data: Data) throws -> Set<String> {
        NLEReference.paths(try decode(url, data: data, verifyContents: false))
    }

    private static func decode(_ url: URL, data: Data, verifyContents: Bool) throws -> NLEProject {
        let v102 = data.starts(with: Data("VNPORT 7\n".utf8))
        let v101 = v102 || data.starts(with: Data("VNPORT 6\n".utf8))
        let v10 = v101 || data.starts(with: Data("VNPORT 5\n".utf8))
        guard v10 || data.starts(with: Data("VNPORT 4\n".utf8)) || data.starts(with: Data("VNPORT 3\n".utf8)) || data.starts(with: header) || data.starts(with: Data("VNPORT 1\n".utf8)) else { throw NLEDocument.Failure.version }
        guard data.count > header.count + 32, data.count <= header.count + NLEDocument.payloadLimit + 32,
              data.suffix(32).elementsEqual(SHA256.hash(data: data.dropLast(32))),
              var copy = try? JSONDecoder().decode(NLEProject.self, from: data.dropFirst(header.count).dropLast(32))
        else { throw NLEDocument.Failure.invalid }
        guard v102 || !copy.needsV102 else { throw NLEDocument.Failure.version }
        guard v101 || !copy.needsV101 else { throw NLEDocument.Failure.version }
        guard v10 || !copy.needsV10 else { throw NLEDocument.Failure.version }
        guard v10 || !copy.needsStudioFormat || data.starts(with: Data("VNPORT 4\n".utf8)) else { throw NLEDocument.Failure.version }
        let base = url.deletingLastPathComponent()
        let root = Darwin.open(base.path, directory)
        guard root >= 0 else { throw NLEDocument.Failure.invalid }
        defer { close(root) }
        let media = openat(root, "Media", directory)
        guard media >= 0 else { throw Issue("The Media folder is missing or unsafe.") }
        defer { close(media) }
        func resolve(_ link: URL, _ path: [String]?, _ hash: String?) throws -> URL {
            guard let path, path.count == 2, path[0] == "Media", NLEVariant.valid(path: path),
                  path[1].utf8.count <= 255, path[1].utf8.allSatisfy({
                      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                          $0 == 45 || $0 == 46 || $0 == 95
                  }), link.baseURL == nil, link.absoluteString == path.joined(separator: "/"),
                  let hash, hash.count == 64 else { throw Issue("Unsafe portable media reference.") }
            let resolved = base.appendingPathComponent("Media", isDirectory: true)
                .appendingPathComponent(path[1], isDirectory: false)
            let fd = openat(media, path[1], input)
            guard fd >= 0 else { throw Issue("Missing or unsafe file: " + path[1]) }
            defer { close(fd) }
            if verifyContents {
                try stream(fd, expected: hash, name: path[1])
            } else {
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
                else { throw NLEDocument.Failure.invalid }
            }
            try check(fd, at: resolved)
            return resolved
        }
        for i in copy.sources.indices {
            var source = copy.sources[i]
            source.url = try resolve(source.url, source.portablePath, source.fingerprint)
            for j in source.variants.indices {
                let variant = source.variants[j]
                source.variants[j].url = try resolve(variant.url, variant.portablePath, variant.fingerprint)
            }
            copy.sources[i] = source
        }
        try check(media, at: base.appendingPathComponent("Media", isDirectory: true))
        try check(root, at: base)
        copy.id = UUID()
        try NLEDocument.validate(copy)
        return copy
    }

    private static func check(_ fd: Int32, at url: URL) throws {
        var pinned = stat(), current = stat()
        guard fstat(fd, &pinned) == 0, lstat(url.path, &current) == 0,
              pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino else {
            throw NLEDocument.Failure.conflict
        }
    }

    static func stream(_ fd: Int32, expected: String, name: String,
                       output: FileHandle? = nil, progress: (Int) -> Void = { _ in }) throws {
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        for attempt in 0...1 {
            var before = stat(), after = stat()
            guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
                  output != nil || before.st_nlink == 1 else { throw Issue("Unsafe media file: " + name) }
            var hash = SHA256(), count: Int64 = 0
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                count += Int64(chunk.count)
                guard count <= before.st_size else { throw NLEImport.Failure.changed }
                hash.update(data: chunk)
                try output?.write(contentsOf: chunk)
                if attempt == 0 { progress(chunk.count) }
            }
            guard count == before.st_size, fstat(fd, &after) == 0,
                  before.st_size == after.st_size, before.st_nlink == after.st_nlink,
                  before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
            else { throw NLEImport.Failure.changed }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected
            else { throw Issue("The SHA-256 check failed for " + name + ".") }
            if before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
               before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec { return }
            // Metadata can settle after moving a folder. Require a second complete,
            // stable read on the same descriptor. Never append to an output twice.
            guard attempt == 0, output == nil else { throw NLEImport.Failure.changed }
            try reader.seek(toOffset: 0)
        }
    }
}

extension NLEPortable {
    static func freeSpace(_ folder: URL) throws -> Int64 {
        var fs = statfs()
        guard statfs(folder.path, &fs) == 0 else { throw NLEDocument.Failure.write }
        return Int64(clamping: Int128(fs.f_bavail) * Int128(fs.f_bsize))
    }

    /// Build a private sibling, then publish the whole tree in one exclusive
    /// rename. Only remove entries created by this invocation on cancellation.
    @concurrent static func collect(_ plan: Plan, to destination: URL,
                                    beforeCommit: @Sendable () async throws -> Void = {},
                                    progress: @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try Task.checkCancellation()
        let parent = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent
        let document = plan.documentName
        guard NLEVariant.valid(path: [document]), document.hasSuffix("." + NLEDocument.ext),
              document.utf8.count <= 255, destination.isFileURL, destination.query == nil, destination.fragment == nil,
              !destination.path.utf8.contains(0), NLEVariant.valid(path: [name]),
              destination.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true
        else { throw NLEDocument.Failure.invalid }
        let root = Darwin.open(parent.path, directory)
        guard root >= 0 else { throw NLEDocument.Failure.write }
        defer { close(root) }
        var st = stat()
        guard fstatat(root, name, &st, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
            throw Issue("Choose a new folder name. Existing items will not be replaced.")
        }
        guard try freeSpace(parent) >= plan.bytes else { throw Issue("Insufficient space on the selected volume.") }
        let temp = ".vn-collect-\(UUID())"
        let staged = parent.appendingPathComponent(temp, isDirectory: true)
        guard mkdirat(root, temp, 0o700) == 0 else { throw NLEDocument.Failure.write }
        var published = false
        defer { if !published { unlinkat(root, temp, AT_REMOVEDIR) } }
        let stage = openat(root, temp, directory)
        guard stage >= 0 else { throw NLEDocument.Failure.write }
        defer { close(stage) }
        guard mkdirat(stage, "Media", 0o700) == 0 else { throw NLEDocument.Failure.write }
        defer { if !published { unlinkat(stage, "Media", AT_REMOVEDIR) } }
        let media = openat(stage, "Media", directory)
        guard media >= 0 else { throw NLEDocument.Failure.write }
        var created = [String]()
        defer {
            if !published { for leaf in created { unlinkat(media, leaf, 0) } }
            close(media)
        }
        var done = 0.0, last = -1.0
        func advance(_ bytes: Int) {
            done += Double(bytes)
            let value = min(0.99, done / (2 * Double(plan.bytes)))
            if value - last >= 0.005 { progress(value); last = value }
        }
        for item in plan.files {
            try Task.checkCancellation()
            let fd = Darwin.open(item.url.path, input)
            guard fd >= 0 else { throw Issue("Missing or unreadable file: " + item.url.lastPathComponent) }
            defer { close(fd) }
            let copy = openat(media, item.name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard copy >= 0 else { throw NLEDocument.Failure.write }
            created.append(item.name)
            let writer = FileHandle(fileDescriptor: copy, closeOnDealloc: true)
            defer { try? writer.close() }
            guard let hash = item.hash else { throw NLEDocument.Failure.invalid }
            try stream(fd, expected: hash, name: item.url.lastPathComponent, output: writer, progress: advance)
            try check(fd, at: item.url)
            try writer.synchronize()
            try writer.seek(toOffset: 0)
            try stream(copy, expected: hash, name: item.name, progress: advance)
            try check(copy, at: staged.appendingPathComponent("Media").appendingPathComponent(item.name))
        }
        try Task.checkCancellation()
        let projectFile = staged.appendingPathComponent(document)
        try check(stage, at: staged)
        let file = try NLERevisionFile(projectFile, writing: true)
        _ = try file.publish(plan.manifest, replacing: nil)
        defer { if !published { unlinkat(stage, document, 0) } }
        guard try file.read().0 == plan.manifest else { throw NLEDocument.Failure.write }
        var createdReport = false
        defer { if createdReport && !published { unlinkat(stage, "Handoff.txt", 0) } }
        if let report = plan.report {
            let fd = openat(stage, "Handoff.txt", O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw NLEDocument.Failure.write }
            createdReport = true
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: report)
            try handle.synchronize()
            try handle.close()
        }
        try await beforeCommit()
        try check(media, at: staged.appendingPathComponent("Media"))
        try check(stage, at: staged)
        try check(root, at: parent)
        try Task.checkCancellation()
        guard renameatx_np(root, temp, root, name, UInt32(RENAME_EXCL)) == 0 else {
            throw NLEDocument.Failure.conflict
        }
        published = true
        progress(1)
        return destination.appendingPathComponent(document, isDirectory: false)
    }
}
