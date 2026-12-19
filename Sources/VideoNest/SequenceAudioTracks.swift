// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// AVAssetTrack order is shared with the mixer and waveform reader. A
/// language menu or list of enabled tracks can have a different ordering.
enum SequenceAudioTracks {
    struct Option: Identifiable, Equatable, Sendable {
        let id: Int
        let details: String
        var title: String { "Track \(id+1) · " + details }
    }

    struct Input: Equatable, Sendable {
        let url: URL
        let fingerprint: String?
    }

    struct Menu: Sendable {
        let inputs: [Input]
        let revisions: [[Int64]]
        let options: [Option]
        var current: Bool {
            zip(inputs, revisions).allSatisfy { NLEImport.identity($0.url) == $1 }
        }
    }

    @concurrent static func common(_ inputs: [Input]) async throws -> Menu {
        var options: [Option]?
        var revisions: [[Int64]] = []
        for source in inputs {
            try Task.checkCancellation()
            guard source.url.isFileURL, let stamp = NLEImport.identity(source.url) else {
                throw NLEImport.Failure.changed
            }
            let tracks = try await NLEImport.restrictedAsset(source.url).loadTracks(withMediaType: .audio)
            var found: [Option] = []
            for (index, track) in tracks.prefix(options?.count ?? tracks.count).enumerated() {
                try Task.checkCancellation()
                var parts: [String] = []
                if let title = try? await track.load(.commonMetadata).first(where: { $0.commonKey == .commonKeyTitle }),
                   let string = try? await title.load(.stringValue), !string.isEmpty {
                    parts.append(String(string.prefix(128)))
                }
                if let tags = try? await track.load(.extendedLanguageTag, .languageCode),
                   let code = [tags.0, tags.1].compactMap({ $0 }).first(where: { !$0.isEmpty && $0 != "und" }) {
                    parts.append(Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code)
                }
                if let format = try? await track.load(.formatDescriptions).first,
                   let audio = format.audioStreamBasicDescription {
                    parts.append("\(audio.mChannelsPerFrame) ch")
                }
                let description = parts.isEmpty ? "No metadata" : parts.joined(separator: " · ")
                let different = options.map { $0[index].details != description } ?? false
                found.append(Option(id: index, details: different ? "Mixed metadata" : description))
            }
            guard NLEImport.identity(source.url) == stamp else { throw NLEImport.Failure.changed }
            revisions.append(stamp)
            options = found
        }
        try Task.checkCancellation()
        return Menu(inputs: inputs, revisions: revisions, options: options ?? [])
    }
}
