// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import Synchronization

/// Bound to the exact file that was opened. A path or project ID alone is
/// never sufficient authority to replace an existing document.
struct NLERevision: Equatable, Sendable {
    let id: UUID
    let url: URL
    let projectID: UUID
    let isDraft: Bool
    let previousID: UUID?
    let stamp: NLERevisionFile.Stamp
    let checksum: Data
    // Session metadata only. Older files remain available for rollback.
    var requiresNewFile = false
    var supportsMultiStageRamp = false
    var supportsCreative = false
    var studioFormat = false
    var v10 = false
    var v101 = false
    var v102 = false
}

extension NLEProject {
    var needsV102: Bool {
        for sequence in sequences {
            if sequence.cameraAngles?.contains(where: { $0.lane != nil || $0.correction != nil }) == true { return true }
            for track in sequence.tracks {
                if track.clips.contains(where: { $0.masks?.contains { $0.usesObject79 } == true }) { return true }
            }
        }
        return false
    }

    var needsStudioFormat: Bool { sequences.contains(where: \.usesStudioAudio) }
}

struct NLEDocument: Sendable {
    static let v102Header = Data("VNEDIT 10\n".utf8)
    static let v101Header = Data("VNEDIT 9\n".utf8)
    static let v10Header = Data("VNEDIT 8\n".utf8)
    static let studioHeader = Data("VNEDIT 7\n".utf8)
    static let ext = "vnedit"
    // 8.0 adds effect kinds and edit metadata that older readers cannot
    // reproduce. Keep v2/v3 readable, but never upgrade a file in place.
    static let version = 4
    static let payloadLimit = 64 * 1024 * 1024
    static let clipLimit = 10_000
    static let markLimit = 10_000
    let project: NLEProject
    let previous: NLEProject?
    let revision: NLERevision
    var backupWarning: String? = nil

    var protectedPaths: Set<String> {
        NLEReference.paths(project).union(previous.map(NLEReference.paths) ?? [])
    }

    enum Failure: LocalizedError {
        case invalid, version, capacity, conflict, write, privateFolder, interrupted
        var errorDescription: String? {
            switch self {
            case .invalid: "This VideoNest project is damaged or incomplete."
            case .version: "This project uses a different document version."
            case .capacity: "A revision can hold up to 10,000 clips, 10,000 marks and 64 MiB of project data."
            case .conflict: "The document changed or the destination is occupied. Reload it or save a separate copy."
            case .write: "Could not save this project. Check the destination and available space."
            case .privateFolder: "The local project recovery folder is unavailable."
            case .interrupted: "Another change interrupted publication. Check the document and its adjacent recovery file."
            }
        }
    }

    // Each revision is a complete JSON snapshot. The binary framing makes the
    // size test explicit and avoids base64 expansion of long PTS indexes.
    struct Snapshot: Codable {
        let id: UUID
        let project: NLEProject
    }
    static let header = Data("VNEDIT \(version)\n".utf8)
    // Keep v4 for ordinary edits and linear ramps. v5 gives earlier readers
    // an explicit version error instead of a misleading corruption warning.
    static let rampHeader = Data("VNEDIT 5\n".utf8)
    static let creativeHeader = Data("VNEDIT 6\n".utf8)
    static let maxBytes = v102Header.count + 8 + 32 + 2 * payloadLimit

    static func validate(_ project: NLEProject) throws {
        var clips = 0, marks = 0
        for sequence in project.sequences {
            marks += sequence.marks.count
            for track in sequence.tracks { clips += track.clips.count }
        }
        guard clips <= clipLimit, marks <= markLimit else { throw Failure.capacity }
        for source in project.sources {
            let url = source.url
            guard url.baseURL == nil, url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0),
                  !url.hasDirectoryPath, url.query == nil, url.fragment == nil,
                  url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw Failure.invalid }
        }
        try project.validate()
    }

    static func encode(_ snapshot: Snapshot, previous: Data?, keepRampHeader: Bool = false, keepCreativeHeader: Bool = false, keepStudioHeader: Bool = false, keepV10: Bool = false, keepV101: Bool = false, keepV102: Bool = false) throws -> Data {
        try validate(snapshot.project)
        let payload = try JSONEncoder().encode(snapshot)
        guard payload.count <= payloadLimit, (previous?.count ?? 0) <= payloadLimit else { throw Failure.capacity }
        // The previous revision can still contain a curve after a reset.
        var data = keepV102 || snapshot.project.needsV102 ? v102Header :
            keepV101 || snapshot.project.needsV101 ? v101Header :
            keepV10 || snapshot.project.needsV10 ? v10Header :
            keepStudioHeader || snapshot.project.needsStudioFormat ? studioHeader :
            keepCreativeHeader || snapshot.project.needsCreativeFormat ? creativeHeader :
            (keepRampHeader || snapshot.project.hasMultiStageRamp ? rampHeader : header)
        withUnsafeBytes(of: UInt64(payload.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(payload)
        if let previous { data.append(previous) }
        data.append(contentsOf: SHA256.hash(data: data))
        return data
    }

    static func unpack(_ data: Data) throws -> (current: Data, previous: Data?) {
        // Earlier editors must reject revisions containing new edit metadata.
        guard data.starts(with: v102Header) || data.starts(with: v101Header) || data.starts(with: v10Header) || data.starts(with: studioHeader) || data.starts(with: creativeHeader) || data.starts(with: header) || data.starts(with: rampHeader) || data.starts(with: Data("VNEDIT 3\n".utf8)) ||
              data.starts(with: Data("VNEDIT 2\n".utf8)) else { throw Failure.version }
        let headerSize = data.starts(with: v102Header) ? v102Header.count : header.count
        let start = headerSize + 8
        let end = data.count - 32
        guard end > start, data.count <= maxBytes,
              data.suffix(32).elementsEqual(SHA256.hash(data: data.prefix(end))) else { throw Failure.invalid }
        let length = data.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: headerSize, as: UInt64.self)) }
        guard length > 0, length <= payloadLimit, length <= end - start else { throw Failure.invalid }
        let boundary = start + Int(length)
        guard end - boundary <= payloadLimit else { throw Failure.capacity }
        return (data.subdata(in: start..<boundary), boundary == end ? nil : data.subdata(in: boundary..<end))
    }

    static func decode(_ data: Data) throws -> Snapshot {
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { throw Failure.invalid }
        try validate(snapshot.project)
        return snapshot
    }
}

/// Synchronous file operations. Call from a serial editing worker, not a UI callback.
struct NLEDocumentStore: Sendable {
    private let root: URL
    var recovery: URL { root.appendingPathComponent("Drafts", isDirectory: true) }
    private var recentIndex: URL { root.appendingPathComponent("Recent.json") }

    init(directory: URL) {
        root = directory.appendingPathComponent("NLE Projects", isDirectory: true)
    }

    #if SWIFT_PACKAGE
    @MainActor init() { self.init(directory: ReviewStore.storageDirectory) }
    #endif

    private func prepare(_ folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(folder.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { throw NLEDocument.Failure.privateFolder }
    }

    private func inRecovery(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == recovery.standardizedFileURL.path
    }

    func open(_ url: URL, remember: Bool = false) throws -> NLEDocument {
        let document = try inspect(url)
        register(document)
        if remember && !document.revision.isDraft { try? record(url) }
        return document
    }

    /// Reading a poster or sequence metadata on Home must never change the
    /// order of recents or register a document as opened for editing.
    func inspect(_ url: URL) throws -> NLEDocument {
        let file = try NLERevisionFile(url)
        let (bytes, stamp) = try file.read()
        return try inspect(url, bytes: bytes, stamp: stamp)
    }

    func inspect(_ url: URL, bytes: Data, stamp: NLERevisionFile.Stamp) throws -> NLEDocument {
        let payload = try NLEDocument.unpack(bytes)
        let current = try NLEDocument.decode(payload.current)
        let previous = try payload.previous.map(NLEDocument.decode)
        if let previous {
            guard current.project.id == previous.project.id, current.id != previous.id else {
                throw NLEDocument.Failure.invalid
            }
        }
        let v102 = bytes.starts(with: NLEDocument.v102Header)
        if !v102 && (current.project.needsV102 || previous?.project.needsV102 == true) { throw NLEDocument.Failure.version }
        let v101 = v102 || bytes.starts(with: NLEDocument.v101Header)
        if !v101 && (current.project.needsV101 || previous?.project.needsV101 == true) { throw NLEDocument.Failure.version }
        let v10 = v101 || bytes.starts(with: NLEDocument.v10Header)
        if !v10 && (current.project.needsV10 || previous?.project.needsV10 == true) { throw NLEDocument.Failure.version }
        let studio = v10 || bytes.starts(with: NLEDocument.studioHeader)
        if !studio && (current.project.needsStudioFormat || previous?.project.needsStudioFormat == true) {
            throw NLEDocument.Failure.version
        }
        let creative = studio || bytes.starts(with: NLEDocument.creativeHeader)
        let multi = creative || bytes.starts(with: NLEDocument.rampHeader)
        if !creative && (current.project.needsCreativeFormat || previous?.project.needsCreativeFormat == true) {
            throw NLEDocument.Failure.version
        }
        let token = NLERevision(id: current.id, url: url, projectID: current.project.id,
                                isDraft: inRecovery(url), previousID: previous?.id,
                                stamp: stamp, checksum: Data(SHA256.hash(data: bytes)),
                                requiresNewFile: !multi && !bytes.starts(with: NLEDocument.header),
                                supportsMultiStageRamp: multi, supportsCreative: creative, studioFormat: studio, v10: v10, v101: v101, v102: v102)
        return NLEDocument(project: current.project, previous: previous?.project, revision: token)
    }

    @discardableResult
    func save(_ project: NLEProject, to url: URL, replacing prior: NLERevision? = nil) throws -> NLEDocument {
        guard !inRecovery(url), prior?.isDraft != true else { throw NLEDocument.Failure.conflict }
        let document = try publish(project, to: url, prior: prior, draft: false)
        // A recent-list failure must not make a committed save look retryable.
        try? record(url)
        return backedUp(document)
    }

    private var backups: URL { root.appendingPathComponent("Backups", isDirectory: true) }

    func backupURL(for source: URL) -> URL {
        let hash = SHA256.hash(data: Data(NLEReference.key(source).utf8))
        let name = hash.map { String(format: "%02x", $0) }.joined()
        return backups.appendingPathComponent(name + "." + NLEDocument.ext)
    }

    func automaticBackup(for source: URL) throws -> NLEDocument? {
        let url = backupURL(for: source)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try prepare(root)
        try prepare(backups)
        return try inspect(url)
    }

    // One rolling local snapshot per destination, independent of unsaved drafts.
    // The primary save has already committed. A backup failure must not retry it.
    func backedUp(_ file: NLEDocument) -> NLEDocument {
        let source = file.revision.url
        guard file.project.automaticBackup == true, !file.revision.isDraft,
              source.deletingLastPathComponent().standardizedFileURL.path != backups.standardizedFileURL.path
        else { return file }
        do {
            try prepare(root)
            try prepare(backups)
            let url = backupURL(for: source)
            let prior = try automaticBackup(for: source)?.revision
            guard prior == nil || prior?.projectID == file.project.id else { throw NLEDocument.Failure.conflict }
            let bytes = try NLERevisionFile(source).verified(file.revision)
            if prior?.checksum == file.revision.checksum {
                var result = file
                result.backupWarning = nil
                return result
            }
            let stamp = try NLERevisionFile(url, writing: true).publish(bytes, replacing: prior)
            let token = NLERevision(id: file.revision.id, url: url, projectID: file.project.id,
                                    isDraft: false, previousID: file.revision.previousID, stamp: stamp,
                                    checksum: file.revision.checksum, supportsMultiStageRamp: file.revision.supportsMultiStageRamp,
                                    supportsCreative: file.revision.supportsCreative, studioFormat: file.revision.studioFormat, v10: file.revision.v10, v101: file.revision.v101, v102: file.revision.v102)
            register(NLEDocument(project: file.project, previous: file.previous, revision: token))
            var result = file
            result.backupWarning = nil
            return result
        } catch {
            var result = file
            result.backupWarning = "Project saved. Backup failed. \(error.localizedDescription)"
            return result
        }
    }

    @discardableResult
    func saveDraft(_ project: NLEProject, replacing prior: NLERevision? = nil) throws -> NLEDocument {
        try prepare(root)
        try prepare(recovery)
        if let prior {
            guard prior.isDraft, inRecovery(prior.url) else { throw NLEDocument.Failure.conflict }
        }
        let url = prior?.url ?? recovery.appendingPathComponent("Draft-\(UUID()).\(NLEDocument.ext)")
        return try publish(project, to: url, prior: prior, draft: true)
    }

    func clearDraft(_ revision: NLERevision) throws {
        guard revision.isDraft, inRecovery(revision.url) else { throw NLEDocument.Failure.conflict }
        try prepare(root)
        try prepare(recovery)
        let file = try NLERevisionFile(revision.url, writing: true)
        try file.retire(revision)
        updateIndex(for: revision.url, document: nil)
    }

    func drafts() throws -> [URL] { try recoveryFiles(in: recovery) }
    func backupFiles() throws -> [URL] { try recoveryFiles(in: backups) }

    private func recoveryFiles(in recovery: URL) throws -> [URL] {
        try prepare(root)
        try prepare(recovery)
        let files = try FileManager.default.contentsOfDirectory(at: recovery,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
        return files.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == NLEDocument.ext,
                  let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false else { return nil }
            return (url, info.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func recent() throws -> [URL] {
        try prepare(root)
        return try readIndex()
    }

    private func readIndex() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: recentIndex.path) else { return [] }
        let data = try NLERevisionFile(recentIndex, index: true).read(limit: 512 * 1024).0
        let urls = try JSONDecoder().decode([URL].self, from: data)
        return urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == NLEDocument.ext }
    }

    func removeRecent(_ url: URL) throws {
        try record(url, removing: true)
    }

    func clearRecent() throws {
        try record(nil)
    }

    private func record(_ url: URL?, removing: Bool = false) throws {
        try prepare(root)
        let index = try NLERevisionFile(recentIndex, writing: true, index: true)
        try withExtendedLifetime(index) {
            var entries = [URL]()
            if let url {
                entries = try readIndex().filter { $0 != url }
                if !removing { entries.insert(url, at: 0) }
            }
            try JSONEncoder().encode(Array(entries.prefix(20))).write(to: recentIndex, options: .atomic)
        }
    }

    private func publish(_ project: NLEProject, to url: URL, prior: NLERevision?, draft: Bool) throws -> NLEDocument {
        guard prior.map({ !$0.requiresNewFile && $0.url == url && $0.projectID == project.id }) ?? true else { throw NLEDocument.Failure.conflict }
        let file = try NLERevisionFile(url, writing: true)
        let previous = try prior.map { try NLEDocument.unpack(file.verified($0)).current }
        let snapshot = NLEDocument.Snapshot(id: UUID(), project: project)
        let multi = prior?.supportsMultiStageRamp == true
        if !draft, prior != nil, !multi, project.hasMultiStageRamp { throw NLEDocument.Failure.version }
        let creative = prior?.supportsCreative == true
        if !draft, prior != nil, !creative, project.needsCreativeFormat { throw NLEDocument.Failure.version }
        let studio = prior?.studioFormat == true
        if !draft, prior != nil, !studio, project.needsStudioFormat { throw NLEDocument.Failure.version }
        let v102 = prior?.v102 == true
        if !draft, prior != nil, !v102, project.needsV102 { throw NLEDocument.Failure.version }
        let v101 = prior?.v101 == true
        if !draft, prior != nil, !v101, project.needsV101 { throw NLEDocument.Failure.version }
        let v10 = prior?.v10 == true
        if !draft, prior != nil, !v10, project.needsV10 { throw NLEDocument.Failure.version }
        let data = try NLEDocument.encode(snapshot, previous: previous, keepRampHeader: multi, keepCreativeHeader: creative, keepStudioHeader: studio, keepV10: v10, keepV101: v101, keepV102: v102)
        let saved102 = data.starts(with: NLEDocument.v102Header)
        let saved101 = saved102 || data.starts(with: NLEDocument.v101Header)
        let saved10 = saved101 || data.starts(with: NLEDocument.v10Header)
        let savedStudio = saved10 || data.starts(with: NLEDocument.studioHeader)
        let last = try previous.map(NLEDocument.decode)?.project
        let stamp = try file.publish(data, replacing: prior)
        let token = NLERevision(id: snapshot.id, url: url, projectID: project.id, isDraft: draft,
                                previousID: prior?.id, stamp: stamp, checksum: Data(SHA256.hash(data: data)),
                                supportsMultiStageRamp: savedStudio || data.starts(with: NLEDocument.rampHeader) || data.starts(with: NLEDocument.creativeHeader),
                                supportsCreative: savedStudio || data.starts(with: NLEDocument.creativeHeader), studioFormat: savedStudio, v10: saved10, v101: saved101, v102: saved102)
        let document = NLEDocument(project: project, previous: last, revision: token)
        register(document)
        return document
    }

    private func register(_ document: NLEDocument) {
        updateIndex(for: document.revision.url, document: document)
    }

    // Never present a completed project save as failed if only its auxiliary
    // receipt failed. Mark the index incomplete for subsequent file actions.
    private func updateIndex(for url: URL, document: NLEDocument?) {
        // APFS can coalesce directory timestamps for rapid saves and removals.
        defer { NLEReference.generation.withLock { $0 &+= 1 } }
        let directory = root.appendingPathComponent("References", isDirectory: true)
        let key = SHA256.hash(data: Data(NLEReference.key(url).utf8)).map { String(format: "%02x", $0) }.joined()
        let receipt = directory.appendingPathComponent(key + ".json")
        do {
            try prepare(root)
            try prepare(directory)
            if let document {
                let revision = document.revision
                let paths = document.protectedPaths
                let record = NLEReference(url: revision.url, draft: revision.isDraft, stamp: revision.stamp, paths: paths)
                try JSONEncoder().encode(record).write(to: receipt, options: .atomic)
            } else if FileManager.default.fileExists(atPath: receipt.path) {
                try FileManager.default.removeItem(at: receipt)
            }
            NLEReference.failed.withLock { _ = $0.remove(receipt) }
        } catch {
            NLEReference.failed.withLock { _ = $0.insert(receipt) }
        }
    }
}

/// One private receipt per document, independent of the recent-project limit.
/// Store paths only, never the PTS arrays, thumbnails or media.
struct NLEReference: Codable, Sendable {
    static let failed = Mutex<Set<URL>>([])
    static let generation = Mutex<Int64>(0)
    let url: URL
    let draft: Bool
    let stamp: NLERevisionFile.Stamp
    let paths: Set<String>

    // Keep an identical key when offline or after deleting a draft.
    // standardizedFileURL may shorten /private/tmp only if the file exists.
    static func key(_ url: URL) -> String {
        let path = url.standardized.path
        if path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    static func paths(_ project: NLEProject) -> Set<String> {
        var result = Set<String>()
        for source in project.sources {
            result.insert(key(source.url))
            for variant in source.variants { result.insert(key(variant.url)) }
        }
        return result
    }

    var unchanged: Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (try? NLERevisionFile.Stamp(info)) == stamp
    }
}

extension NLEDocumentStore {
    private func versionFolder(_ id: UUID) throws -> URL {
        let base = root.appending(path: "Versions", directoryHint: .isDirectory)
        let folder = base.appending(path: id.uuidString, directoryHint: .isDirectory)
        for directory in [root, base, folder] { try prepare(directory) }
        return folder
    }

    func saveVersion(_ project: NLEProject, name: String) throws -> URL {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 120,
              title.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.init(charactersIn: "/:"))) == nil
        else { throw CocoaError(.fileWriteInvalidFileName) }
        let url = try versionFolder(project.id).appending(path: UUID().uuidString + "-" + title + ".vnedit")
        _ = try publish(project, to: url, prior: nil, draft: false)
        return url
    }

    func versions(for id: UUID) throws -> [URL] {
        let urls = try FileManager.default.contentsOfDirectory(at: versionFolder(id),
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
        return urls.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == NLEDocument.ext,
                  UUID(uuidString: String(url.lastPathComponent.prefix(36))) != nil,
                  let info = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
            return (url, info.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    func duplicate(_ project: NLEProject, to destination: URL) throws -> NLEDocument {
        var copy = project
        copy.id = UUID()
        return try save(copy, to: destination)
    }
}
