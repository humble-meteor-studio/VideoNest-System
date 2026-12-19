// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

/// One writer per editor. A slow disk may coalesce intermediate changes, but
/// the last change never races an older write. Emptying the editor after a
/// crash must not delete recovery files from another session.
@MainActor final class EditDraft {
    struct Revision: Sendable {
        let url: URL
        let identity: MediaSelection

        @concurrent func retire() async throws {
            if (try? MediaSelection(url)) == identity {
                guard unlink(url.path) == 0 || errno == ENOENT else { throw MovieDestination.Failure.save }
            }
        }
    }

    private nonisolated static var root: URL {
        let root = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? URL.applicationSupportDirectory.appendingPathComponent(SystemStorage.folder, isDirectory: true)
        return root.appendingPathComponent("Edit Drafts", isDirectory: true)
    }

    nonisolated static func directory() throws -> URL {
        let folder = root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(folder.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { throw MovieDestination.Failure.save }
        return folder
    }

    nonisolated static func contains(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
    }

    private enum Request {
        case capture(EditProject, @MainActor (String) -> Void)
        case discard
    }
    private var pending: Request?
    private var worker: Task<Void, Never>?
    private(set) var current: Revision?
    private(set) var lastError: String?

    func capture(_ project: EditProject, onError: @escaping @MainActor (String) -> Void) {
        pending = .capture(project, onError)
        start()
    }

    func discard() {
        pending = .discard
        start()
    }

    func flush() async {
        while let task = worker { await task.value }
    }

    private func start() {
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            while let next = pending {
                pending = nil
                let prior = current
                switch next {
                case let .capture(project, onError):
                    do {
                        current = try await project.saveDraft()
                        lastError = nil
                    } catch {
                        let message = "Could not save your recovery draft. Keep Edit open and use Save Project As… to save a copy elsewhere, even if media is offline. " + error.localizedDescription
                        if lastError != message { onError(message) }
                        lastError = message
                        continue
                    }
                case .discard:
                    current = nil
                    lastError = nil
                }
                // Failed cleanup can leave an extra complete revision, never
                // a partial file or a gap before its successor is published.
                try? await prior?.retire()
            }
        }
    }
}
