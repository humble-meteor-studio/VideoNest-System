// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A destination lives in the view that owns the state. No global last-opened
/// topic survives closing a sheet, switching projects or changing key windows.
@MainActor final class GuideSectionView: NSView {
    var anchor = ""
    var isOverlay = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct GuideSection: NSViewRepresentable {
    let anchor: String
    var isOverlay = false
    func makeNSView(context: Context) -> GuideSectionView { GuideSectionView() }
    func updateNSView(_ view: GuideSectionView, context: Context) {
        view.anchor = anchor
        view.isOverlay = isOverlay
    }
}

extension View {
    func guideSection(_ anchor: String) -> some View {
        background(GuideSection(anchor: anchor).allowsHitTesting(false).accessibilityHidden(true))
    }
    // A popover can be hosted outside the key window. Mirror its live
    // presentation binding on the owner so the Help menu can still find it.
    func guideOverlay(_ anchor: String) -> some View {
        background(GuideSection(anchor: anchor, isOverlay: true).allowsHitTesting(false).accessibilityHidden(true))
    }
}

@MainActor enum WorkspaceHelp {
    // Look up markers only when Help is requested, never on a playback tick.
    private static func section(in view: NSView) -> GuideSectionView? {
        guard !view.isHidden else { return nil }
        if let marker = view as? GuideSectionView, !marker.anchor.isEmpty { return marker }
        var fallback: GuideSectionView?
        for child in view.subviews.reversed() {
            guard let marker = section(in: child) else { continue }
            if marker.isOverlay { return marker }
            if fallback == nil { fallback = marker }
        }
        return fallback
    }

    static func section(in window: NSWindow?) -> String? {
        var current = window
        while let sheet = current?.attachedSheet { current = sheet }
        while let active = current {
            if let content = active.contentView, let target = section(in: content) { return target.anchor }
            current = active.sheetParent
        }
        return nil
    }

    static func topic(playback: Playback, home: HomeSection, window: NSWindow?) -> String {
        if let target = section(in: window) { return target }
        if let target = playback.presentedHelpAnchor { return target }
        switch playback.workspace {
        case .editor:
            if let sequence = playback.clipEditor?.sequenceEditor { return sequence.studioHelpAnchor }
        case .player where playback.isHome:
            switch home {
            case .watch: return "player-start-from-home"
            case .cleanUp: return "duplicates"
            case .review: return "review-rate-a-folder"
            case .quickEdit: return "first-trim-open-one-recording"
            case .studio: return "first-movie-pick-two-shots"
            }
        default: break
        }
        return playback.playerHelpAnchor
    }

    // Launch Services can discard a file URL's fragment. Each local entry
    // redirects within the browser, which preserves the section on macOS.
    static func page(_ topic: String, in folder: URL) -> URL? {
        for name in [topic, "index"] {
            guard !name.isEmpty, name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { continue }
            let file = folder.appending(path: name + ".html")
            if FileManager.default.isReadableFile(atPath: file.path) { return file }
        }
        return nil
    }

    static func open(_ topic: String) -> Bool {
        guard let folder = Bundle.main.resourceURL?.appending(path: "UserGuide"),
              let url = page(topic, in: folder) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
