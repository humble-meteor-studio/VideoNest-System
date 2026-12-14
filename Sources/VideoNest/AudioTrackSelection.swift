// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine

enum TrackLanguage {
    // Container tags are often ISO 639-2 (swe, eng), while AVFoundation uses BCP 47.
    static func code(_ tag: String?) -> String? {
        guard let tag, !tag.isEmpty, tag != "und" else { return nil }
        return Locale(identifier: tag).language.languageCode?.identifier
    }
}

@MainActor
final class AudioTrackSelection: ObservableObject {
    struct Option: Identifiable {
        let id: Int
        let title: String
    }

    private enum Target {
        case option(AVMediaSelectionOption, AVMediaSelectionGroup)
        case track(AVPlayerItemTrack)
    }

    @Published private(set) var options: [Option] = []
    @Published private(set) var selection: Int?
    private let player: AVPlayer
    private let defaults: UserDefaults
    private var targets: [Target] = []
    private var languages: [String?] = []

    init(player: AVPlayer, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
    }

    func configure(for item: AVPlayerItem) async {
        let audible = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        guard player.currentItem === item else { return }
        if let audible, !audible.options.isEmpty {
            targets = audible.options.map { .option($0, audible) }
            languages = audible.options.map { TrackLanguage.code($0.extendedLanguageTag) }
            options = audible.options.enumerated().map { index, option in
                Option(id: index, title: option.displayName(with: Locale(identifier: "en")))
            }
        } else {
            let tracks = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
            var codes: [String?] = []
            for track in tracks {
                var code: String?
                if preferredLanguage != nil, tracks.count > 1, let asset = track.assetTrack {
                    if let tags = try? await asset.load(.extendedLanguageTag, .languageCode) {
                        code = TrackLanguage.code(tags.0 ?? tags.1)
                    }
                    guard player.currentItem === item else { return }
                }
                codes.append(code)
            }
            languages = codes
            targets = tracks.map { .track($0) }
            self.options = tracks.indices.map { index in
                Option(id: index, title: "Track \(index + 1)")
            }
        }
        if selection != nil || preferredIndex != nil { select(selection) }
    }

    private var preferredLanguage: String? {
        TrackLanguage.code(defaults.string(forKey: PlayerPreferences.preferredAudioLanguage))
    }

    private var preferredIndex: Int? {
        preferredLanguage.flatMap { languages.firstIndex(of: $0) }
    }

    func select(_ id: Int?) {
        guard let item = player.currentItem else { return }
        if let id = id ?? preferredIndex {
            guard targets.indices.contains(id) else { return }
            switch targets[id] {
            case .option(let option, let group): item.select(option, in: group)
            case .track(let track):
                for case .track(let candidate) in targets { candidate.isEnabled = candidate === track }
            }
        } else if case .option(_, let group) = targets.first {
            item.selectMediaOptionAutomatically(in: group)
        } else {
            for case .track(let candidate) in targets { candidate.isEnabled = false }
            if case .track(let first) = targets.first { first.isEnabled = true }
        }
        selection = id
    }

    func clearItem() {
        targets = []
        languages = []
        options = []
    }

    func resetSelection() {
        selection = nil
    }
}
