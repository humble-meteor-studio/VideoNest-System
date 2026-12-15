// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import CryptoKit
import Darwin
import Foundation

/// Read a single snapshot of the old Preview positions. Never write to the source profile.
struct PreviewPositions {
  struct Entry: Decodable {
    let fingerprint: String
    let frame: Int
  }

  let entries: [String: Entry]

  init(file: URL) throws {
    let rows = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))
    guard rows.allSatisfy({ Self.digest($0.key) && Self.digest($0.value.fingerprint) && $0.value.frame >= 0 })
    else { throw PreviewError("Cannot read the Preview review positions.") }
    entries = rows
  }

  // Match a local directory across renames without storing its path. A replacement
  // directory at the same path must not inherit the original review position.
  static func key(_ folder: URL) -> String? {
    var s = stat()
    guard folder.isFileURL, fstatat(AT_FDCWD, folder.path, &s, 0) == 0,
      s.st_mode & S_IFMT == S_IFDIR
    else { return nil }
    let identity =
      "\(s.st_dev):\(s.st_ino):\(s.st_birthtimespec.tv_sec):\(s.st_birthtimespec.tv_nsec)"
    return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static func digest(_ value: String) -> Bool {
    value.utf8.count == 64 && value.allSatisfy { $0.isASCII && $0.isHexDigit }
  }

  static func valid(_ take: Take, in folder: String, frame: Int) -> Bool {
    guard take.playable, take.issue == nil, digest(take.fingerprint),
      frame >= 0, frame < take.count, let master = take.master,
      take.members.contains(master), key(master.deletingLastPathComponent()) == folder
    else { return false }
    return true
  }

  func matches(_ take: Take, folderID: String) -> Bool {
    guard let entry = entries[folderID],
      take.fingerprint == entry.fingerprint || take.legacyFingerprint == entry.fingerprint
    else { return false }
    return Self.valid(take, in: folderID, frame: entry.frame)
  }
}
