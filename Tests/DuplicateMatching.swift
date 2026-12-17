// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main enum DuplicateMatchingChecks {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func clip(_ name: String) -> URL { root.appendingPathComponent("\(name).mp4") }
        let original = clip("original")
        let positive = ["reencoded", "mirror", "rotated", "excerpt", "titles", "dub"].map(clip)
        let negative = ["other", "still", "two", "blank", "damaged"].map(clip)
        let urls = [original, clip("exact")] + positive + negative
        let exact = try await DuplicateScan.scan(urls)
        precondition(exact.verified.count == 1 && exact.suggestions.isEmpty && exact.unavailableSamples == 0)
        let result = try await DuplicateScan.scan(urls, visual: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(result)
        let decoded = try PropertyListDecoder().decode(DuplicateScan.self, from: data)
        precondition(decoded.verified.count == 1 && decoded.verified[0].files.map(\.url) == [original, clip("exact")])
        precondition(decoded.verified[0].files.allSatisfy(\.unchanged) && decoded.verified[0].evidence.isEmpty)
        guard let group = decoded.suggestions.first else { fatalError("Missing visual matches") }
        for file in group.files {
            print(file.url.lastPathComponent, group.evidence[file.url]?.summary ?? "Reference")
        }
        precondition(decoded.suggestions.count == 1 && group.files.map(\.url) == [original] + positive)
        precondition(group.files.allSatisfy(\.unchanged))
        precondition(group.evidence.count == positive.count)
        precondition((group.evidence[clip("reencoded")]?.audioSimilarity ?? 0) > 85)
        precondition(group.evidence[clip("mirror")]?.transform == "Mirrored horizontally")
        precondition(group.evidence[clip("mirror")]?.audioSimilarity == nil)
        precondition(group.evidence[clip("rotated")]?.transform == "Rotated 90°")
        let excerpt = group.evidence[clip("excerpt")]!
        precondition(excerpt.partial && excerpt.offset == -8.25 && excerpt.referenceStart >= 8.25)
        precondition(excerpt.overlap >= 5 && excerpt.overlap <= 6)
        precondition((excerpt.audioSimilarity ?? 0) > 85)
        precondition(group.evidence[clip("titles")]?.offset == 2)
        precondition((group.evidence[clip("dub")]?.audioSimilarity ?? 100) < 70)
        precondition(decoded.unavailableSamples >= 4)
        print("PASS exact matches stay separate, transcodes, sound, transforms, titles, excerpt and saved evidence")

        let reversed = try await DuplicateScan.scan([clip("excerpt"), original], visual: true)
        precondition(reversed.suggestions.first?.evidence[original]?.offset == 8.25)
        let intro = try await DuplicateScan.scan([original, clip("intro")], visual: true)
        precondition(intro.suggestions.isEmpty)
        print("PASS reverse offset and exclusion of a shared intro, identical sound alone, stills, blanks and damaged files")

        let fm = FileManager.default
        let replacement = clip("reencoded")
        try fm.moveItem(at: replacement, to: clip("old"))
        try fm.copyItem(at: clip("other"), to: replacement)
        precondition(!group.files[1].unchanged)
        let changed = try await DuplicateScan.scan([original, replacement], visual: true)
        precondition(changed.verified.isEmpty && changed.suggestions.isEmpty)
        await DuplicateFingerprintCache.shared.clear()
        let task = Task {
            try await DuplicateScan.scan(urls, visual: true) { message in
                if message.hasPrefix("Checking visual similarity") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            preconditionFailure("Cancelled scan returned results")
        } catch is CancellationError {}
        print("PASS cache invalidation after path replacement and visual scan cancellation")
    }
}
