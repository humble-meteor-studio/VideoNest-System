// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Foundation

/// Create old Preview fixtures only in the isolated test profile.
@MainActor final class ResumeStore {
  private struct Entry: Codable, Equatable {
    let fingerprint: String
    let frame: Int
  }

  private let file: URL

  init(directory: URL) {
    file = directory.appending(path: "resume-v1.json")
  }

  private func update(_ id: String, _ entry: Entry?) throws {
    var entries = [String: Entry]()
    if FileManager.default.fileExists(atPath: file.path) {
      entries = try PreviewPositions(file: file).entries.mapValues {
        Entry(fingerprint: $0.fingerprint, frame: $0.frame)
      }
    }
    entries[id] = entry
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(entries).write(to: file, options: .atomic)
  }

  func save(folder: URL, take: Take, frame: Int) throws {
    guard let id = PreviewPositions.key(folder), PreviewPositions.valid(take, in: id, frame: frame) else {
      throw PreviewError("Cannot save the review position. Check both recording files.")
    }
    try update(id, Entry(fingerprint: take.fingerprint, frame: frame))
  }

  func match(folder: URL, takes: [Take]) -> (take: Take, frame: Int)? {
    guard let id = PreviewPositions.key(folder) else { return nil }
    guard let snapshot = try? PreviewPositions(file: file), let entry = snapshot.entries[id] else { return nil }
    let matches = takes.filter { snapshot.matches($0, folderID: id) }
    guard matches.count == 1, let take = matches.first else { return nil }
    return (take, entry.frame)
  }

  func clear(folder: URL) throws {
    guard let id = PreviewPositions.key(folder) else { throw PreviewError("The review folder is unavailable.") }
    try update(id, nil)
  }
}
