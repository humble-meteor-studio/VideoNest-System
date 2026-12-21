// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A path decision is separate from the review rating of a filesystem object.
struct DuplicateDecision: Codable, Equatable, Sendable {
    enum State: String, Codable { case pending, reviewed, skipped }
    var state = State.pending
    var keep = Set<URL>()
    var remove = Set<URL>()
    var reason: String?
}

enum DuplicateRule: String, CaseIterable {
    case redundant = "Select Redundant Copies"
    case folder = "Keep in Selected Folder…"
    case drive = "Keep One per Drive"
    case volume = "Keep One per Volume"
    case oldest = "Keep Oldest Modified"
    case newest = "Keep Newest Modified"
}

struct DuplicateFact: Sendable {
    let identity: String?
    let device: dev_t?
    let sidecars: [String]
    let folder: String
    let current: Bool
    var rating: ReviewStatus?
    var drive: String?

    @concurrent static func read(_ groups: [DuplicateGroup]) async throws -> [URL: Self] {
        let files = Dictionary(groups.flatMap(\.files).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = ReviewStore.scanIdentities(Array(files.keys))
        var result: [URL: Self] = [:]
        var folders = [URL: String]()
        var drives = [dev_t: String]()
        for url in files.keys.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let directory = url.deletingLastPathComponent()
            if folders[directory] == nil { folders[directory] = canonical(directory) }
            let subs = await SubtitleDirectory.shared.tracks(for: url)
            let device = try? MediaIdentity(url).device
            if let device, drives[device] == nil {
                drives[device] = DuplicateDrive.key(for: url) ?? "volume-\(device)"
            }
            result[url] = Self(identity: ids[url], device: device,
                               sidecars: subs.map { $0.url.lastPathComponent },
                               folder: folders[directory]!, current: files[url]?.unchanged == true, drive: device.flatMap { drives[$0] })
        }
        return result
    }

    static func canonical(_ folder: URL) -> String {
        folder.resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }

    func inside(_ root: String) -> Bool {
        folder == root || folder.hasPrefix(root == "/" ? "/" : root + "/")
    }
}

struct DuplicateDecisions {
    var facts: [URL: DuplicateFact] = [:]
    var protected: [String] = []
    // A verified group can also have one representative in a visual match.
    var exactMembers = Set<URL>()

    func lock(_ file: DuplicateFile, exact: Bool) -> String? {
        guard let fact = facts[file.url], fact.current else { return "Changed or unavailable" }
        if file.linked { return "Hard link" }
        guard fact.rating != nil else { return "Rating unavailable" }
        if fact.rating == .keep { return "Rated Keep" }
        if protected.contains(where: fact.inside) { return "Protected folder" }
        if !exact && exactMembers.contains(file.url) { return "Also in Exact Copies" }
        return nil
    }

    func eligibleKeeper(_ file: DuplicateFile) -> Bool {
        !file.linked && facts[file.url]?.current == true
    }

    func needsRescan(_ group: DuplicateGroup) -> Bool {
        group.files.contains { facts[$0.url]?.current != true }
    }

    func suggestion(_ rule: DuplicateRule, files: [DuplicateFile], folder: String? = nil,
                    preferred: Set<URL> = []) -> DuplicateDecision? {
        guard files.count > 1, files.allSatisfy({ eligibleKeeper($0) && facts[$0.url]?.rating != nil }) else { return nil }
        var keep = preferred
        for file in files where lock(file, exact: true) != nil || facts[file.url]?.sidecars.isEmpty == false {
            keep.insert(file.url)
        }
        switch rule {
        case .redundant:
            if keep.isEmpty { keep.insert(files[0].url) }
        case .folder:
            guard let folder else { return nil }
            let chosen = files.filter { facts[$0.url]?.inside(folder) == true }
            guard !chosen.isEmpty else { return nil }
            keep.formUnion(chosen.map(\.url))
        case .drive, .volume:
            let volumes = Dictionary(grouping: files) { file -> String? in
                guard let fact = facts[file.url], let device = fact.device else { return nil }
                if rule == .drive, let key = fact.drive { return key }
                return "volume-\(device)"
            }
            guard volumes[nil] == nil else { return nil }
            for copies in volumes.values where !copies.contains(where: { keep.contains($0.url) }) {
                keep.insert(copies[0].url)
            }
        case .oldest, .newest:
            let dates = files.map(\.modified)
            let date = rule == .oldest ? dates.min() : dates.max()
            // Never break a date tie by silently picking an arbitrary path.
            keep.formUnion(files.filter { $0.modified == date }.map(\.url))
        }
        let remove = Set(files.map(\.url)).subtracting(keep)
        guard !remove.isEmpty else { return nil }
        return DuplicateDecision(state: .reviewed, keep: keep, remove: remove, reason: rule.rawValue)
    }

    func plan(_ groups: [DuplicateGroup], exactCount: Int, choices: [Int: DuplicateDecision]) -> [DuplicateCleanup.Item] {
        // Group order is stable. A selection in either list must never remove a keeper in the other.
        let keepers = Set(choices.values.flatMap(\.keep))
        var used = Set<URL>()
        var items = [DuplicateCleanup.Item]()
        for (index, group) in groups.enumerated() {
            guard let choice = choices[index], choice.state == .reviewed, !choice.remove.isEmpty,
                  !needsRescan(group),
                  let keeper = group.files.first(where: { choice.keep.contains($0.url) && eligibleKeeper($0) }) else { continue }
            let exact = index < exactCount
            for file in group.files where choice.remove.contains(file.url) {
                guard !keepers.contains(file.url), lock(file, exact: exact) == nil,
                      used.insert(file.url).inserted else { continue }
                var checked = file
                checked.expectsNoSubtitles = choice.reason != nil || facts[file.url]?.sidecars.isEmpty == true
                items.append((checked, keeper, exact))
            }
        }
        return items
    }
}
