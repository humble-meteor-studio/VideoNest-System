// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit

/// Keep the reason for skipping independent of UI state, file paths and the
/// order in which the verifier observed missing sources.
extension SequenceEditor {
    func nextAdvice(_ input: StudioEvidence, gap: NLEClip?, microphone: NLEClip?) -> StudioEvidence.Hint? {
        let skipped = studioPage.skips
        return input.suggestions.first { hint in
            guard let previous = skipped[hint.rawValue] else { return true }
            return previous != adviceKey(hint, input, gap: gap, microphone: microphone)
        }
    }

    func skipAdvice(_ hint: StudioEvidence.Hint, _ input: StudioEvidence, gap: NLEClip?, microphone: NLEClip?) {
        let key = adviceKey(hint, input, gap: gap, microphone: microphone)
        studioPage.skips[hint.rawValue] = key
        studioMemory.save(project)
    }

    func restoreAdvice() {
        studioPage.skips.removeAll()
        studioMemory.save(project)
    }

    private func adviceKey(_ hint: StudioEvidence.Hint, _ input: StudioEvidence,
                           gap: NLEClip?, microphone: NLEClip?) -> String {
        let value: String
        switch hint {
        case .gap:
            value = gap.map { "\($0.id)-\($0.start)" } ?? ""
        case .relink:
            value = offline.intersection(used).map(\.uuidString).sorted().joined()
        case .start:
            value = input.picked ? libraryPicked.map { $0.id.uuidString }.joined() : ""
        case .queue, .retry, .finished, .missing:
            value = (currentProgress?.revision ?? "") + (input.delivery.homeLabel ?? "")
        case .inspect:
            let report = outputChoice.result
            let open = report?.findings.filter { $0.blocking || !outputChoice.accepted.contains($0.id) } ?? []
            value = (report?.revision ?? "") + (report?.key ?? "") + open.map(\.id).sorted().joined()
        case .check,.output,.audio:
            let revision = currentProgress?.revision ?? (try? NLEExportQueue.editID(project, sequence))
            value = (revision ?? "\(indexed.duration)") + studioCheckInput.key
        case .channels:
            value = microphone?.id.uuidString ?? ""
        case .review:
            value = visibleReferences.filter { !$0.favorite && $0.rating == 0 }.map { $0.id.uuidString }.sorted().joined()
        case .music,.beats:
            let music = sequence.tracks.filter { $0.kind == .audio && $0.name.localizedCaseInsensitiveContains("music") }
            value = input.plan + music.flatMap(\.clips).map { $0.id.uuidString }.joined()
        case .vertical:
            value = "\(sequence.settings.width)×\(sequence.settings.height)" +
                pictureSources.intersection(portraitSources).map(\.uuidString).sorted().joined()
        case .dialogue,.captions,.quotes:
            let segments = sequence.marks.filter { $0.subtitle == true }.map { "\($0.id)-\($0.start)-\($0.end)" }
            let speech = project.sources.filter { studioMemory.labels[$0.url.path]?.dialogue == true }
            value = speech.map { $0.id.uuidString }.sorted().joined() + segments.joined()
        case .cameras,.sync:
            value = sequence.tracks.flatMap(\.clips).map { "\($0.sourceID)-\($0.start)-\($0.syncOffset ?? 0)" }.joined()
        case .quick,.rough,.stills,.importMedia:
            value = input.library ? visibleReferences.map { $0.id.uuidString }.joined() :
                project.sources.map { $0.id.uuidString }.joined()
        }
        // Keep the stored page bounded even for large libraries.
        return Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }
}
