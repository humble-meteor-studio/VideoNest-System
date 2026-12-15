// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

@main struct MoveCheck {
  private struct TrashUnavailable: Error {}
  static func main() async {
    do {
      try await check()
      print("PASS")
    } catch is TrashUnavailable { exit(2) } catch {
      print("FAIL", error.localizedDescription)
      exit(1)
    }
  }
  static func check() async throws {
    let fm = FileManager.default
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(
      "VideoNest-test-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: base) }
    let files = [
      "VID_20000101_010203_00_000.insv", "VID_20000101_010203_10_000.insv",
      "LRV_20000101_010203_11_000.insv",
    ].map { base.appendingPathComponent($0) }
    let journal = MoveJournal(directory: base.appendingPathComponent("notes"))
    let mover = GroupMover(journal: journal)
    let interruption = try journal.begin(
      from: base, to: base.appendingPathComponent("archive"), names: files.map(\.lastPathComponent))
    precondition(journal.pending() == nil)
    try interruption.close()
    let recovered = journal.pending()!
    precondition(files.allSatisfy { recovered.contains($0.path) })
    journal.acknowledge(recovered)
    precondition(journal.pending() == nil)
    print("Interrupted session reported possible paths and acknowledged")
    func checksums(_ items: [URL]) throws -> [SHA256.Digest] {
      try items.map { SHA256.hash(data: try Data(contentsOf: $0)) }
    }
    for (i, u) in files.enumerated() {
      try Data(repeating: UInt8(10 + i), count: 16384 + i).write(
        to: u, options: .withoutOverwriting)
    }
    let hashes = try checksums(files)
    func verify(_ urls: [URL]) throws {
      let actual = try checksums(urls)
      precondition(actual == Array(hashes.prefix(urls.count)))
    }
    func archive() async throws -> MoveReceipt {
      try await mover.move(files, trash: false, expected: MoveSnapshot(files))
    }
    #if MOVE_TEST
      let bin = base.appendingPathComponent("mock-bin", isDirectory: true)
      try fm.createDirectory(at: bin, withIntermediateDirectories: false)
      let disabled = await mover.canUseTrash(for: files[0])
      precondition(!disabled)
      await mover.configure(root: bin)
      let enabled = await mover.canUseTrash(for: files[0])
      precondition(enabled)
    #elseif NATIVE_TRASH_TEST
      if !(await mover.canUseTrash(for: files[0])) {
        do {
          _ = try await mover.move(files, trash: true, expected: MoveSnapshot(files))
          preconditionFailure("Inaccessible Trash unexpectedly accepted")
        } catch {
          try verify(files)
          print(
            "Native Trash disabled. All synthetic originals unchanged.", error.localizedDescription)
          throw TrashUnavailable()
        }
      }
    #else
      #error(
        "Compile with MOVE_TEST for isolated tests, or NATIVE_TRASH_TEST for an explicit local Trash probe"
      )

    #endif
    let discarded = try await mover.move(files, trash: true, expected: MoveSnapshot(files))
    try verify(discarded.destinations)
    precondition(!files.contains { fm.fileExists(atPath: $0.path) })
    try await mover.undo(discarded)
    try verify(files)
    precondition(!fm.fileExists(atPath: discarded.destinations[0].deletingLastPathComponent().path))
    print("Trash + Undo · hashes match · no remaining wrapper")
    #if MOVE_TEST
      @discardableResult func reject(_ action: () async throws -> Void) async -> String {
        do {
          try await action()
          preconditionFailure("unsafe move accepted")
        } catch { return error.localizedDescription }
      }
      let archiveFolder = base.appendingPathComponent("archive", isDirectory: true)
      let target = files.map { archiveFolder.appendingPathComponent($0.lastPathComponent) }
      let conflict = Data("other".utf8)
      let writer = open(files[2].path, O_RDWR | O_EXLOCK | O_NONBLOCK)
      precondition(writer >= 0)
      await reject { _ = try await archive() }
      close(writer)
      try verify(files)
      let initial = try await archive()
      let editing = open(target[0].path, O_RDWR | O_EXLOCK | O_NONBLOCK)
      precondition(editing >= 0)
      await reject { try await mover.undo(initial) }
      close(editing)
      print("Active writer blocked Archive and Undo")
      try verify(target)
      await reject {
        _ = try await mover.move(target, trash: false, expected: MoveSnapshot(target))
      }
      try conflict.write(to: files[1], options: .withoutOverwriting)
      await reject { try await mover.undo(initial) }
      try verify(target)
      let other = try Data(contentsOf: files[1])
      precondition(other == conflict)
      try fm.removeItem(at: files[1])
      await mover.configure(root: bin) { i in if i == 2 { throw CancellationError() } }
      await reject { try await mover.undo(initial) }
      try verify(target)
      await mover.configure(root: bin)
      try await mover.undo(initial)
      try verify(files)
      print("Archive, no nesting, Undo conflict, interrupted Undo, retry")
      for bad in ["", ".trash", "..", "../escape", "a/b", "a:b", " a"] {
        await reject {
          _ = try await mover.move(
            files, trash: false, expected: MoveSnapshot(files), archiveName: bad)
        }
      }
      let link = base.appendingPathComponent("alias")
      try fm.createSymbolicLink(at: link, withDestinationURL: archiveFolder)
      await reject {
        _ = try await mover.move(
          files, trash: false, expected: MoveSnapshot(files), archiveName: "alias")
      }
      try fm.createSymbolicLink(
        at: target[2], withDestinationURL: base.appendingPathComponent("absent"))
      await reject { _ = try await archive() }
      try fm.removeItem(at: target[2])
      try fm.linkItem(at: files[0], to: target[0])
      await reject { _ = try await archive() }
      try fm.removeItem(at: target[0])
      let previous = try MoveSnapshot(files)
      try Data(contentsOf: files[1]).write(to: files[1], options: .atomic)
      await reject { _ = try await mover.move(files, trash: false, expected: previous) }
      try verify(files)
      print("Rejected unsafe folder names, symlinks, hard links and replaced source")
      await mover.configure(root: bin) { i in
        if i == 1 { try conflict.write(to: target[i], options: .withoutOverwriting) }
      }
      await reject { _ = try await archive() }
      try verify(files)
      let existing = try Data(contentsOf: target[1])
      precondition(existing == conflict)
      try fm.removeItem(at: target[1])
      await mover.configure(root: bin) { i in if i == 2 { throw POSIXError(.ENXIO) } }
      await reject { _ = try await archive() }
      try verify(files)
      print("Rollback after collision at rename and simulated volume loss")
      await mover.configure(root: bin) { i in
        if i == 1 {
          try conflict.write(to: files[0], options: .withoutOverwriting)
          throw CancellationError()
        }
      }
      let message = await reject { _ = try await archive() }
      precondition(
        message.contains("Recovery incomplete") && message.contains(target[0].path)
          && message.contains(files[1].path) && message.contains(files[2].path))
      try verify([target[0], files[1], files[2]])
      let preserved = try Data(contentsOf: files[0])
      precondition(preserved == conflict)
      try fm.removeItem(at: files[0])
      try fm.moveItem(at: target[0], to: files[0])
      guard let report = journal.pending(), report.contains(target[0].path) else {
        preconditionFailure("missing journal")
      }
      journal.acknowledge(report)
      print("Partial recovery reported every location + preserved new files")
      await mover.configure(root: bin)
      try fm.removeItem(at: files[2])
      let pair = Array(files.prefix(2))
      try conflict.write(to: target[2], options: .withoutOverwriting)
      await reject { _ = try await mover.move(pair, trash: false, expected: MoveSnapshot(pair)) }
      try verify(pair)
      try fm.removeItem(at: target[2])
      let paired = try await mover.move(
        pair, trash: false, expected: MoveSnapshot(pair), archiveName: "custom")
      try verify(paired.destinations)
      try await mover.undo(paired)
      try verify(pair)
      print("Pair without LRV, stale optional member conflict and custom archive")
    #endif
  }
}
