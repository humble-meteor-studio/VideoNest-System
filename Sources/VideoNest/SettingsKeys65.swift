// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AppKit

/// Archive and Review share the player's single-key namespace. Other contexts
/// use their own event handlers and can legitimately share the same letter.
@MainActor enum SettingsKeys65 {
    struct Action: Equatable {
        let review: ReviewKey?
        var title: String { review?.title ?? "Archive Video" }
        var setting: String { review?.setting ?? PlayerPreferences.archiveShortcut }
        var current: String { review?.key ?? ArchiveShortcut.current }
        var standard: String {
            switch review {
            case nil: PlayerPreferences.defaultArchiveShortcut
            case .keep: "k"
            case .again: "r"
            case .remove: "x"
            case .reset: "u"
            case .skip: "s"
            case .trash, .undo: ""
            }
        }
        var summary: String {
            switch review {
            case nil: "Move the file into its archive folder. Click the key and press one key without modifiers. Esc cancels."
            case .keep: "Mark this video to keep."
            case .again: "Leave this video for another pass."
            case .remove: "Only mark the video. The file stays in place."
            case .reset: "Return this video to Unreviewed."
            case .skip: "Continue without changing the rating."
            case .trash: "Move the actual file to the Trash. ⌘Delete always works where available."
            case .undo: "Undo a file move. ⌘Z also remains available."
            }
        }
    }

    static let actions = [Action(review: nil)] + ReviewKey.allCases.map { Action(review: $0) }

    /// The empty string is intentional. Removing a stored value instead would
    /// reactivate the default binding on the next launch.
    @discardableResult
    static func change(_ action: Action, to key: String) -> String? {
        let next: String
        if key.isEmpty { next = "" }
        else {
            guard let normalized = ArchiveShortcut.normalized(key) else {
                return "Choose one letter, number, symbol or function key without modifiers."
            }
            next = normalized
            if next == "e" { return "E opens the editor in Player. Choose another key." }
            if let other = actions.first(where: { $0 != action && $0.current == next }) {
                return "\(ArchiveShortcut.label(for: next)) is assigned to \(other.title). Clear that shortcut first or choose another key."
            }
        }
        let defaults = UserDefaults.standard
        // A legacy shortcut may have masked a newer default. Freeing the old
        // key must not silently switch it to an unrelated action.
        for other in actions where other != action && other.review != nil && other.current.isEmpty {
            if defaults.string(forKey: other.setting) != "" { defaults.set("", forKey: other.setting) }
        }
        if next == action.standard { defaults.removeObject(forKey: action.setting) }
        else { defaults.set(next, forKey: action.setting) }
        return nil
    }

    static func resetAll() {
        for action in actions { UserDefaults.standard.removeObject(forKey: action.setting) }
    }

    private static func reset(_ action: Action) {
        if let message = change(action, to: action.standard) {
            let alert = NSAlert()
            alert.messageText = "Couldn’t restore \(action.title)"
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            if let window = NSApp.keyWindow { alert.beginSheetModal(for: window, completionHandler: nil) }
            else { alert.runModal() }
        }
    }

    static func rows(_ playback: Playback) -> [Setting65] {
        let configurable = actions.map { action in
            let key = action.current
            let label = key.isEmpty ? "Unassigned" : ArchiveShortcut.label(for: key)
            let advice = action.standard.isEmpty ? "Unassigned" : ArchiveShortcut.label(for: action.standard)
            let legacy = key == "e" ? " This key also opens the editor. Choose another key." : ""
            return Setting65("key." + action.setting, .keys, action.review == nil ? "Player · Customizable" : "Review · Customizable",
                             action.title, action.summary + legacy,
                             keywords: "shortcut keyboard change record assign clear " + label,
                             recommended: advice,
                             reset: { reset(action) }, isDefault: { action.current == action.standard }) {
                KeyControl65(action: action, key: key)
            }
        }
        return configurable + fixed
    }

    private static let fixed: [Setting65] = shortcuts.map { fixedRow($0) }

    private static func fixedRow(_ item: Command) -> Setting65 {
        Setting65("fixed." + item.id, .keys, item.group + " · Fixed", item.title, item.detail,
                  keywords: "shortcut " + item.chord + " " + item.lookup) {
            Text(item.chord)
                .font(.system(.body, design: .rounded, weight: .medium))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                .help("Fixed shortcut in " + item.group)
        }
    }

    struct Command {
        let id: String
        let group: String
        let title: String
        let chord: String
        let detail: String
        init(_ id: String, _ group: String, _ title: String, _ chord: String, _ detail: String = "") {
            self.id = id
            self.group = group
            self.title = title
            self.chord = chord
            self.detail = detail
        }
        var lookup: String {
            chord.replacingOccurrences(of: "⌘", with: "command ")
                .replacingOccurrences(of: "⌥", with: "option ")
                .replacingOccurrences(of: "⇧", with: "shift ")
                .replacingOccurrences(of: "⌃", with: "control ")
                .replacingOccurrences(of: "↑", with: "up arrow")
                .replacingOccurrences(of: "↓", with: "down arrow")
                .replacingOccurrences(of: "←", with: "left arrow")
                .replacingOccurrences(of: "→", with: "right arrow")
        }
    }

    // Mirror menu bindings and local event handlers. Do not register shortcuts
    // on Settings controls or override key handling in a different workspace.
    static let shortcuts: [Command] = [
        .init("open", "Home & Files", "Open Files", "⌘O"),
        .init("folder", "Home & Files", "Open Folder", "⌥⌘O"),
        .init("new", "Home & Files", "New Project", "⌘N"),
        .init("project", "Home & Files", "Open Edit Project", "⇧⌘O"),
        .init("home", "Home & Files", "Show or Hide Home", "⇧⌘H"),
        .init("section", "Home & Files", "Previous or Next Home Section", "↑ / ↓"),
        .init("primary", "Home & Files", "Choose Primary Action in Home", "Return"),
        .init("dismiss", "Home & Files", "Cancel Opening or Leave Home", "Esc"),
        .init("play", "Player", "Play or Pause", "Space"),
        .init("file", "Player", "Previous or Next File", "↑ / ↓"),
        .init("seek", "Player", "Skip or Step One Frame", "← / →", "Skip during playback. Pause to step frame by frame."),
        .init("edit", "Player", "Edit Video", "E", "Opens 360° Studio for a supported recording."),
        .init("find", "Player", "Find File", "⌘F"),
        .init("info", "Player", "Show File Information", "⌘I"),
        .init("parent", "Player", "Enclosing Folder", "⌘↑"),
        .init("enter", "Player", "Open Selected Folder", "⌘↓"),
        .init("navigate", "Player", "Go Back or Forward", "⌘[ / ⌘]", "Navigate folder history."),
        .init("png", "Player", "Save Frame as PNG", "⇧⌘S"),
        .init("copy", "Player", "Copy Frame", "⇧⌘C"),
        .init("rotate", "Player", "Rotate Right or Left", "⌘R / ⇧⌘R"),
        .init("mirror", "Player", "Flip Horizontally", "⇧⌘M"),
        .init("zoom", "Player", "Zoom In or Out", "⌘+ / ⌘−"),
        .init("actual", "Player", "Reset Zoom", "⌘0"),
        .init("trash", "Player", "Move to Trash", "⌘Delete", "Moves the file immediately."),
        .init("undo", "Player", "Undo File Move", "⌘Z"),
        .init("grid", "Visual Review", "Open Visual Review", "⇧⌘G"),
        .init("choose", "Visual Review", "Select a Video", "Arrow keys", "The five customizable rating and skip keys also work in the grid."),
        .init("scrub", "Visual Review", "Scrub the Preview", "⇧ + Arrow keys"),
        .init("preview", "Visual Review", "Play or Pause Preview", "Space"),
        .init("watch", "Visual Review", "Open Selection in Player", "Return"),
        .init("gridBack", "Visual Review", "Return to Grid or Leave the Grid", "Esc"),
        .init("dupGroup", "Duplicate Review", "Previous or Next Group", "↑ / ↓"),
        .init("dupSelect", "Duplicate Review", "Select Next or Previous File", "Tab / ⇧Tab"),
        .init("dupPlay", "Duplicate Review", "Play or Pause Comparison", "Space"),
        .init("dupSeek", "Duplicate Review", "Skip or Step One Frame", "← / →", "Hold Shift to skip while paused."),
        .init("dupKeep", "Duplicate Review", "Keep Selected File", "K"),
        .init("dupMark", "Duplicate Review", "Mark Selected File for Removal", "X", "Changes the choice in this group. The file stays in place."),
        .init("dupSkip", "Duplicate Review", "Skip Group", "S"),
        .init("dupConfirm", "Duplicate Review", "Confirm Group", "Return"),
        .init("dupUndo", "Duplicate Review", "Undo Choice or Cleanup", "⌘Z"),
        .init("dupClose", "Duplicate Review", "Cancel or Go Back", "Esc"),
        .init("transport", "Studio", "Play Backward, Pause or Play Forward", "J / K / L"),
        .init("studioSpace", "Studio", "Play or Pause", "Space"),
        .init("studioStep", "Studio", "Step One Frame", "← / →", "In Focus Trim, move the active edge."),
        .init("trim", "Studio", "Switch Edges in Focus Trim", "Tab / ⇧Tab"),
        .init("cut", "Studio", "Previous or Next Cut", "⌥← / ⌥→", "In Precision Edit."),
        .init("match", "Studio", "Match Frame", "F", "In Precision Edit, select one clip with the playhead inside it."),
        .init("range", "Studio", "Set In or Out", "I / O", "Out includes the current frame."),
        .init("mark", "Studio", "Mark Range", "M"),
        .init("split", "Studio", "Split at Playhead", "S"),
        .init("delete", "Studio", "Lift Selection", "Delete", "Leave a gap on the timeline."),
        .init("paste", "Studio", "Copy or Paste Clips", "⌘C / ⌘V"),
        .init("duplicate", "Studio", "Duplicate Clips", "⌘D"),
        .init("adjust", "Studio", "Adjust Inspector Value", "↑ / ↓", "Hold Shift for steps of ten."),
        .init("history", "Studio", "Undo or Redo", "⌘Z / ⇧⌘Z"),
        .init("save", "Studio", "Save or Save As", "⌘S / ⇧⌘S"),
        .init("export", "Studio", "Review Export", "⌘E / ⇧⌘E"),
        .init("leave", "Studio", "Cancel or Leave Current Mode", "Esc"),
        .init("quickPlay", "Quick Edit", "Play or Pause", "Space"),
        .init("quickStep", "Quick Edit", "Step One Frame", "← / →", "In Focus Trim, move the active edge."),
        .init("quickTrim", "Quick Edit", "Switch Trim Edges", "Tab / ⇧Tab"),
        .init("quickSelect", "Quick Edit", "Select Previous or Next Clip", "⌥← / ⌥→"),
        .init("quickMove", "Quick Edit", "Move Clip Earlier or Later", "⇧⌥← / ⇧⌥→"),
        .init("quickRange", "Quick Edit", "Set In or Out", "I / O", "Out is the first frame to exclude."),
        .init("quickMark", "Quick Edit", "Mark Range", "M"),
        .init("quickSplit", "Quick Edit", "Split at Playhead", "S"),
        .init("quickDelete", "Quick Edit", "Cut Selection", "Delete"),
        .init("quickHistory", "Quick Edit", "Undo or Redo", "⌘Z / ⇧⌘Z"),
        .init("quickSave", "Quick Edit", "Save Project or New Revision", "⌘S / ⇧⌘S"),
        .init("quickExport", "Quick Edit", "Save Copy or Open Export Options", "⌘E / ⇧⌘E"),
        .init("quickClose", "Quick Edit", "Cancel or Leave Editor", "Esc"),
        .init("sceneHistory", "Scene Collection", "Undo or Redo", "⌘Z / ⇧⌘Z"),
        .init("scenePlay", "Scene Collection", "Play or Pause", "Space"),
        .init("camera", "360°", "360° View, Dual View, Panorama or Little Planet", "⌘1 / ⌘2 / ⌘3 / ⌘4"),
        .init("bookmark", "360°", "Add Bookmark", "⌘D"),
        .init("cameraRange", "360°", "Set In or Out in 360° Studio", "I / O"),
        .init("cameraPlay", "360°", "Preview Selection in 360° Studio", "Space"),
        .init("cameraStep", "360°", "Step One Frame in 360° Studio", "← / →"),
        .init("cameraSave", "360°", "Save Copy in 360° Studio", "⌘S"),
        .init("settings", "Application", "Open Settings", "⌘,"),
        .init("help", "Application", "Help for This Workspace", "⌘?"),
        .init("licenses", "Application", "Show Licenses in About VideoNest", "⌘L"),
        .init("full", "Application", "Toggle Full Screen", "⌃⌘F"),
        .init("minimize", "Application", "Minimize Window", "⌘M"),
        .init("hide", "Application", "Hide VideoNest or Hide Others", "⌘H / ⌥⌘H"),
        .init("close", "Application", "Close Window", "⌘W"),
        .init("quit", "Application", "Quit VideoNest", "⌘Q"),
        .init("text", "Text Editing", "Cut, Copy or Paste Text", "⌘X / ⌘C / ⌘V"),
        .init("select", "Text Editing", "Select All Text", "⌘A")
    ]
}

private struct KeyControl65: View {
    let action: SettingsKeys65.Action
    let key: String
    @State private var problem: String?
    @State private var pendingTrash: String?
    @State private var revision = 0

    var body: some View {
        HStack(spacing: 8) {
            ArchiveKeyRecorder(key: Binding(get: { key }, set: { next in
                revision += 1
                if action.review == .trash && !next.isEmpty && next != key { pendingTrash = next }
                else { change(next) }
            }))
            .frame(width: 116)
            .id(revision)
            .help("Click, then press one key without modifiers. Esc cancels.")
            Button { change("") } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
                .disabled(key.isEmpty)
                .help("Unassign " + action.title)
                .accessibilityLabel("Unassign " + action.title)
        }
        .alert("Shortcut unavailable", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
        .confirmationDialog("Use one key to move a video to the Trash?", isPresented: Binding(
            get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }),
            titleVisibility: .visible, presenting: pendingTrash) { value in
                Button("Assign " + ArchiveShortcut.label(for: value), role: .destructive) { change(value) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("In Review, this key moves the file immediately. Use Remove Later to mark it for review.")
            }
    }

    private func change(_ value: String) {
        problem = SettingsKeys65.change(action, to: value)
    }
}
