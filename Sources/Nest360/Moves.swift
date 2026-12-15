// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

private struct MoveFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
  static let changed = MoveFailure(
    "The recording or folder changed. Check its files and try again.")
  static let conflict = MoveFailure(
    "Another file for this recording already exists at the destination. Nothing will be replaced.")
  static func system() -> MoveFailure {
    MoveFailure(
      "Cannot move the recording. " + String(cString: strerror(errno))
        + ". Check the volume and folder permissions.")
  }
}

// Track the entity, not just its name. Renaming changes ctime and the parent
// folder's timestamps. Only compare ctime across the preflight validation.
private struct MoveID: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let birth: Int
  let birthNS: Int
  let bytes: off_t
  let modified: Int
  let modifiedNS: Int
  init(_ s: stat, folder: Bool = false) throws {
    guard
      folder
        ? s.st_mode & S_IFMT == S_IFDIR
        : (s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 && s.st_size > 0)
    else { throw MoveFailure.changed }
    device = s.st_dev
    inode = s.st_ino
    birth = s.st_birthtimespec.tv_sec
    birthNS = s.st_birthtimespec.tv_nsec
    bytes = folder ? 0 : s.st_size
    modified = folder ? 0 : s.st_mtimespec.tv_sec
    modifiedNS = folder ? 0 : s.st_mtimespec.tv_nsec
  }
}

private final class MoveFolder {
  let url: URL
  let fd: Int32
  let id: MoveID
  init(_ url: URL) throws {
    self.url = url
    guard url.isFileURL else { throw MoveFailure.changed }
    let handle = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard handle >= 0 else { throw MoveFailure.system() }
    do {
      var s = stat()
      guard fstat(handle, &s) == 0 else { throw MoveFailure.system() }
      id = try MoveID(s, folder: true)
      fd = handle
    } catch {
      close(handle)
      throw error
    }
  }
  deinit { close(fd) }
  func verify() throws {
    guard try MoveFolder(url).id == id else { throw MoveFailure.changed }
  }
  func read(_ name: String) throws -> stat {
    var s = stat()
    guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { throw MoveFailure.system() }
    return s
  }
  func checkGroup(_ key: String, names: [String]) throws {
    try verify()
    let found = try FileManager.default.contentsOfDirectory(atPath: url.path).filter {
      TakeScan.candidateID($0) == key
    }
    guard Set(found) == Set(names) else {
      throw names.isEmpty ? MoveFailure.conflict : MoveFailure.changed
    }
    try verify()
  }
  func child(_ name: String, unique: Bool) throws -> MoveFolder {
    try verify()
    if mkdirat(fd, name, 0o700) != 0 && (unique || errno != EEXIST) { throw MoveFailure.system() }
    let result = try MoveFolder(url.appendingPathComponent(name, isDirectory: true))
    guard result.id.device == id.device, try MoveID(read(name), folder: true) == result.id else {
      throw MoveFailure.changed
    }
    try verify()
    return result
  }
  func removeIfEmpty() {
    // Only the private, uniquely named Trash wrapper. Never recursively delete.
    let name = url.lastPathComponent
    guard let parent = try? MoveFolder(url.deletingLastPathComponent()),
      (try? MoveID(parent.read(name), folder: true)) == id
    else { return }
    _ = unlinkat(parent.fd, name, AT_REMOVEDIR)
  }
}

struct MoveSnapshot: Sendable, Equatable {
  fileprivate let folder: MoveID
  fileprivate let ids: [MoveID]
  fileprivate let key: String
  private let paths: [String]
  private let changes: [Int]
  init(_ files: [URL]) throws {
    guard (2...3).contains(files.count), let first = files.first,
      let key = TakeScan.candidateID(first.lastPathComponent),
      Set(files.map(\.lastPathComponent)).count == files.count
    else { throw MoveFailure.changed }
    let dir = try MoveFolder(first.deletingLastPathComponent())
    var identities = [MoveID]()
    var times = [Int]()
    for file in files {
      guard file.isFileURL, file.deletingLastPathComponent().path == dir.url.path,
        TakeScan.candidateID(file.lastPathComponent) == key
      else { throw MoveFailure.changed }
      let s = try dir.read(file.lastPathComponent)
      let id = try MoveID(s)
      guard id.device == dir.id.device else { throw MoveFailure.changed }
      identities.append(id)
      times += [s.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec]
    }
    self.key = key
    folder = dir.id
    ids = identities
    paths = files.map(\.path)
    changes = times
  }
}

public struct MoveReceipt: Sendable {
  public let originals: [URL]
  public let destinations: [URL]
  fileprivate let source: MoveSnapshot
  fileprivate let target: MoveID
  fileprivate let trash: Bool
  fileprivate var take: Take?
}

/// Single in-flight transaction per profile. Never replay a file action
/// automatically after a crash. Only display the two possible paths for each part.
struct MoveJournal: Sendable {
  let directory: URL
  private var file: URL { directory.appendingPathComponent("pending-move.txt") }

  func begin(from: URL, to: URL, names: [String]) throws -> FileHandle {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let fd = open(
      file.path, O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600
    )
    guard fd >= 0 else {
      throw MoveFailure(
        "Cannot create the recovery note. Finish any previous move or restart VideoNest to check an interrupted move."
      )
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
      let text = names.map {
        from.appendingPathComponent($0).path + "\n→ " + to.appendingPathComponent($0).path
      }.joined(separator: "\n\n")
      try handle.write(contentsOf: Data(text.utf8))
      try handle.synchronize()
      return handle
    } catch {
      finish(handle)
      throw error
    }
  }

  private func lockedNote() -> FileHandle? {
    let fd = open(file.path, O_RDONLY | O_NONBLOCK | O_EXLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else {
      close(fd)
      return nil
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }
  private func text(_ handle: FileHandle) -> String {
    let data = (try? handle.read(upToCount: 65536)) ?? Data()
    return data.isEmpty
      ? "The recovery note is incomplete. Check your last recording folder."
      : String(decoding: data, as: UTF8.self)
  }
  func pending() -> String? {
    guard let handle = lockedNote() else { return nil }
    defer { try? handle.close() }
    return text(handle)
  }
  func acknowledge(_ expected: String) {
    guard let handle = lockedNote() else { return }
    defer { try? handle.close() }
    if text(handle) == expected { finish(handle) }
  }
  func record(_ handle: FileHandle, moved name: String) throws {
    try handle.write(contentsOf: Data(("\nMoved: " + name).utf8))
    try handle.synchronize()
  }

  func finish(_ handle: FileHandle) {
    var a = stat()
    var b = stat()
    if fstat(handle.fileDescriptor, &a) == 0, lstat(file.path, &b) == 0, a.st_dev == b.st_dev,
      a.st_ino == b.st_ino
    {
      _ = unlink(file.path)
    }
  }
}

actor GroupMover {
  private let journal: MoveJournal?
  init(journal: MoveJournal? = nil) { self.journal = journal }
  #if MOVE_TEST
    private var trashRoot: URL?
    private var beforeRename: (@Sendable (Int) throws -> Void)?
    func configure(root: URL, hook: (@Sendable (Int) throws -> Void)? = nil) {
      trashRoot = root
      beforeRename = hook
    }
  #endif

  // Check access without creating or enumerating the user's Trash. A blind
  // transfer would leave us unable to validate the result or undo the move.
  private func recycleBin(for source: MoveFolder) throws -> MoveFolder {
    let unavailable = MoveFailure(
      "VideoNest cannot verify and restore files in this volume’s Trash. Use Archive or Remove Later instead."
    )
    #if MOVE_TEST
      guard let root = trashRoot else { throw unavailable }
    #else
      guard
        let root = try? FileManager.default.url(
          for: .trashDirectory, in: .userDomainMask,
          appropriateFor: source.url, create: false)
      else { throw unavailable }
    #endif
    guard let bin = try? MoveFolder(root), bin.id.device == source.id.device,
      bin.id != source.id, faccessat(bin.fd, ".", W_OK | X_OK, 0) == 0
    else { throw unavailable }
    return bin
  }

  func canUseTrash(for file: URL) -> Bool {
    guard let source = try? MoveFolder(file.deletingLastPathComponent()) else { return false }
    return (try? recycleBin(for: source)) != nil
  }

  func move(_ files: [URL], trash: Bool, expected: MoveSnapshot, archiveName: String = "archive",
            request: RecordingMoves.Request? = nil)
    throws -> MoveReceipt
  {
    try Task.checkCancellation()
    guard try MoveSnapshot(files) == expected else { throw MoveFailure.changed }
    let source = try MoveFolder(files[0].deletingLastPathComponent())
    guard source.id == expected.folder else { throw MoveFailure.changed }
    let target: MoveFolder
    if trash {
      let bin = try recycleBin(for: source)
      if let request {
        guard request.parent == bin.id else { throw MoveFailure.changed }
      }
      let wrapper = request?.destination.lastPathComponent ?? ("VideoNest 360 " + UUID().uuidString)
      target = try bin.child(wrapper, unique: true)
    } else {
      guard !archiveName.isEmpty, !archiveName.hasPrefix("."), archiveName.utf8.count <= 255,
        archiveName.rangeOfCharacter(
          from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil,
        archiveName.trimmingCharacters(in: .whitespacesAndNewlines) == archiveName,
        source.url.lastPathComponent.caseInsensitiveCompare(archiveName) != .orderedSame
      else {
        throw MoveFailure(
          "Choose a different archive folder name. Only a single subfolder is allowed.")
      }
      if let request, let existing = request.parent {
        target = try MoveFolder(request.destination)
        guard existing.device == source.id.device, existing == target.id else { throw MoveFailure.changed }
      } else {
        target = try source.child(archiveName, unique: request != nil)
      }
    }
    do {
      let receipt = MoveReceipt(
        originals: files,
        destinations: files.map { target.url.appendingPathComponent($0.lastPathComponent) },
        source: expected, target: target.id, trash: trash, take: request?.take)
      try transfer(receipt, from: source, to: target)
      return receipt
    } catch {
      if trash { target.removeIfEmpty() }
      throw error
    }
  }

  @discardableResult
  func undo(_ receipt: MoveReceipt) throws -> Take? {
    let source = try MoveFolder(receipt.destinations[0].deletingLastPathComponent())
    let target = try MoveFolder(receipt.originals[0].deletingLastPathComponent())
    guard source.id == receipt.target, target.id == receipt.source.folder else {
      throw MoveFailure.changed
    }
    var restored: Take?
    try transfer(receipt, from: source, to: target) {
      if let take = receipt.take { restored = try TakeScan.refreshedAfterUndo(take) }
    }
    if receipt.trash { source.removeIfEmpty() }
    return restored
  }

  private func transfer(_ receipt: MoveReceipt, from source: MoveFolder, to target: MoveFolder,
                        verify: () throws -> Void = {})
    throws
  {
    let names = receipt.originals.map(\.lastPathComponent)
    let ids = receipt.source.ids
    let key = receipt.source.key
    try source.checkGroup(key, names: names)
    try target.checkGroup(key, names: [])
    // Hold each original open until commit or rollback. The locks are advisory.
    // Recheck identity and size/timestamps even when all locks succeeded.
    var locks = [Int32]()
    defer { for fd in locks { close(fd) } }
    for i in names.indices {
      guard try MoveID(source.read(names[i])) == ids[i] else { throw MoveFailure.changed }
      let fd = openat(source.fd, names[i], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else { throw MoveFailure.system() }
      locks.append(fd)
      guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
        throw MoveFailure(
          "Cannot lock all recording files. Wait for copying or editing to finish and try again.")
      }
      var s = stat()
      guard fstat(fd, &s) == 0, try MoveID(s) == ids[i] else { throw MoveFailure.changed }
    }
    func relocate(_ i: Int, _ a: MoveFolder, _ b: MoveFolder) throws {
      try a.verify()
      try b.verify()
      guard try MoveID(a.read(names[i])) == ids[i] else { throw MoveFailure.changed }
      guard renameatx_np(a.fd, names[i], b.fd, names[i], UInt32(RENAME_EXCL)) == 0 else {
        if errno == EEXIST { throw MoveFailure.conflict }
        throw MoveFailure.system()
      }
    }
    let note = try journal?.begin(from: source.url, to: target.url, names: names)
    var resolved = true
    defer {
      if let note {
        if resolved { journal?.finish(note) }
        try? note.close()
      }
    }
    var done = [Int]()
    do {
      for i in names.indices {
        #if MOVE_TEST
          try beforeRename?(i)
        #endif
        try Task.checkCancellation()
        try source.checkGroup(key, names: Array(names[i...]))
        try target.checkGroup(key, names: Array(names[..<i]))
        try relocate(i, source, target)
        done.append(i)
        if let note { try journal?.record(note, moved: names[i]) }
        guard try MoveID(target.read(names[i])) == ids[i] else { throw MoveFailure.changed }
      }
      try source.checkGroup(key, names: [])
      try target.checkGroup(key, names: names)
      for i in names.indices {
        guard try MoveID(target.read(names[i])) == ids[i] else { throw MoveFailure.changed }
      }
      try verify()
      try Task.checkCancellation()
    } catch {
      // Ignore cancellation while rolling back. Never move a replacement file.
      for i in done.reversed() { try? relocate(i, target, source) }
      if !done.isEmpty {
        var complete = true
        let paths = names.indices.map { i in
          let a = source.url.appendingPathComponent(names[i]).path
          let b = target.url.appendingPathComponent(names[i]).path
          if (try? source.verify()) != nil, (try? MoveID(source.read(names[i]))) == ids[i] {
            return a
          }
          complete = false
          if (try? target.verify()) != nil, (try? MoveID(target.read(names[i]))) == ids[i] {
            return b
          }
          return "Unverified. Check both:\n\(a)\n\(b)"
        }
        if !complete {
          resolved = false
          throw MoveFailure(
            "Recovery incomplete. Reconnect the volume if needed. Check each file in Finder before continuing.\n"
              + paths.joined(separator: "\n"))
        }
      }
      throw error
    }
  }
}

/// Captures exactly what the user sees, then binds the commit and undo to those files.
public struct RecordingMoves: Sendable {
  public struct Request: Sendable {
    public let take: Take
    public let trash: Bool
    public let archiveName: String
    public let destination: URL
    fileprivate let parent: MoveID?
    fileprivate let snapshot: MoveSnapshot

    public var message: String {
      let bytes = snapshot.ids.reduce(Int64.zero) { $0 + $1.bytes }
      let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
      return "Move the entire recording (\(take.members.count) files, \(size))?\n\n"
        + take.members.map(\.lastPathComponent).joined(separator: "\n")
        + "\n\nFrom: " + (take.master?.deletingLastPathComponent().path ?? "")
        + "\nTo: " + destination.path
    }
  }

  private let journal: MoveJournal
  private let mover: GroupMover
  private let legacy: URL?

  public init(directory: URL, legacy: URL?) {
    journal = MoveJournal(directory: directory)
    mover = GroupMover(journal: journal)
    self.legacy = legacy
  }
  public var pending: String? { journal.pending() }
  public func acknowledge(_ note: String) { journal.acknowledge(note) }

  public func canTrash(_ take: Take) async -> Bool {
    guard let master = take.master, TakeScan.stillCurrent(take) else { return false }
    return await mover.canUseTrash(for: master)
  }

  private func checkRecovery() throws {
    if let note = pending {
      throw MoveFailure("A move needs your attention. Check each file before continuing.\n\n" + note)
    }
    if let legacy, FileManager.default.fileExists(atPath: legacy.appending(path: "pending-move.txt").path) {
      throw MoveFailure("A 360° Preview move may be incomplete. Verify and resolve it in Preview before moving recordings.")
    }
  }

  public func prepare(_ take: Take, trash: Bool, archiveName: String) throws -> Request {
    try checkRecovery()
    guard take.playable, take.issue == nil, let master = take.master,
          TakeScan.stillCurrent(take) else { throw MoveFailure.changed }
    let snapshot = try MoveSnapshot(take.members)
    let source = try MoveFolder(master.deletingLastPathComponent())
    try source.checkGroup(take.id, names: take.members.map(\.lastPathComponent))
    let destination: URL
    let parent: MoveID?
    if trash {
      guard let url = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                  appropriateFor: source.url, create: false),
            let bin = try? MoveFolder(url), bin.id.device == source.id.device, bin.id != source.id,
            faccessat(bin.fd, ".", W_OK | X_OK, 0) == 0 else {
        throw MoveFailure("This Trash cannot be verified. Use Archive or Remove Later instead.")
      }
      parent = bin.id
      destination = url.appendingPathComponent("VideoNest 360 " + UUID().uuidString, isDirectory: true)
    } else {
      guard !archiveName.isEmpty, !archiveName.hasPrefix("."), archiveName.utf8.count <= 255,
            archiveName.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil,
            archiveName.trimmingCharacters(in: .whitespacesAndNewlines) == archiveName,
            source.url.lastPathComponent.caseInsensitiveCompare(archiveName) != .orderedSame else {
        throw MoveFailure("Choose a different archive folder name. Only a single subfolder is allowed.")
      }
      destination = source.url.appendingPathComponent(archiveName, isDirectory: true)
      var current = stat()
      if lstat(destination.path, &current) == 0 {
        let target = try MoveFolder(destination)
        guard target.id.device == source.id.device else { throw MoveFailure.changed }
        try target.checkGroup(take.id, names: [])
        parent = target.id
      } else {
        guard errno == ENOENT else { throw MoveFailure.system() }
        parent = nil
      }
    }
    return Request(take: take, trash: trash, archiveName: archiveName, destination: destination,
                   parent: parent, snapshot: snapshot)
  }

  public func perform(_ request: Request) async throws -> MoveReceipt {
    try checkRecovery()
    try await TakeScan.revalidate(request.take)
    return try await mover.move(request.take.members, trash: request.trash, expected: request.snapshot,
                                archiveName: request.archiveName, request: request)
  }

  public func undo(_ receipt: MoveReceipt) async throws -> Take {
    try checkRecovery()
    guard receipt.take != nil, let take = try await mover.undo(receipt) else { throw MoveFailure.changed }
    return take
  }
}
