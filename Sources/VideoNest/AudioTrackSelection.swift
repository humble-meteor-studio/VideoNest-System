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
    private var defaultTrackIndex: Int?
    private weak var configuredItem: AVPlayerItem?

    init(player: AVPlayer, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
    }

    func configure(for item: AVPlayerItem) async {
        let audible = try? await item.asset.loadMediaSelectionGroup(for: .audible)
        guard player.currentItem === item else { return }
        let audio = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
        let playable = audible?.options.filter(\.isPlayable) ?? []
        // Some local files flag multiple audio tracks as default. AVFoundation
        // can then expose only a subset in the group and enable both inputs.
        // Keep normal media selection for complete groups (including streams).
        var decoded = [AVPlayerItemTrack]()
        if audio.count > 1 && audio.count > playable.count {
            for candidate in audio {
                if let track = candidate.assetTrack, (try? await track.load(.isDecodable)) == true {
                    decoded.append(candidate)
                }
                guard player.currentItem === item else { return }
            }
        }
        if let audible, !audible.options.isEmpty, decoded.count <= playable.count {
            let choices = playable.isEmpty ? audible.options : playable
            defaultTrackIndex = nil
            targets = choices.map { .option($0, audible) }
            languages = choices.map { TrackLanguage.code($0.extendedLanguageTag) }
            configuredItem = item
            options = choices.enumerated().map { index, option in
                Option(id: index, title: option.displayName(with: Locale(identifier: "en")))
            }
        } else {
            // Use one selection mechanism for the whole item. Combining group
            // and raw choices can duplicate entries and leave two inputs live.
            let tracks = decoded.isEmpty ? audio : decoded
            let locale = Locale(identifier: "en")
            var codes = [String?]()
            for candidate in tracks {
                var code: String?
                if tracks.count > 1, let track = candidate.assetTrack {
                    if let tags = try? await track.load(.extendedLanguageTag, .languageCode) {
                        code = TrackLanguage.code(tags.0) ?? TrackLanguage.code(tags.1)
                    }
                    guard player.currentItem === item else { return }
                }
                codes.append(code)
            }
            let titles = codes.map { $0.flatMap { locale.localizedString(forLanguageCode: $0) } }
            languages = codes
            targets = tracks.map { .track($0) }
            defaultTrackIndex = decoded.isEmpty ? nil : (tracks.firstIndex(where: { $0.isEnabled }) ?? 0)
            configuredItem = item
            options = tracks.indices.map { index in
                let number = "Track \(index + 1)"
                guard let title = titles[index] else { return Option(id:index, title:number) }
                let duplicate = titles.firstIndex(of:title) != titles.lastIndex(of:title)
                return Option(id:index, title:duplicate ? "\(title) · \(number)" : title)
            }
        }
        if let selection, !targets.indices.contains(selection) { self.selection = nil }
        if selection != nil || preferredIndex != nil || defaultTrackIndex != nil { select(selection) }
        else if let audible, let selected = item.currentMediaSelection.selectedMediaOption(in: audible),
                !selected.isPlayable, let alternative = audible.options.first(where: \.isPlayable) {
            item.select(alternative,in:audible)
        }
    }

    private var preferredLanguage: String? {
        TrackLanguage.code(defaults.string(forKey: PlayerPreferences.preferredAudioLanguage))
    }

    private var preferredIndex: Int? {
        preferredLanguage.flatMap { languages.firstIndex(of: $0) }
    }

    func select(_ id: Int?) {
        guard let item = player.currentItem, item === configuredItem else { return }
        if let id = id ?? preferredIndex ?? defaultTrackIndex {
            guard targets.indices.contains(id) else { return }
            switch targets[id] {
            case .option(let option, let group): item.select(option, in: group)
            case .track(let track):
                let active = item.tracks.filter { $0.assetTrack?.mediaType == .audio && $0.isEnabled }
                // With two defaults the second input may be marked enabled
                // without delivering samples. Explicitly activate the winner
                // after clearing the conflict, even if its flag was already set.
                if active.count != 1 || active.first !== track {
                    for candidate in active { candidate.isEnabled = false }
                    track.isEnabled = true
                }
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
        configuredItem = nil
        defaultTrackIndex = nil
        targets = []
        languages = []
        options = []
    }

    func resetSelection() {
        selection = nil
    }
}
