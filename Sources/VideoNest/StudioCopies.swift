// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import AppKit

/// Studio documents must never reference Quick Edit's temporary rendition.
/// Reuse its strict, all-tracks preparation and persist into a user-chosen folder.
enum StudioCopies {
    static func candidate(_ url: URL) -> Bool {
        url.isFileURL && EditMedia.compatibilityExtensions.contains(url.pathExtension.lowercased())
    }

    /// A newly copied file can still acquire metadata before the first read.
    /// Wait once per batch, before taking the edit stamps. Never bypass the
    /// normal identity checks while reading, and never retry a changed export.
    @concurrent static func settle(_ files: Set<URL>) async throws {
        guard !files.isEmpty else { return }
        var originals = [URL: MediaIdentity]()
        let now = Date().timeIntervalSince1970
        for url in files {
            try Task.checkCancellation()
            guard let stamp = NLEImport.identity(url), stamp.count == 5,
                  now - Double(stamp[3]) - Double(stamp[4]) / 1e9 < 1,
                  let id = try? MediaIdentity(url) else { continue }
            originals[url] = id
        }
        guard !originals.isEmpty else { return }
        try await Task.sleep(for: .milliseconds(850))
        for (url, id) in originals where (try? MediaIdentity(url)) != id {
            throw NLEImport.Failure.changed
        }
    }

    @MainActor static func folder(for count: Int) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Save Studio Media"
        panel.prompt = "Prepare Copies"
        panel.message = "Choose a folder for \(count) compatible media \(count == 1 ? "copy" : "copies"). Studio will use the new files. Keep them with the project. Completed copies stay here even if you cancel the edit. Originals stay untouched."
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor static func prepare(_ original: URL, in folder: URL) async throws -> NLESource {
        guard candidate(original), let originalStamp = NLEImport.identity(original), folder.isFileURL else {
            throw NLEImport.Failure.invalidMedia
        }
        let editor = EditMedia()
        let temporary = try await editor.prepare(original)
        try editor.checkSources()
        let copy = try await persist(temporary, original: original, stamp: originalStamp, folder: folder)
        // Keep ownership of the private rendition until the worker finishes.
        withExtendedLifetime(editor) {}
        return copy
    }

    @concurrent private static func persist(_ input: URL, original: URL, stamp: [Int64], folder: URL) async throws -> NLESource {
        try Task.checkCancellation()
        let ext = input.pathExtension.lowercased()
        guard ["mov", "mp4"].contains(ext), let before = try? MediaIdentity(input) else { throw NLEImport.Failure.invalidMedia }
        let stem = original.deletingPathExtension().lastPathComponent
        let name = String(stem.prefix(40)).utf8.count > 180 ? "Clip" : String(stem.prefix(40))
        let output = folder.appendingPathComponent("\(name) – Studio \(UUID().uuidString.prefix(8)).\(ext)")
        let file = try MovieDestination(output, extension: ext)
        try FileManager.default.copyItem(at: input, to: file.temporary)
        try file.seal()
        var indexed = try await NLEImport.scan(file.temporary)
        guard indexed.audioOnly != true, indexed.isStill != true, !indexed.presentationTimes.isEmpty,
              (try? MediaIdentity(input)) == before, NLEImport.identity(original) == stamp else { throw NLEImport.Failure.changed }
        try file.publish()
        indexed.url = output
        try await NLEMedia.verify(indexed)
        return indexed
    }
}
