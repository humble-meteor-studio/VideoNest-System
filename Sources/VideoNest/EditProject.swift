// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

/// A project references originals only. Never persist staging paths, thumbnails
/// or decoded samples, and never write to a URL supplied inside a document.
struct EditProject: Codable, Sendable {
    static let clipLimit = 1000
    static let tooManyClips = ClipExport.Failure("This would create over 1,000 clips. Use fewer ranges or clips.")
    static let ext = "vnedit"
    static let limit = 4 * 1024 * 1024
    static let invalid = ClipExport.Failure("This edit project is incomplete, too large or uses an unsupported version.")
    let version: Int
    let timeline: EditTimeline
    let expanded: Bool
    let zoom: Double

    init(timeline: EditTimeline, expanded: Bool, zoom: Double) {
        self.version = 1
        self.timeline = timeline
        self.expanded = expanded
        self.zoom = zoom
    }

    private func validateStructure() throws {
        let t = timeline
        let box = t.settings.crop
        guard version == 1, (1...8).contains(zoom), (1...Self.clipLimit).contains(t.clips.count),
              (0...3).contains(t.settings.quarterTurns), (t.settings.audioIndex ?? 0) >= 0,
              !t.settings.audioOnly || t.settings.audioIndex != nil,
              box.width > 0, box.height > 0, ClipExport.Settings().crop.contains(box),
              t.duration.isFinite, t.duration <= 31_536_000,
              t.start >= 0, t.end <= t.duration, t.start < t.end,
              (0...t.duration).contains(t.time), t.ranges.count <= 100,
              Set(t.ranges.map(\.id)).count == t.ranges.count,
              t.ranges.allSatisfy({ $0.start >= 0 && $0.end <= t.duration && $0.start < $0.end })
        else { throw Self.invalid }
        var seen = [URL: CacheStamp]()
        for clip in t.clips {
            let url = clip.url
            guard url.baseURL == nil, url.path.hasPrefix("/"), url.query == nil, url.fragment == nil,
                  EditMedia.supportsReference(url), clip.startSeconds >= 0, clip.endSeconds > clip.startSeconds,
                  clip.endSeconds < 100_000_000 else { throw Self.invalid }
            if let prior = seen[url], prior != clip.stamp { throw Self.invalid }
            seen[url] = clip.stamp
        }
    }

    /// Only call this after validating the structure. A missing original does
    /// not invalidate decisions, but must never become an export source.
    @concurrent func unavailableSources() async -> [URL] {
        var seen = Set<URL>()
        return timeline.clips.compactMap { clip in
            guard seen.insert(clip.url).inserted else { return nil }
            var st = stat()
            guard lstat(clip.url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  CacheStamp(st) == clip.stamp else { return clip.url }
            return nil
        }
    }

    private func checkSources() async throws {
        if let url = await unavailableSources().first {
            throw ClipExport.Failure("An original is missing or changed. Restore \(url.lastPathComponent) to its original location.")
        }
    }

    @discardableResult @concurrent func save(to url: URL) async throws -> EditDraft.Revision {
        try validateStructure()
        try await checkSources()
        return try publish(to: url)
    }

    /// An offline copy must keep the original stamps, even if a different
    /// file now occupies one of the recorded paths. No relinking on save.
    @discardableResult @concurrent func saveOfflineCopy(to url: URL) async throws -> EditDraft.Revision {
        try validateStructure()
        return try publish(to: url)
    }

    /// The recovery file contains references and edit decisions only.
    /// No source lookup or media decoding should be needed here.
    @concurrent func saveDraft() async throws -> EditDraft.Revision {
        try validateStructure()
        let time = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let name = "Draft \(time) \(UUID().uuidString.prefix(8)).\(Self.ext)"
        let url = try EditDraft.directory().appendingPathComponent(name)
        return try publish(to: url)
    }

    private func publish(to url: URL) throws -> EditDraft.Revision {
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= Self.limit else { throw Self.invalid }
        let output = try MovieDestination(url, extension: Self.ext)
        try bytes.write(to: output.temporary, options: .withoutOverwriting)
        guard chmod(output.temporary.path, 0o600) == 0 else { throw MovieDestination.Failure.save }
        let handle = try FileHandle(forWritingTo: output.temporary)
        try handle.synchronize()
        try handle.close()
        try output.seal()
        let expected = try MediaIdentity(output.temporary)
        try output.publish()
        let identity = try MediaSelection(url)
        guard identity.file == expected else { throw MovieDestination.Failure.changed }
        return EditDraft.Revision(url: url, identity: identity)
    }

    @concurrent static func read(_ url: URL) async throws -> Self {
        let project = try await readOffline(url)
        try await project.checkSources()
        return project
    }

    @concurrent static func readOffline(_ url: URL) async throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == ext, !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw invalid }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let data = try file.read(upToCount: limit + 1), data.count == info.st_size else { throw invalid }
        return try decodeOffline(data)
    }

    static func decodeOffline(_ data: Data) throws -> Self {
        guard data.count <= limit,
              let project = try? JSONDecoder().decode(Self.self, from: data) else { throw invalid }
        try project.validateStructure()
        return project
    }
}
