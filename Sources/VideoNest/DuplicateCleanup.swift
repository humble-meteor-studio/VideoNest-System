// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum DuplicateCleanup {
    typealias Item = (file: DuplicateFile, keeper: DuplicateFile, exact: Bool)

    struct Result: Sendable {
        let url: URL
        let message: String
        let moved: Bool
        let skipped: Bool
        let notProcessed: Bool
        let canUndo: Bool

        init(_ url: URL, _ message: String, moved: Bool = false, skipped: Bool = false,
             notProcessed: Bool = false, canUndo: Bool = false) {
            self.url = url
            self.message = message
            self.moved = moved
            self.skipped = skipped
            self.notProcessed = notProcessed
            self.canUndo = canUndo
        }
    }

    struct Report: Sendable {
        var results = [Result]()
        var moves = [MediaMove]()
    }

    private struct Skip: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    private static func validate(_ item: Item) throws {
        try Task.checkCancellation()
        for file in [item.keeper, item.file] {
            guard MediaQueue.videoExtensions.contains(file.url.pathExtension.lowercased()) else {
                throw Skip("Only ordinary video files can be moved or kept.")
            }
            guard !file.linked else {
                throw Skip("A file has hard links.")
            }
            guard file.parent != nil, file.unchanged else {
                throw Skip("File or folder changed or unavailable: " + file.url.path)
            }
        }
    }

    // One file at a time. Cancellation never discards a completed move or its receipt.
    @concurrent static func perform(_ plan: [Item], archiveFolder: String?,
                                    isKept: @MainActor (URL) -> Bool,
                                    progress: @MainActor (String) -> Void) async -> Report {
        var report = Report()
        let batch = UUID(), date = Date()
        let directory = await ReviewStore.storageDirectory
        let journal: CleanupJournal
        do {
            journal = try CleanupJournal(directory: directory)
        } catch {
            report.results = plan.map { Result($0.file.url, "Could not open move history.", notProcessed: true) }
            return report
        }
        // Protect keepers across groups, including different spellings of the same path.
        let protected = Set(plan.map { $0.keeper.url.standardizedFileURL })
        var identities = Set<MediaIdentity>()
        for url in protected where url.isFileURL {
            if Task.isCancelled { break }
            if let identity = try? MediaIdentity(url) { identities.insert(identity) }
        }
        for (index, item) in plan.enumerated() {
            let url = item.file.url
            do {
                try Task.checkCancellation()
                await progress("Checking \(index + 1) of \(plan.count) · " + url.lastPathComponent)
                try validate(item)
                try SequenceDependencies.shared.check(url)
                let selection = try MediaSelection(url)
                guard !protected.contains(url.standardizedFileURL), !identities.contains(selection.file) else {
                    throw Skip("This file is selected to keep.")
                }
                if item.exact, try !item.file.matches(item.keeper) {
                    throw Skip("The files no longer match byte for byte.")
                }
                guard await !isKept(url) else { throw Skip("Marked Keep or rating unavailable.") }
                try validate(item)
                let folder = archiveFolder.flatMap(MediaArchive.folderName).map {
                    url.deletingLastPathComponent().appendingPathComponent($0, isDirectory: true)
                }
                var receipt = CleanupReceipt(batch: batch, date: date, source: url, expected: selection,
                                             folder: folder, duplicate: true)
                // The archive directory is created and checked before this callback.
                // Keep the keeper and exact-match checks above, and recheck both
                // identities after committing intent, immediately before the move.
                func prepare() throws {
                    try validate(item)
                    if let folder { receipt.destinationFolder = try MediaIdentity(folder, directory: true) }
                    receipt.state = .pending
                    try journal.save([receipt], new: true)
                    if item.file.expectsNoSubtitles == true {
                        let tracks = try ReviewCleanup.Tracks(url.deletingLastPathComponent())
                        guard tracks.tracks(url).isEmpty else {
                            throw Skip("Separate subtitles were added. Scan again before moving this file.")
                        }
                    }
                    try validate(item)
                    try SequenceDependencies.shared.check(url)
                }
                let move: MediaMove
                do {
                    if let archiveFolder {
                        move = try MediaArchive.move(url, toFolderNamed: archiveFolder, includeSubtitles: false,
                                                     expected: selection, validate: prepare)
                    } else {
                        move = try MediaMove.trash(url, expected: selection, validate: prepare)
                    }
                } catch {
                    if receipt.state == .pending, (try? MediaSelection(url)) == selection {
                        receipt.state = .failed
                        receipt.message = error.localizedDescription
                        try journal.save([receipt])
                    }
                    throw error
                }
                if move.isTrash, (try? MediaIdentity(move.destination)) != selection.file {
                    throw MediaMove.MoveError.missingTrashURL
                }
                report.moves.append(move)
                do {
                    try receipt.recordMove(to: move.destination)
                    try journal.save([receipt])
                } catch {
                    report.results.append(Result(url, "Moved. Check History and Finder.", moved: true, canUndo: true))
                    report.results += plan.dropFirst(index + 1).map {
                        Result($0.file.url, "Could not update move history.", notProcessed: true)
                    }
                    break
                }
                let text = move.isTrash ? "Moved to Trash." : "Archived in " + move.folder.path
                report.results.append(Result(url, text, moved: true, canUndo: true))
            } catch is CancellationError {
                report.results += plan[index...].map { Result($0.file.url, "Cancelled.", notProcessed: true) }
                break
            } catch let error as Skip {
                report.results.append(Result(url, error.reason, skipped: true))
            } catch let warning as SequenceDependencies.Warning {
                report.results.append(Result(url, warning.localizedDescription, skipped: true))
            } catch MediaMove.MoveError.missingTrashURL {
                report.results.append(Result(url, MediaMove.MoveError.missingTrashURL.localizedDescription, moved: true))
                report.results += plan.dropFirst(index + 1).map {
                    Result($0.file.url, "Stopped because a prior move requires Finder to restore.", notProcessed: true)
                }
                break
            } catch {
                report.results.append(Result(url, error.localizedDescription))
            }
        }
        return report
    }

    struct Restoration: Sendable {
        var remaining = [MediaMove]()
        var restored = [MediaMove]()
        var errors = [String]()
    }

    @concurrent static func restore(_ moves: [MediaMove]) async -> Restoration {
        var result = Restoration()
        for move in moves.reversed() {
            do {
                guard DuplicateFile(move.destination)?.linked == false else { throw MediaMove.MoveError.changed }
                try move.restore()
                result.restored.append(move)
            } catch {
                result.remaining.append(move)
                result.errors.append(move.source.path + " — " + error.localizedDescription)
            }
        }
        result.remaining.reverse()
        return result
    }
}
