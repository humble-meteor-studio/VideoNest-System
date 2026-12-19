// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// AVFoundation creates its own output files. Stage one in a private folder
/// on the destination volume, then publish the verified inode exclusively.
final class MovieDestination {
  enum Failure: LocalizedError {
    case save, changed, exists
    var errorDescription: String? {
      switch self {
      case .save: "Check folder permissions, available space and the file extension."
      case .changed: "The temporary copy changed during verification. Try saving again."
      case .exists: "A file already exists there. Choose another name."
      }
    }
  }

  let temporary: URL
  private let dir: Int32
  private let stage: Int32
  private let name: String
  private let temp: String
  private let leaf: String
  private var verified: stat?
  private var published = false

  init(_ destination: URL, extension ext: String) throws {
    let name = destination.lastPathComponent
    guard destination.isFileURL, destination.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
      !destination.hasDirectoryPath, !destination.path.utf8.contains(0), !name.contains("/"),
      destination.pathExtension.lowercased() == ext
    else { throw Failure.save }
    let folder = destination.deletingLastPathComponent()
    let dir = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
    guard dir >= 0 else { throw Failure.save }
    let temp = ".videonest-\(UUID().uuidString)"
    do {
      var st = stat()
      guard fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) != 0 else { throw Failure.exists }
      guard errno == ENOENT, mkdirat(dir, temp, 0o700) == 0 else { throw Failure.save }
      let stage = openat(dir, temp, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
      guard stage >= 0 else {
        unlinkat(dir, temp, AT_REMOVEDIR)
        throw Failure.save
      }
      self.dir = dir
      self.stage = stage
    } catch {
      close(dir)
      throw error
    }
    self.temp = temp
    self.name = name
    leaf = "copy." + ext
    temporary = folder.appendingPathComponent(temp).appendingPathComponent(leaf)
  }

  deinit {
    if !published { unlinkat(stage, leaf, 0) }
    close(stage)
    unlinkat(dir, temp, AT_REMOVEDIR)
    close(dir)
  }

  private func inspect() throws -> stat {
    var st = stat(), path = stat()
    guard fstatat(stage, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0,
      st.st_mode & S_IFMT == S_IFREG, st.st_size > 0, st.st_nlink == 1,
      lstat(temporary.path, &path) == 0, st.st_dev == path.st_dev, st.st_ino == path.st_ino
    else { throw Failure.changed }
    return st
  }

  func seal() throws {
    verified = try inspect()
  }

  func publish() throws {
    try Task.checkCancellation()
    let st = try inspect()
    guard let prior = verified, st.st_dev == prior.st_dev, st.st_ino == prior.st_ino,
      st.st_size == prior.st_size, st.st_mtimespec.tv_sec == prior.st_mtimespec.tv_sec,
      st.st_mtimespec.tv_nsec == prior.st_mtimespec.tv_nsec,
      st.st_birthtimespec.tv_sec == prior.st_birthtimespec.tv_sec,
      st.st_birthtimespec.tv_nsec == prior.st_birthtimespec.tv_nsec
    else { throw Failure.changed }
    guard renameatx_np(stage, leaf, dir, name, UInt32(RENAME_EXCL)) == 0 else {
      throw errno == EEXIST ? Failure.exists : Failure.save
    }
    published = true
  }
}
