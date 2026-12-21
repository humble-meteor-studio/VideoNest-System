// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import PlayerCore

@main enum ClientIdentity80 {
    typealias Ledger = StudioReview79
    struct Failure: Error { let message: String }
    static func check(_ actual: Bool, _ why: String) throws {
        if !actual { throw Failure(message: why) }
    }

    static func main() async throws {
        let cwd = URL.currentDirectory().standardizedFileURL, profile = cwd.appending(path: "profile")
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == profile.path else { exit(2) }
        let bytes = try Data(contentsOf: cwd.appending(path: "Restart.vnedit"))
        var project = try NLEDocument.decode(NLEDocument.unpack(bytes).current).project
        var sequence = project.sequences[1]
        sequence.audioReturn = SharedAudioReturn(enabled: true, sends: [.dialogue: 0.1, .music: 0.25])
        project.sequences[1] = sequence
        try project.validate()
        let current = try await Ledger.signature(sequence, sources: project.sources)
        var one = sequence
        one.audioReturn?.sends = [.dialogue: 0.1]
        let control = try await Ledger.signature(one, sources: project.sources)
        if CommandLine.arguments.count == 1 {
            print(current.base64EncodedString(), try NLEExportQueue.contentID(sequence), control.base64EncodedString())
            return
        }

        // Recreate both orderings actually written by 79. Distinct review UUIDs
        // must continue to receive separate comments even for the same edit.
        let log = try String(contentsOf: cwd.appending(path: "validated.log"), encoding: .utf8)
        let previous = Set(log.split(separator: "\n").compactMap { row -> Data? in
            guard let field = row.split(separator: " ").first else { return nil }
            return Data(base64Encoded: String(field))
        })
        try check(previous.count == 2 && previous.contains(current), "Unexpected fixture or digest")
        let db = Ledger(directory: profile, project: project.id, sequence: sequence.id)
        var state = try await db.load()
        for digest in previous {
            var cut = Ledger.Cut(name: "Version", digest: digest, duration: sequence.duration)
            cut.notes = [.init(ms: 80, author: "Client", text: "Trim", resolved: true)]
            state = try await state.save(cut)
        }
        let snapshot = try Data(contentsOf: db.url)
        let reloaded = try await db.load()
        let identity = try await Ledger.identity(sequence, sources: project.sources, reviews: reloaded.versions)
        try check(reloaded.versions.count == 2 && reloaded.versions.allSatisfy(identity.matches), "Legacy jump")
        try check(try Data(contentsOf: db.url) == snapshot, "Reading old reviews modified the ledger")
        var moved = sequence
        moved.resumePosition = 100
        moved.audioReturn?.sends = [.music: 0.25, .dialogue: 0.1]
        try check(try await Ledger.signature(moved, sources: project.sources.reversed()) == current, "Reordered mix")
        var wide = moved
        wide.audioReturn?.sends = [.sfx: 0.8, .ambience: 0.9, .music: 0.25, .dialogue: 0.1]
        let allFour = try await Ledger.signature(wide, sources: project.sources)
        wide.audioReturn?.sends = [.dialogue: 0.1, .music: 0.25, .ambience: 0.9, .sfx: 0.8]
        try check(try await Ledger.signature(wide, sources: project.sources) == allFour, "Four groups")

        func reject(_ changed: NLESequence, _ sources: [NLESource]) async throws {
            let mismatch = try await Ledger.identity(changed, sources: sources, reviews: reloaded.versions)
            try check(!reloaded.versions.contains(where: mismatch.matches), "Incorrect jump after an edit")
        }
        try await reject(one, project.sources)
        moved.audioReturn?.sends[.dialogue] = 0.2
        try await reject(moved, project.sources)
        guard let video = sequence.tracks.firstIndex(where: { $0.kind == .video && !$0.clips.isEmpty }) else {
            throw Failure(message: "Missing video")
        }
        var recut = sequence
        recut.tracks[video].clips[0].opacity = 0.4
        try await reject(recut, project.sources)
        var replacement = project.sources
        let first = sequence.tracks[video].clips[0].sourceID
        guard let i = replacement.firstIndex(where: { $0.id == first }) else {
            throw Failure(message: "Missing source")
        }
        replacement[i].fingerprint = String(repeating: "a", count: 64)
        try await reject(sequence, replacement)
        var cut = reloaded.versions[0]
        let original = cut.notes[0]
        let packet = Ledger.Packet(version: cut.id, notes: [original, .init(ms: 120, author: "Client", text: "Keep")])
        var wrong = reloaded.versions[1]
        do {
            try wrong.merge(packet)
            throw Failure(message: "Cross-version import")
        } catch is Ledger.Issue {}
        try cut.merge(packet)
        try cut.merge(packet)
        _ = try await reloaded.save(cut)
        let saved = try await db.load()
        try check(saved.versions[0].notes.count == 2 && saved.versions[0].notes[0] == original &&
                  saved.versions[1].notes == wrong.notes && saved.versions.map(\.id) == reloaded.versions.map(\.id),
                  "Lost comments, resolution state or version IDs")
        print("PASS both legacy orderings, reorder, resume, four sends, changed sends, picture and sources, comment IDs and status")
    }
}
