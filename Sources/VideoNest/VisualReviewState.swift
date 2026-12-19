// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

/// Keep only navigation state when the player, editor or cleanup replaces the grid.
/// No decoder, image, queue or persisted path is retained here.
@MainActor @Observable
final class VisualReviewState {
    var selected: URL?
    @ObservationIgnored var index = 0
    @ObservationIgnored var offset: CGFloat = 0
    @ObservationIgnored var session: UUID?

    func restore(_ files: [URL], session: UUID, active: URL?) {
        if self.session != session {
            self.session = session
            offset = 0
            selected = active
            index = 0
        }
        if let selected, let current = files.firstIndex(of: selected) { index = current }
        else {
            index = min(index, max(0, files.count - 1))
            selected = files.isEmpty ? nil : files[index]
        }
    }

    func choose(_ file: URL, in files: [URL]) {
        guard let i = files.firstIndex(of: file) else { return }
        index = i
        selected = file
    }

    static let commands: [ReviewKey] = [.keep, .again, .remove, .skip, .reset]

    static func command(_ key: String, repeating: Bool) -> ReviewKey? {
        guard !repeating, !key.isEmpty else { return nil }
        return commands.first { $0.key == key.lowercased() }
    }
}
