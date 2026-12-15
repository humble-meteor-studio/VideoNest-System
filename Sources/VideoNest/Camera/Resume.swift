// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import CryptoKit
import Darwin
import Foundation

/// A review checkpoint selects a recording and frame only. It never authorizes a file action.
@MainActor final class ResumeStore {
  private struct Entry: Codable, Equatable {
    let fingerprint: String
    let frame: Int
  }

  private let file: URL?
  private var memory = [String: Entry]()
  private static let unavailable = PreviewError(
    "Cannot update the review position. Check your local Application Support folder.")

  init(directory: URL? = nil) {
    file = directory?.appending(path: "resume-v1.json")
  }

  // Match a local directory across renames without storing its path. A replacement
  // directory at the same path must not inherit the original review position.
  private func key(_ folder: URL) -> String? {
    var s = stat()
    guard folder.isFileURL, fstatat(AT_FDCWD, folder.path, &s, 0) == 0,
      s.st_mode & S_IFMT == S_IFDIR
    else { return nil }
    let identity =
      "\(s.st_dev):\(s.st_ino):\(s.st_birthtimespec.tv_sec):\(s.st_birthtimespec.tv_nsec)"
    return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private func digest(_ value: String) -> Bool {
    value.utf8.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
  }

  private func valid(_ take: Take, in folder: String, frame: Int) -> Bool {
    guard take.playable, take.issue == nil, digest(take.fingerprint),
      frame >= 0, frame < take.count, let master = take.master,
      take.members.contains(master), key(master.deletingLastPathComponent()) == folder
    else { return false }
    return true
  }

  private func read() throws -> [String: Entry] {
    guard let file else { return memory }
    do {
      let entries = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))
      guard
        entries.allSatisfy({
          digest($0.key) && digest($0.value.fingerprint) && $0.value.frame >= 0
        })
      else { throw Self.unavailable }
      return entries
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return [:]
    } catch { throw Self.unavailable }
  }

  private func update(_ id: String, _ entry: Entry?) throws {
    // Re-read before each change to preserve other folders and refuse corrupt data.
    var entries = try read()
    guard entries[id] != entry else { return }
    entries[id] = entry
    guard let file else {
      memory = entries
      return
    }
    do {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    } catch { throw Self.unavailable }
  }

  func save(folder: URL, take: Take, frame: Int) throws {
    guard let id = key(folder), valid(take, in: id, frame: frame) else {
      throw PreviewError("Cannot save the review position. Check both recording files.")
    }
    try update(id, Entry(fingerprint: take.fingerprint, frame: frame))
  }

  func match(folder: URL, takes: [Take]) -> (take: Take, frame: Int)? {
    guard let id = key(folder), let entry = try? read()[id] else { return nil }
    let matches = takes.filter { $0.fingerprint == entry.fingerprint || $0.legacyFingerprint == entry.fingerprint }
    guard matches.count == 1, let take = matches.first,
      valid(take, in: id, frame: entry.frame)
    else { return nil }
    return (take, entry.frame)
  }

  func clear(folder: URL) throws {
    guard let id = key(folder) else { throw PreviewError("The review folder is unavailable.") }
    try update(id, nil)
  }
}
