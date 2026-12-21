// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum SettingsPage65: String, CaseIterable, Identifiable {
    case general = "General", appearance = "Appearance", playback = "Playback", audio = "Audio"
    case subtitles = "Subtitles", displays = "Displays", files = "Files & Folders", review = "Review"
    case studio = "Studio", protection = "Media Protection", keys = "Keyboard Shortcuts"
    case storage = "Storage & Privacy", advanced = "Advanced"

    var id: String { rawValue }
    static let groups: [(String,[Self])] = [
        ("VideoNest", [.general, .appearance, .keys]),
        ("Player", [.playback, .audio, .subtitles, .displays]),
        ("Workflow", [.files, .review, .studio]),
        ("Data & System", [.protection, .storage, .advanced])
    ]
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "circle.lefthalf.filled"
        case .playback: "play.circle"
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        case .files: "folder"
        case .review: "checkmark.circle"
        case .studio: "timeline.selection"
        case .displays: "display"
        case .protection: "shield.lefthalf.filled"
        case .keys: "keyboard"
        case .storage: "internaldrive"
        case .advanced: "slider.horizontal.3"
        }
    }
    var summary: String {
        switch self {
        case .general: "Choose how VideoNest starts and pick up where you left off."
        case .appearance: "Keep controls within reach or give the picture more space."
        case .playback: "Control how the player opens files and jumps through a video."
        case .audio: "Choose what you hear in the player. Studio has its own mix."
        case .subtitles: "Choose a language and style external subtitles in the player."
        case .files: "Browse nested folders and decide where archived files go."
        case .review: "Rate footage and sample longer videos before deciding what to keep."
        case .studio: "Set defaults for editing. Use Sequence Settings for the current timeline."
        case .displays: "Check connected displays and manage external viewing."
        case .protection: "Choose which projects VideoNest checks before moving media."
        case .keys: "Customize review keys and look up shortcuts by action."
        case .storage: "See local storage use and manage what VideoNest remembers."
        case .advanced: "Inspect this build and troubleshoot playback."
        }
    }
    var anchor: String { "settings-" + String(describing: self) + "-65" }
    func guideURL(in folder: URL) -> URL? {
        var url = URLComponents(url: folder.appending(path:"index.html"), resolvingAgainstBaseURL: true)
        url?.fragment = anchor
        return url?.url
    }
}

@MainActor struct Setting65: Identifiable {
    let id: String
    let page: SettingsPage65
    let section: String
    let title: String
    let detail: String
    let scope: String
    let recommended: String
    let stacked: Bool
    let reset: (() -> Void)?
    let isDefault: (() -> Bool)?
    let control: () -> AnyView
    private let terms: String
    init<Content: View>(_ id: String, _ page: SettingsPage65, _ section: String, _ title: String, _ detail: String,
                        keywords: String = "", scope: String = "", recommended: String = "", stacked: Bool = false,
                        reset: (() -> Void)? = nil, isDefault: (() -> Bool)? = nil,
                        @ViewBuilder control: @escaping () -> Content) {
        self.id = id
        self.page = page
        self.section = section
        self.title = title
        self.detail = detail
        self.scope = scope
        self.recommended = recommended
        self.stacked = stacked
        self.reset = reset
        self.isDefault = isDefault
        self.control = { AnyView(control()) }
        terms = [title, page.rawValue, section, detail, keywords, scope, recommended].joined(separator: " ").lowercased()
    }
    var changed: Bool { reset != nil && isDefault?() != true }
    func matches(_ words: [Substring]) -> Bool { words.allSatisfy { terms.contains($0) } }
}

@MainActor enum SettingsCatalog65 {
    static func make(_ playback: Playback) -> [Setting65] {
        SettingsBasics65.rows(playback) + SettingsMedia65.rows(playback)
            + SettingsData65.rows(playback) + SettingsKeys65.rows(playback)
    }
    static func search(_ rows: [Setting65], text: String, page: SettingsPage65) -> [Setting65] {
        let words = text.lowercased().split(whereSeparator: { $0.isWhitespace })
        if words.isEmpty { return rows.filter { $0.page == page } }
        let matches = rows.filter { $0.matches(words) }
        return SettingsPage65.allCases.flatMap { category in matches.filter { $0.page == category } }
    }
    static func reset(_ page: SettingsPage65, in rows: [Setting65]) {
        if page == .keys { SettingsKeys65.resetAll(); return }
        for item in rows where item.page == page && item.changed { item.reset?() }
    }
}

struct SettingsTip65 {
    let title: String
    let description: String
    let destination: SettingsPage65
    init(_ title:String,_ description:String,_ destination:SettingsPage65) {
        self.title = title
        self.description = description
        self.destination = destination
    }
    static func suggestion(for page: SettingsPage65, defaults d:UserDefaults = .standard) -> Self? {
        switch page {
        case .general:
            if d.bool(forKey:"resumeFolder") { return Self("Manage review history","Clear saved positions without losing ratings in Storage & Privacy.",.storage) }
            if d.string(forKey:"home.startSection") == "studio" { return Self("Set up your next project","Choose a starting folder or skip setup once in Studio.",.studio) }
            return Self("Working through a large folder?","Choose how much of each video to sample in Review.",.review)
        case .files:
            if d.bool(forKey:"sidebarRecursive") { return Self("Protect projects inside subfolders","A combined video list does not expand which project folders are checked. Add them in Media Protection.",.protection) }
            return Self("Before moving originals","Check which project folders are protected in Media Protection.",.protection)
        case .playback:
            if d.bool(forKey:PlayerPreferences.startPaused) && d.bool(forKey:"sidebarAutoplay") {
                return Self("Opening a folder selects a video but leaves it paused","Change automatic selection in Files & Folders.",.files)
            }
            return Self("Sound out of sync?","Adjust the player’s timing in Audio.",.audio)
        case .review:
            if !d.bool(forKey:"resumeFolder") { return Self("Continue a review later","Enable Resume folders paused in General to save your position.",.general) }
            return Self("Rate from the keyboard","Customize Keep, Skip and Remove Later in Keyboard Shortcuts.",.keys)
        case .studio:
            if d.bool(forKey:"autoEditProxies") { return Self("Watch proxy storage","Check space used by preview copies in Storage & Privacy.",.storage) }
            return Self("Using two screens?","Explore layouts and identify the displays connected to your Mac.",.displays)
        case .appearance: return Self("Looking for folder options?","Choose which videos appear in the sidebar under Files & Folders.",.files)
        case .storage: return Self("Set a proxy cache limit","Manage space for preview copies in Advanced.",.advanced)
        case .audio: return Self("Need subtitles too?","Choose a preferred language and preview text in Subtitles.",.subtitles)
        default: return nil
        }
    }
}
