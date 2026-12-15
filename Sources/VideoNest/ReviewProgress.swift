// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Foundation

/// A pass is a view of the current queue. Skipping never changes a saved rating.
struct ReviewProgress {
    private(set) var totals: [ReviewStatus: Int] = [:]
    private(set) var indices: [URL: Int] = [:]
    private var references: [String: Int] = [:]
    var skipped = Set<String>()
    var visited = Set<String>()
    var known: Set<String>?
    var lastRatedID: String?
    var showingSkipped = false
    var ended = false
    var samples = false
    var newCount = 0

    mutating func beginPass(skippedOnly: Bool = false) {
        visited.removeAll(keepingCapacity: true)
        showingSkipped = skippedOnly
        ended = false
    }

    mutating func restore(_ session: ReviewSession) {
        skipped = session.skippedIDs ?? []
        visited = session.passIDs ?? []
        known = session.knownIDs
        lastRatedID = session.lastRatedID
        showingSkipped = session.scope == "skipped"
        ended = session.finished == true
        samples = session.samples == true
    }

    @MainActor mutating func rebuild(_ files: [URL], store: ReviewStore, takes: [URL: Take] = [:]) {
        totals.removeAll(keepingCapacity: true)
        indices.removeAll(keepingCapacity: true)
        references.removeAll(keepingCapacity: true)
        for (index, file) in files.enumerated() where !MediaQueue.isAudio(file) && (!MediaQueue.isCamera(file) || takes[file]?.reviewable == true) {
            indices[file] = index
            totals[store.status(for: file), default: 0] += 1
            if let id = store.cachedID(for: file) { references[id, default: 0] += 1 }
        }
        skipped = skipped.filter { references[$0] != nil }
        visited = visited.filter { references[$0] != nil }
        if let known { newCount = references.keys.count { !known.contains($0) } }
        else { known = Set(references.keys) }
    }

    mutating func record(_ id: String, from old: ReviewStatus, to status: ReviewStatus) -> Int {
        let n = references[id] ?? 1
        totals[old, default: 0] -= n
        totals[status, default: 0] += n
        skipped.remove(id)
        lastRatedID = id
        return n
    }
}
