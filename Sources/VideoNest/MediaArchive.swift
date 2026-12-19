// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum MediaArchive {
    enum MoveError: LocalizedError {
        case invalidFolderName, destinationIsNotFolder, sourceIsSymbolicLink

        var errorDescription: String? {
            switch self {
            case .invalidFolderName: "Enter a single folder name in Settings."
            case .destinationIsNotFolder: "The archive destination must be a folder next to the video."
            case .sourceIsSymbolicLink: "Open the original video to archive it."
            }
        }
    }

    static func folderName(_ value: String) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..",
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\0")) == nil else { return nil }
        return name
    }

    static func move(_ source: URL, toFolderNamed value: String, includeSubtitles: Bool = false,
                     expected: MediaSelection? = nil, validate: () throws -> Void = {}) throws -> MediaMove {
        guard let name = folderName(value) else { throw MoveError.invalidFolderName }
        let sourceValues = try source.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard sourceValues.isSymbolicLink != true else { throw MoveError.sourceIsSymbolicLink }
        let selection = try MediaSelection(source)
        if let expected, selection != expected { throw MediaMove.MoveError.changed }
        try SequenceDependencies.shared.check(source)

        let folder = source.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch CocoaError.fileWriteFileExists {
            // Validate an existing destination before allowing the move.
        }
        let destination = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard destination.isDirectory == true, destination.isSymbolicLink != true else {
            throw MoveError.destinationIsNotFolder
        }
        let subtitles = includeSubtitles ? try unambiguousSubtitles(for: source) : []
        return try MediaMove.archive(source, subtitles: subtitles, into: folder, expected: selection, validate: validate)
    }

    static func unambiguousSubtitles(for source: URL) throws -> [URL] {
        let tracks = SubtitleTrack.alongside(source)
        guard !tracks.isEmpty else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: source.deletingLastPathComponent(),
                                                                 includingPropertiesForKeys: nil)
        let others = files.filter {
            $0.lastPathComponent != source.lastPathComponent && MediaQueue.supportedExtensions.contains($0.pathExtension.lowercased())
        }.map { $0.deletingPathExtension().lastPathComponent.lowercased() }
        return tracks.map(\.url).filter { track in
            let stem = track.deletingPathExtension().lastPathComponent.lowercased()
            return !others.contains { stem == $0 || stem.hasPrefix($0 + ".") }
        }
    }
}
