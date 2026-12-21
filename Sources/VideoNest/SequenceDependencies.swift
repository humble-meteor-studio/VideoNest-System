// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Synchronization

/// Lazy and local. No project file, media content or library is scanned on
/// Player launch or selection. Query only on an explicit file operation.
final class SequenceDependencies: Sendable {
    static let shared: SequenceDependencies = {
        let test = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]
        let directory = test.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.applicationSupportDirectory.appendingPathComponent(SystemStorage.folder, isDirectory: true)
        return SequenceDependencies(directory: directory, preferences: true, active: { NLEExportJob.activeSources().map(\.url) })
    }()

    struct Warning: LocalizedError, Sendable {
        let affected: [String]
        let unchecked: Bool
        var reason: String? = nil
        var errorDescription: String? {
            if let reason {
                return reason + " Check the file, permissions and connected disks, then try again. Review protected folders in Settings → Media Protection. Unregistered projects cannot be checked."
            }
            let names = affected.joined(separator: ", ")
            var message = names.isEmpty ? "A project folder, reference index or export queue could not be checked. Check connected disks and Settings → Media Protection." : "This file is used by " + names + "."
            if unchecked { message += " A project changed or could not be checked. Reopen it before moving the file." }
            return message + " Unregistered projects cannot be checked."
        }
    }

    private struct Owner: Sendable {
        let name: String
        let paths: Set<String>
    }

    private struct Index: Sendable {
        var stamp: [Int64]?
        var records: [String: [NLEReference]] = [:]
        var incomplete = false
    }

    private let owners = Mutex<[UUID: Owner]>([:])
    private let cache = Mutex(Index())
    private let sceneFile: URL
    private let sceneStamp = Mutex<NLERevisionFile.Stamp?>(nil)
    static let legacyKey = "protectEarlierStudioProfiles"
    static let foldersKey = "protectAdditionalStudioFolders"
    private let preferences: Bool
    private let directory: URL
    private let journals = Mutex<[URL: (NLERevisionFile.Stamp, Set<URL>)]>([:])
    private let profiles = Mutex<[URL: SequenceDependencies]>([:])
    private struct SelectedReference: Sendable {
        let ref: NLEReference
        let changed: timespec
    }
    private let documents = Mutex<[URL: SelectedReference]>([:])
    private let receipts: URL
    private let active: @Sendable () -> [URL]

    init(directory: URL, preferences: Bool = false, active: @escaping @Sendable () -> [URL]) {
        self.directory = directory
        self.preferences = preferences
        receipts = directory.appendingPathComponent("NLE Projects/References", isDirectory: true)
        sceneFile = SceneCollection.location(in: directory)
        self.active = active
    }

    func setOpen(_ project: NLEProject, owner: UUID) {
        let name = project.sequences.first?.name ?? "Untitled"
        let entry = Owner(name: "open project “\(name)”", paths: NLEReference.paths(project))
        owners.withLock { $0[owner] = entry }
    }

    func setCollection(name: String, urls: [URL], owner: UUID) {
        let entry = Owner(name: "collection “\(name)”", paths: Set(urls.map(NLEReference.key)))
        owners.withLock { $0[owner] = entry }
    }

    func close(owner: UUID) {
        owners.withLock { _ = $0.removeValue(forKey: owner) }
    }

    private func references(for key: String) throws -> [NLEReference] {
        let missing = Warning(affected: [], unchecked: true)
        guard !NLEReference.failed.withLock({ failed in
            failed.contains { $0.deletingLastPathComponent().path == receipts.path }
        }) else { throw missing }
        var folder = stat()
        guard lstat(receipts.path, &folder) == 0 else {
            if errno == ENOENT { return [] }
            throw missing
        }
        guard folder.st_mode & S_IFMT == S_IFDIR, folder.st_uid == geteuid(), folder.st_mode & 0o077 == 0
        else { throw missing }
        let stamp = [Int64(bitPattern: folder.st_ino), folder.st_size, Int64(folder.st_mtimespec.tv_sec),
                     Int64(folder.st_mtimespec.tv_nsec), NLEReference.generation.withLock { $0 }]
        return try cache.withLock { index in
            if index.stamp != stamp {
                var next = Index(stamp: stamp)
                let urls = try FileManager.default.contentsOfDirectory(at: receipts,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
                for url in urls where url.pathExtension == "json" {
                    try Task.checkCancellation()
                    guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          info.isRegularFile == true, info.isSymbolicLink == false,
                          let data = try? Data(contentsOf: url),
                          let record = try? JSONDecoder().decode(NLEReference.self, from: data) else {
                        next.incomplete = true
                        break
                    }
                    for path in record.paths { next.records[path, default: []].append(record) }
                }
                index = next
            }
            guard !index.incomplete else { throw missing }
            return index.records[key] ?? []
        }
    }

    private func queued(in profile: URL) throws -> Set<URL> {
        let url = NLEExportQueue.journalURL(profile)
        return try journals.withLock { cache in
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno == ENOENT { cache[url] = nil; return [] }
                throw NLEExportQueue.Failure.journal
            }
            let stamp = try NLERevisionFile.Stamp(info)
            if let cached = cache[url], cached.0 == stamp { return cached.1 }
            let current = try NLEExportQueue.protectedSources(url)
            cache[url] = current
            return current.1
        }
    }

    private func earlierProfiles() -> [URL] {
        let parent = directory.deletingLastPathComponent()
        let names = ["5.0", "5.1", "6.0", "6.1", "6.2", "7.0", "7.1", "8.0", "8.1"].map { "VideoNest System \($0) Development" }
        // Build 63 used an unnumbered profile. Limit read-only checks to
        // known profiles, never discover arbitrary directories by prefix.
        let studio = "VideoNest 9.0 Development"
        let current = directory.lastPathComponent
        let ten = ["VideoNest 10.0 Development 77", "VideoNest 10.1 Development 78", "VideoNest 10.2 Development 79", "VideoNest 10.2 Development 80", "VideoNest 10.2 Development 81", "VideoNest 10.2 Development 82", "VideoNest 10.2 Development 83", "VideoNest 10.2 Development 84", "VideoNest 10.2 Development 85", "VideoNest 10.2 Development 86"]
        var priorTests = [String]()
        if current == "VideoNest System 3" || ten.contains(current) {
            priorTests = [studio] + (64...76).map { studio + " " + String($0) }
            priorTests += ten.prefix { $0 != current }
        }
        return (names + ["VideoNest System 3"] + priorTests).filter { $0 != directory.lastPathComponent }
            .map { parent.appendingPathComponent($0, isDirectory: true) }
    }

    // A profile name on the allowlist must not redirect a read into an
    // unrelated folder. Missing components are normal on a fresh machine.
    private func localProfile(_ profile: URL) throws -> Bool {
        for folder in [profile, profile.appendingPathComponent("NLE Projects"),
                       profile.appendingPathComponent("Export Queue")] {
            var info = stat()
            guard lstat(folder.path, &info) == 0 else {
                if errno == ENOENT {
                    if folder == profile { return false }
                    continue
                }
                throw Warning(affected: [], unchecked: true)
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
                throw Warning(affected: [], unchecked: true)
            }
        }
        return true
    }

    // Only check for the existence of an index or queue. Do not enumerate
    // documents, read media or start a queue while opening the player.
    var needsProtectionChoice: Bool {
        guard preferences, ["VideoNest System 3", "VideoNest 10.1 Development 78", "VideoNest 10.2 Development 79", "VideoNest 10.2 Development 80", "VideoNest 10.2 Development 81", "VideoNest 10.2 Development 82", "VideoNest 10.2 Development 83", "VideoNest 10.2 Development 84", "VideoNest 10.2 Development 85", "VideoNest 10.2 Development 86"].contains(directory.lastPathComponent),
              UserDefaults.standard.object(forKey: Self.legacyKey) == nil else { return false }
        return earlierProfiles().contains { profile in
            guard (try? localProfile(profile)) == true else { return false }
            return [profile.appendingPathComponent("NLE Projects/References", isDirectory: true),
             NLEExportQueue.journalURL(profile)].contains { location in
                var info = stat()
                return lstat(location.path, &info) == 0 || errno != ENOENT
            }
        }
    }

    private func inspectReference(_ file: URL) throws -> NLEReference {
        let (bytes, stamp) = try NLERevisionFile(file).read()
        let paths: Set<String>
        if bytes.starts(with: Data("VNEDIT ".utf8)) {
            paths = try NLEDocumentStore(directory: directory)
                .inspect(file, bytes: bytes, stamp: stamp).protectedPaths
        } else if bytes.starts(with: Data("VNPORT ".utf8)) {
            paths = try NLEPortable.protectedPaths(file, data: bytes)
        } else {
            let quick = try EditProject.decodeOffline(bytes)
            paths = Set(quick.timeline.clips.map { NLEReference.key($0.url) })
        }
        return NLEReference(url: file, draft: false, stamp: stamp, paths: paths)
    }

    /// Scan only explicitly selected folders, one level. Never register or
    /// migrate a project as a side effect of inspecting its references.
    private func additionalProjects(_ key: String) throws -> [NLEReference] {
        guard preferences, let folders = UserDefaults.standard.stringArray(forKey: Self.foldersKey),
              !folders.isEmpty else { return [] }
        return try documents.withLock { cache in
            var next = [URL: SelectedReference]()
            for path in folders {
                try Task.checkCancellation()
                let url = URL(fileURLWithPath: path, isDirectory: true)
                var statbuf = stat()
                guard lstat(path, &statbuf) == 0, statbuf.st_mode & S_IFMT == S_IFDIR,
                      let files = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: []) else {
                    throw Warning(affected: [], unchecked: true,
                                  reason: "Could not read the protected folder “\(url.lastPathComponent)”.")
                }
                for file in files where file.pathExtension.lowercased() == NLEDocument.ext {
                    try Task.checkCancellation()
                    var info = stat()
                    do {
                        guard lstat(file.path, &info) == 0 else { throw NLEDocument.Failure.invalid }
                        if let entry = cache[file], entry.changed.tv_sec == info.st_ctimespec.tv_sec,
                           entry.changed.tv_nsec == info.st_ctimespec.tv_nsec,
                           try NLERevisionFile.Stamp(info) == entry.ref.stamp {
                            next[file] = entry
                        } else {
                            let ref = try inspectReference(file)
                            guard ref.unchanged else { throw NLEDocument.Failure.conflict }
                            next[file] = SelectedReference(ref: ref, changed: info.st_ctimespec)
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        throw Warning(affected: [], unchecked: true,
                                      reason: "Could not verify project “\(file.lastPathComponent)”.")
                    }
                }
            }
            cache = next
            return next.values.compactMap { $0.ref.paths.contains(key) ? $0.ref : nil }
        }
    }

    func check(_ url: URL) throws {
        try Task.checkCancellation()
        // After a relaunch, a saved shelf is protected even before its UI opens.
        // No media probe, directory enumeration or scene load during playback.
        try sceneStamp.withLock { cached in
            var info = stat()
            guard lstat(sceneFile.path, &info) == 0 else {
                if errno == ENOENT { return }
                throw Warning(affected: [], unchecked: true)
            }
            let stamp = try NLERevisionFile.Stamp(info)
            guard cached != stamp else { return }
            guard let shelf = try? SceneCollection.read(sceneFile) else {
                throw Warning(affected: [], unchecked: true)
            }
            setCollection(name: shelf.name, urls: shelf.scenes.map(\.url), owner: shelf.id)
            cached = stamp
        }
        let key = NLEReference.key(url)
        var affected = owners.withLock { owners in
            owners.values.compactMap { $0.paths.contains(key) ? $0.name : nil }
        }
        var unchecked = false
        var records = try references(for: key)
        var inputs = Set(active())
        do {
            inputs.formUnion(try queued(in: directory))
            let includeEarlier = preferences && UserDefaults.standard.bool(forKey: Self.legacyKey)
            for profile in includeEarlier ? earlierProfiles() : [] {
                guard try localProfile(profile) else { continue }
                let reader = profiles.withLock { cache in
                    if let reader = cache[profile] { return reader }
                    let reader = SequenceDependencies(directory: profile, active: { [] })
                    cache[profile] = reader
                    return reader
                }
                records.append(contentsOf: try reader.references(for: key))
                inputs.formUnion(try queued(in: profile))
            }
            records.append(contentsOf: try additionalProjects(key))
        } catch is CancellationError { throw CancellationError() }
        catch let warning as Warning { throw warning }
        catch { throw Warning(affected: [], unchecked: true, reason: "Could not verify a project index or export queue.") }
        for document in records {
            if !document.unchanged { unchecked = true }
            let name = document.url.deletingPathExtension().lastPathComponent
            affected.append((document.draft ? "recovery draft " : "project ") + "“\(name)”")
        }
        // An active export can address the same inode through a differently
        // cased path or a symlinked parent. Only stat current job inputs.
        if !inputs.isEmpty {
            let identity = NLEImport.identity(url)
            if inputs.contains(where: { input in
                if NLEReference.key(input) == key { return true }
                guard let identity, let other = NLEImport.identity(input) else { return false }
                return identity.prefix(2) == other.prefix(2)
            }) { affected.append("an active export") }
        }
        try Task.checkCancellation()
        if !affected.isEmpty { throw Warning(affected: Set(affected).sorted(), unchecked: unchecked) }
    }
}
