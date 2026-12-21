// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Darwin
import Foundation

enum ReviewCleanup {
    struct Problem: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct Protection: Sendable {
        var folders = [String]()
        var keepers = Set<URL>()

        @MainActor static func current(_ playback: Playback) -> Self {
            let duplicates = playback.duplicates
            return Self(folders: duplicates.decisions.protected, keepers: Set(duplicates.choices.values.flatMap(\.keep)))
        }

        func contains(_ url: URL) -> Bool {
            let folder = DuplicateFact.canonical(url.deletingLastPathComponent())
            return keepers.contains(url) || folders.contains { folder == $0 || folder.hasPrefix($0 == "/" ? "/" : $0 + "/") }
        }
    }

    struct File: Sendable {
        let url: URL
        let selection: MediaSelection
        let stamp: DuplicateFile

        init(_ url: URL) throws {
            let selection = try MediaSelection(url)
            guard let stamp = DuplicateFile(url), stamp.parent != nil, !stamp.linked,
                  url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path,
                  FileManager.default.isWritableFile(atPath: url.path),
                  FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) else {
                throw Problem("Linked, empty, protected or unavailable file.")
            }
            self.url = url
            self.selection = selection
            self.stamp = stamp
        }

        func verify() throws {
            guard stamp.unchanged, try File(url).selection == selection else { throw MediaMove.MoveError.changed }
        }
    }

    /// Index each directory once for preview. Before a move always rebuild
    /// from live directory contents, including previously absent sidecars.
    struct Tracks: Sendable {
        private var byName = [String: [URL]]()
        private let foldCase: Bool

        init(_ directory: URL) throws {
            try self.init(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: []), foldCase: false)
        }

        init(_ files: [URL], foldCase: Bool) {
            self.foldCase = foldCase
            for url in files {
                guard SubtitleTrack.playbackFormats.contains(url.pathExtension.lowercased()) else { continue }
                for stem in SubtitleTrack.ownerStems(of: url) {
                    byName[foldCase ? stem.lowercased() : stem, default: []].append(url)
                }
            }
        }

        func tracks(_ video: URL) -> [URL] {
            let stem = video.deletingPathExtension().lastPathComponent
            return byName[foldCase ? stem.lowercased() : stem, default: []]
                .sorted { $0.path < $1.path }
        }
    }

    /// One listing per destination in a preview. Rebuild at transfer time.
    struct Destination: Sendable {
        let owners: SubtitleOwners
        let tracks: Tracks

        init(_ folder: URL) throws {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [])
            owners = SubtitleOwners(files, protectAudio: true)
            // A case variant can also change automatic selection for an existing movie.
            tracks = Tracks(files, foldCase: true)
        }

        func archiveConflict(video: URL, subtitles: [URL]) -> String? {
            if let issue = owners.archiveConflict(video: video, subtitles: subtitles) { return issue }
            guard let track = tracks.tracks(video).first else { return nil }
            let other = owners.otherOwner(of: track, besides: video)
            let detail = other.map { " It also matches \($0.lastPathComponent)." } ?? ""
            return "Archive paused. \(video.lastPathComponent) matches an existing subtitle at \(track.path).\(detail) Resolve the conflict in Finder and refresh."
        }
    }

    struct Candidate: Identifiable, Sendable {
        let video: File
        let identity: String
        let folder: URL
        let existing: MediaIdentity?
        let subtitles: [File]
        let included: [URL]
        let archiveIssue: String?
        var id: URL { video.url }

        init(_ url: URL, identity: String, archiveName: String, includeSRT: Bool,
             protection: Protection, tracks: Tracks? = nil,
             destination: (URL, MediaIdentity) throws -> Destination = { folder, _ in try Destination(folder) }) throws {
            guard MediaQueue.videoExtensions.contains(url.pathExtension.lowercased()), !protection.contains(url),
                  let name = MediaArchive.folderName(archiveName),
                  url.deletingLastPathComponent().lastPathComponent.caseInsensitiveCompare(name) != .orderedSame,
                  ReviewStore.identity(for: url) == identity else {
                throw Problem("Protected, grouped, changed or already archived. Check archive settings.")
            }
            video = try File(url)
            self.identity = identity
            folder = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
            do { existing = try MediaIdentity(folder, directory: true) }
            catch POSIXError.ENOENT { existing = nil }
            let listing = try tracks ?? Tracks(url.deletingLastPathComponent())
            subtitles = try listing.tracks(url).map(File.init)
            let hasSRT = subtitles.contains { $0.url.pathExtension.lowercased() == "srt" }
            included = includeSRT && hasSRT ? try MediaArchive.unambiguousSubtitles(for: url) : []
            guard Set(included).isSubset(of: subtitles.map(\.url)) else { throw MediaMove.MoveError.changed }
            if let existing {
                do {
                    archiveIssue = try destination(folder, existing).archiveConflict(video: url, subtitles: included)
                } catch {
                    archiveIssue = "Cannot check \(folder.path). Check access and refresh."
                }
            } else { archiveIssue = nil }
        }

        func files(trash: Bool) -> [File] {
            [video] + (trash ? [] : subtitles.filter { included.contains($0.url) })
        }

        func check(trash: Bool) throws {
            if !trash, let archiveIssue { throw Problem(archiveIssue) }
            try video.verify()
            guard ReviewStore.identity(for: id) == identity,
                  try Tracks(id.deletingLastPathComponent()).tracks(id) == subtitles.map(\.url) else { throw MediaMove.MoveError.changed }
            for track in subtitles { try track.verify() }
            if !trash, !included.isEmpty, try Set(MediaArchive.unambiguousSubtitles(for: id)) != Set(included) {
                throw MediaMove.MoveError.changed
            }
        }

        func prepareFolder(created: inout [URL: MediaIdentity]) throws -> MediaIdentity {
            if let expected = existing ?? created[folder] {
                guard try MediaIdentity(folder, directory: true) == expected else { throw MediaMove.MoveError.changed }
                return expected
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let identity = try MediaIdentity(folder, directory: true)
            created[folder] = identity
            return identity
        }
    }

    struct Summary: Sendable {
        var count = 0
        var bytes: Int64 = 0
    }

    struct Plan: Sendable {
        var totals = [ReviewStatus: Summary]()
        var candidates = [Candidate]()
        var excluded = [URL: String]()
        var files = [URL]()
        var session = UUID()

        func selection(_ selected: Set<URL>, trash: Bool = false) throws -> [Candidate] {
            let allowed = candidates.filter { selected.contains($0.id) }
            guard selected.count == allowed.count, Set(allowed.map(\.id)) == selected,
                  selected.isSubset(of: files), totals[.removeLater]?.count == candidates.count + excluded.count else {
                throw Problem("The selection and totals disagree. Refresh before moving files.")
            }
            return trash ? allowed : allowed.filter { $0.archiveIssue == nil }
        }
    }

    @MainActor static func preview(_ playback: Playback) async throws -> Plan {
        let queue = playback.queue
        let session = playback.queueID
        let files = playback.visibleFiles
        let takes = queue?.takes ?? [:]
        let reviewing = playback.reviewing
        let videos = files.filter {
            if let take = takes[$0] { return reviewing ? take.reviewable : take.playable }
            return !MediaQueue.isAudio($0)
        }
        guard Set(videos).count == videos.count, videos.count == playback.visibleVideoCount,
              playback.browser.preview == nil, !playback.preparingReviews, playback.filterProgress == nil else {
            throw Problem("Finish loading or return to the playing list and refresh.")
        }
        let identities = await scan(videos, takes)
        try Task.checkCancellation()
        playback.reviews.flush()
        let store = playback.reviews
        var ratings = [URL: ReviewStatus]()
        for video in videos {
            guard let key = identities[video], let rating = store.duplicateRating(key),
                  store.cachedID(for: video).map({ $0 == key }) ?? true,
                  playback.reviewFilter == nil || playback.reviewFilter == rating else {
                throw Problem("A file or rating changed. Refresh the playing list before cleanup.")
            }
            ratings[video] = rating
        }
        let defaults = UserDefaults.standard
        let name = defaults.string(forKey: PlayerPreferences.archiveFolder) ?? PlayerPreferences.defaultArchiveFolder
        var result = try await build(videos, takes: takes, ratings: ratings, identities: identities,
                                     archiveName: name, includeSRT: defaults.bool(forKey: "archiveSubtitles"),
                                     protection: .current(playback))
        guard playback.queueID == session, files == playback.visibleFiles else {
            throw Problem("The list changed. Refresh to check the new selection.")
        }
        result.files = files
        result.session = session
        return result
    }

    @concurrent private static func scan(_ videos: [URL], _ takes: [URL: Take]) async -> [URL: String] {
        ReviewStore.scanIdentities(videos, takes: takes)
    }

    @concurrent private static func build(_ videos: [URL], takes: [URL: Take], ratings: [URL: ReviewStatus],
                                          identities: [URL: String], archiveName: String, includeSRT: Bool,
                                          protection: Protection) async throws -> Plan {
        var plan = Plan()
        var listings = [URL: Tracks]()
        var archives = [MediaIdentity: Destination]()
        for video in videos {
            try Task.checkCancellation()
            guard let status = ratings[video], let identity = identities[video] else { throw MediaMove.MoveError.changed }
            plan.totals[status, default: Summary()].count += 1
            for member in takes[video]?.members ?? [video] {
                guard let stamp = CacheStamp(member) else { throw MediaMove.MoveError.changed }
                plan.totals[status, default: Summary()].bytes += stamp.size
            }
            guard status == .removeLater else { continue }
            do {
                try SequenceDependencies.shared.check(video)
                let parent = video.deletingLastPathComponent()
                if listings[parent] == nil { listings[parent] = try Tracks(parent) }
                plan.candidates.append(try Candidate(video, identity: identity, archiveName: archiveName,
                                                     includeSRT: includeSRT, protection: protection,
                                                     tracks: listings[parent]) { folder, identity in
                    if let cached = archives[identity] { return cached }
                    let destination = try Destination(folder)
                    archives[identity] = destination
                    return destination
                })
            } catch { plan.excluded[video] = error.localizedDescription }
        }
        return plan
    }

    struct Result: Sendable {
        var removed = Set<URL>()
        var error: String?
    }

    @concurrent static func perform(_ candidates: [Candidate], trash: Bool, directory: URL,
                                    approved: @MainActor (Candidate) -> Bool,
                                    progress: @MainActor (String) -> Void) async -> Result {
        var result = Result()
        do {
            let batch = UUID(), date = Date()
            let journal = try CleanupJournal(directory: directory)
            let rows = candidates.map { candidate in
                var group = candidate.files(trash: trash).map {
                    CleanupReceipt(batch: batch, date: date, source: $0.url, expected: $0.selection,
                                   folder: trash ? nil : candidate.folder, videoSource: trash ? nil : candidate.id)
                }
                // The first row is the movie. Only trust tracks from the verified
                // source snapshot, never a new file discovered at restore time.
                let moving = Set(group.map(\.source))
                group[0].retainedSubtitles = candidate.subtitles.reduce(into: [:]) { known, track in
                    if !moving.contains(track.url) { known[track.url.lastPathComponent] = track.selection.file }
                }
                return group
            }
            try journal.save(rows.flatMap { $0 }, new: true)
            var folders = [URL: MediaIdentity]()
            for (index, item) in candidates.enumerated() {
                await progress("Checking \(index + 1) of \(candidates.count) · " + item.id.lastPathComponent)
                if Task.isCancelled { break }
                var group = rows[index]
                do {
                    try item.check(trash: trash)
                    try SequenceDependencies.shared.check(item.id)
                    guard await approved(item) else { throw Problem("Protection or rating changed.") }
                    if !trash {
                        let folder = try item.prepareFolder(created: &folders)
                        guard folder.device == item.video.selection.file.device else { throw MediaMove.MoveError.changed }
                        for i in group.indices { group[i].destinationFolder = folder }
                    }
                } catch {
                    for i in group.indices { group[i].state = .skipped; group[i].message = error.localizedDescription }
                    try journal.save(group)
                    continue
                }
                if Task.isCancelled { break }
                for i in group.indices { group[i].state = .pending }
                try journal.save(group)
                let move: MediaMove
                do {
                    guard await approved(item) else { throw MediaMove.MoveError.changed }
                    if Task.isCancelled { break }
                    if trash {
                        move = try MediaMove.trash(item.id, expected: item.video.selection) { try item.check(trash: true) }
                    } else {
                        move = try MediaMove.archive(item.id, subtitles: item.included, into: item.folder,
                                                     expected: item.video.selection) {
                            try item.check(trash: false)
                            guard try MediaIdentity(item.folder, directory: true) == group[0].destinationFolder
                            else { throw MediaMove.MoveError.changed }
                        }
                    }
                } catch MediaMove.MoveError.partial {
                    if (try? MediaSelection(item.id)) != item.video.selection { result.removed.insert(item.id) }
                    throw MediaMove.MoveError.partial
                } catch MediaMove.MoveError.missingTrashURL {
                    result.removed.insert(item.id)
                    throw MediaMove.MoveError.missingTrashURL
                } catch {
                    for i in group.indices {
                        group[i].state = error is MediaMove.MoveError || error is Problem ? .skipped : .failed
                        group[i].message = error.localizedDescription
                    }
                    try journal.save(group)
                    continue
                }
                result.removed.insert(item.id)
                for i in group.indices { try group[i].recordMove(to: group[i].destination ?? move.destination) }
                try journal.save(group)
            }
        } catch { result.error = "Cleanup stopped. Check History and Finder. " + error.localizedDescription }
        return result
    }
}
