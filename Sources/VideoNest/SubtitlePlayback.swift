// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation
import Combine

@MainActor
final class SubtitlePlayback: ObservableObject {
    enum Selection: Hashable {
        case automatic, off, external(URL), native(Int)

        var supportsDelay: Bool {
            switch self {
            case .external: true
            default: false
            }
        }
    }

    struct Option: Identifiable {
        let id: Selection
        let title: String
    }

    @Published private(set) var selection: Selection = .automatic
    @Published private(set) var text = ""
    @Published private(set) var delay = 0.0
    @Published private var nativeOptions: [Option] = []
    @Published private var externalTracks: [SubtitleTrack] = []

    var options: [Option] {
        let external = externalTracks.map {
            Option(id: .external($0.url), title: $0.requiresManualSelection
                   ? $0.url.lastPathComponent + " · Multiple matching videos"
                   : $0.title + " (\($0.url.pathExtension.uppercased()))")
        }
        guard !nativeOptions.isEmpty || !external.isEmpty else { return [] }
        return [Option(id: .automatic, title: "Automatic"), Option(id: .off, title: "Off")]
            + nativeOptions + external
    }

    private let player: AVPlayer
    private let defaults: UserDefaults
    private var automatic = true
    private let onReadError: () -> Void
    private let trackCleanup: (Task<Void, Never>) -> Void
    private var discovery: Task<Void, Never>?
    private var load: Task<Void, Never>?
    private var timeJumpObserver: AnyCancellable?
    private var legibleGroup: AVMediaSelectionGroup?
    private var cues: SubtitleCues?

    init(player: AVPlayer, defaults: UserDefaults = .standard, onReadError: @escaping () -> Void,
         trackCleanup: @escaping (Task<Void, Never>) -> Void) {
        self.player = player
        self.defaults = defaults
        self.onReadError = onReadError
        self.trackCleanup = trackCleanup
    }

    func open(_ url: URL) {
        guard !MediaQueue.isAudio(url) else { return }
        discovery = Task {
            let tracks = await SubtitleDirectory.shared.tracks(for: url)
            guard !Task.isCancelled else { return }
            if !tracks.isEmpty || !externalTracks.isEmpty { externalTracks = tracks }
            updateAutomaticSelection()
        }
    }

    func select(_ selection: Selection) {
        automatic = selection == .automatic
        apply(automatic ? preferredSelection() : selection)
    }

    // Discovery and item preparation can finish in either order. Never let
    // late metadata replace an explicit choice, including Off.
    private func updateAutomaticSelection() {
        guard automatic else { return }
        let target = preferredSelection()
        if target != selection { apply(target) }
    }

    private func preferredSelection() -> Selection {
        let external = defaults.bool(forKey: PlayerPreferences.loadMatchingSubtitles)
            ? externalTracks.filter { !$0.requiresManualSelection } : []
        if let language = TrackLanguage.code(defaults.string(forKey: PlayerPreferences.preferredSubtitleLanguage)) {
            if let track = external.first(where: { TrackLanguage.code($0.language) == language }) {
                return .external(track.url)
            }
            if let group = legibleGroup {
                for option in nativeOptions {
                    guard case .native(let index) = option.id else { continue }
                    let track = group.options[index]
                    if TrackLanguage.code(track.extendedLanguageTag) == language,
                       !track.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { return option.id }
                }
            }
        }
        return external.first.map { .external($0.url) } ?? .automatic
    }

    private func apply(_ selection: Selection) {
        cancelLoad()
        self.selection = selection
        cues = nil
        refresh()
        applyNativeSelection()
        guard selection.supportsDelay else { return }
        load = Task {
            do {
                switch selection {
                case .external(let url):
                    let document = try await Task.detached { try SubtitleCues(url) }.value
                    try Task.checkCancellation()
                    cues = document
                default: return
                }
                refresh()
            } catch {
                guard !Task.isCancelled else { return }
                select(.off)
                onReadError()
            }
        }
    }

    func setDelay(_ value: Double) {
        delay = min(60, max(-60, value))
        refresh()
    }

    var externalTime: (() -> Double?)?

    func refresh() {
        // Reading the AVPlayer clock may wait on the media pipeline during
        // every switch and time jump. Only external cues need that clock.
        guard let cues else {
            if !text.isEmpty { text = "" }
            return
        }
        let time = (externalTime?() ?? player.currentTime().seconds) - delay
        let currentText = cues.text(at: time)
        if text != currentText { text = currentText }
    }

    func observeTimeJumps(of item: AVPlayerItem) {
        timeJumpObserver = NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification, object: item)
            .sink { @Sendable [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.refresh()
                }
            }
    }

    func configureNativeTracks(for item: AVPlayerItem, repackaged: Bool) async {
        let legible = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        guard player.currentItem === item else { return }
        legibleGroup = legible
        let options: [Option] = legible?.options.enumerated().compactMap { index, track in
            // The remuxer emits only full text tracks. Keep original group indices
            // when skipping the empty forced-only alternatives created by macOS.
            if repackaged && track.hasMediaCharacteristic(.containsOnlyForcedSubtitles) { return nil }
            return Option(id: .native(index), title: track.displayName(with: Locale(identifier: "en")))
        } ?? []
        if !options.isEmpty || !nativeOptions.isEmpty { nativeOptions = options }
        updateAutomaticSelection()
        applyNativeSelection()
    }

    func clearItem() {
        externalTime = nil
        timeJumpObserver = nil
        legibleGroup = nil
        if !nativeOptions.isEmpty { nativeOptions = [] }
    }

    func reset() {
        discovery?.cancel()
        discovery = nil
        cancelLoad()
        if !externalTracks.isEmpty { externalTracks = [] }
        automatic = true
        if selection != .automatic { selection = .automatic }
        if delay != 0 { delay = 0 }
        cues = nil
        refresh()
    }

    private func applyNativeSelection() {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if selection == .automatic {
            item.selectMediaOptionAutomatically(in: group)
        } else if case .native(let index) = selection, group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
        } else {
            item.select(nil, in: group)
        }
    }

    private func cancelLoad() {
        guard let load else { return }
        load.cancel()
        trackCleanup(load)
        self.load = nil
    }
}
