// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// Snapshot captured when the menu opens. A dialog can outlive a file, the
/// current selection, or the whole playback session.
struct VideoFileTarget: Equatable {
    let url: URL
    let selection: MediaSelection
    let session: UUID
}

enum VideoFileAction {
    case rename(String)
    case move(URL)

    enum Failure: LocalizedError {
        case invalidName, sameFolder, differentVolume, busyName

        var errorDescription: String? {
            switch self {
            case .invalidName:
                "Enter a visible file name without slashes, colons or control characters."
            case .sameFolder: "Choose a different destination folder."
            case .differentVolume: "Choose a folder on the same volume. Use Finder to transfer files between volumes."
            case .busyName: "This name is already in use. Choose another name or folder."
            }
        }
    }

    var renames: Bool {
        if case .rename = self { return true }
        return false
    }

    func destination(for file: URL) throws -> URL {
        switch self {
        case .rename(let input):
            let ext = "." + file.pathExtension
            var stem = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if stem.lowercased().hasSuffix(ext.lowercased()) { stem.removeLast(ext.count) }
            guard !stem.isEmpty, !stem.hasPrefix("."), !stem.contains("/"), !stem.contains(":"),
                  stem.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalidName }
            return file.deletingLastPathComponent().appendingPathComponent(stem + ext, isDirectory: false)
        case .move(let folder):
            guard folder.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
            return folder.standardizedFileURL.appendingPathComponent(file.lastPathComponent, isDirectory: false)
        }
    }
}

extension Playback {
    func presentRename(_ target: VideoFileTarget, in window: NSWindow) {
        guard window.attachedSheet == nil, fileActionTarget == target else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Video"
        alert.informativeText = "The .\(target.url.pathExtension) extension stays the same. Separate subtitles keep their names and may need to be renamed in Finder."
        let field = NSTextField(string: target.url.deletingPathExtension().lastPathComponent)
        field.frame.size = NSSize(width: 350, height: 24)
        field.setAccessibilityLabel("New video name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        fileActionPanel = alert.window
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.performFileAction(.rename(field.stringValue), on: target)
        }
    }

    func presentMove(_ target: VideoFileTarget, in window: NSWindow) {
        guard window.attachedSheet == nil, fileActionTarget == target else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = target.url.deletingLastPathComponent()
        panel.message = "Move “\(target.url.lastPathComponent)” to a folder on this volume. Separate subtitles stay in the original folder."
        panel.prompt = "Move"
        fileActionPanel = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            self?.performFileAction(.move(folder), on: target)
        }
    }
}
