// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

@main @MainActor struct Workflow {
  static func main() async {
    do {
      try await run()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "fixture or system failure")
      exit(1)
    }
  }
  static func run() async throws {
    func check(_ ok: Bool, _ what: String) throws { if !ok { throw PreviewError(what) } }
    func wait(_ reason: String, _ predicate: () -> Bool) async throws {
      for _ in 0..<500 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(15))
      }
      throw PreviewError("timeout " + reason)
    }
    let inputs = try await TakeScan.scan(
      URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL)
    try check(
      inputs.count == 4 && inputs[1].count == 281 && inputs[1].members.count == 3, "fixture")
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(
      "VN-workflow-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let copies = inputs[1].members.map { root.appendingPathComponent($0.lastPathComponent) }
    func hashes(_ files: [URL]) throws -> [SHA256.Digest] {
      try files.map { url in
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var h = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
          h.update(data: block)
        }
        return h.finalize()
      }
    }
    let expected = try hashes(inputs[1].members)
    let prefs = ReviewKeys([
      "archiveFolder": "sorted", "archiveShortcut": "q", "reviewKey.Keep": "r",
      "reviewAdvance": false,
    ])
    try check(
      prefs.label("Review Again") == "" && prefs.label("Keep") == "R"
        && prefs.action("q") == "Archive", "custom keys")
    let player = Player(
      gpu: try Renderer(shader: URL(fileURLWithPath: "Sphere.metal")),
      ratings: Ratings(directory: root), keys: prefs,
      journal: MoveJournal(directory: root.appendingPathComponent("notes")))
    player.muted = true
    defer { player.shutdown() }
    player.open(root)
    try await wait("empty folder") { !player.loading && player.message != nil }
    try fm.copyItem(at: inputs[1].members[1], to: copies[1])
    try await wait("missing lens") {
      player.takes.count == 1 && player.message?.contains("Missing lens 00") == true
    }
    player.requestMove(trash: false)
    try check(player.confirmation == nil && !player.busy, "unverified move")
    player.notice = nil
    try fm.copyItem(at: inputs[1].members[0], to: copies[0])
    try await wait("both lenses") {
      player.total == 281 && player.image != nil && player.current?.members.count == 2
    }
    let id = player.current!.fingerprint
    player.reviewing = true
    player.rate(.later)
    try check(player.ratings.rating(player.current!) == .later && !player.canUndo, "mark only")
    player.scrub(91, final: false)
    try await wait("no proxy") { player.index == 91 && player.image?.isProxy == false }
    player.scrub(96, final: true)
    try await wait("master seek") { player.index == 96 }
    player.rotate(27, 4)
    let view = player.direction
    player.requestMove(trash: false)
    guard let stale = player.confirmation else { throw PreviewError("no move confirmation") }
    try fm.copyItem(at: inputs[1].members[2], to: copies[2])
    try await wait("added proxy") { player.current?.members.count == 3 && player.proxy != nil }
    try check(player.direction == view && player.index == 96, "lost viewpoint on proxy addition")
    player.confirmMove(stale)
    try check(
      !player.busy && !player.canUndo && player.notice != nil,
      "confirmation not pinned to original group")
    player.notice = nil
    try check(try hashes(copies) == expected, "marked files changed")
    print(
      "live insert, missing lens, master-only scrubbing, LRV arrival, stale confirmation and ratings OK"
    )
    for url in copies {
      player.open(url)
      try await wait("open member") {
        player.current?.fingerprint == id && player.image != nil && player.takes.count == 1
      }
    }
    let renamed = copies.map {
      root.appendingPathComponent(
        $0.lastPathComponent.replacingOccurrences(
          of: "_" + String(inputs[1].id.split(separator: "_").last!) + ".", with: "_99887."))
    }
    for (a, b) in zip(copies, renamed) { try fm.moveItem(at: a, to: b) }
    try await wait("renamed") {
      player.current?.master?.lastPathComponent == renamed[0].lastPathComponent
        && player.image != nil
    }
    try check(
      player.current?.fingerprint == id && player.ratings.rating(player.current!) == .later,
      "lost rating after rename")
    let out = root.appendingPathComponent("sorted", isDirectory: true)
    let targets = renamed.map { out.appendingPathComponent($0.lastPathComponent) }
    func archive() throws {
      player.requestMove(trash: false)
      guard let op = player.confirmation,
        op.take.members.allSatisfy({ $0.deletingLastPathComponent().path == root.path })
      else { throw PreviewError("unexpected source") }
      player.confirmMove(op)
    }
    try archive()
    try await wait("archive") { !player.busy && player.takes.isEmpty && player.canUndo }
    try check(try hashes(targets) == expected, "archive content")
    let other = Data([6, 8, 2])
    try other.write(to: renamed[1], options: .withoutOverwriting)
    player.undoMove()
    try await wait("undo conflict") { !player.busy && player.notice != nil && player.canUndo }
    try check(
      try Data(contentsOf: renamed[1]) == other && hashes(targets) == expected,
      "unexpected overwrite")
    player.notice = nil
    try fm.removeItem(at: renamed[1])
    player.undoMove()
    try await wait("undo") {
      !player.busy && !player.canUndo && player.image != nil && player.current?.fingerprint == id
    }
    try check(
      try hashes(renamed) == expected && Ratings(directory: root).rating(player.current!) == .later,
      "undo lost data")
    print(
      "all member opens, live rename, custom archive, undo conflict and retry, rating persistence, SHA-256 OK"
    )
    try fm.removeItem(at: renamed[2])
    try await wait("LRV removal") {
      player.current?.members.count == 2 && player.proxy == nil && player.image != nil
    }
    try archive()
    try await wait("pair archive") { player.takes.isEmpty && player.canUndo }
    player.undoMove()
    try await wait("pair undo") {
      !player.canUndo && player.current?.members.count == 2 && player.image != nil
    }
    try check(try hashes(Array(renamed.prefix(2))) == Array(expected.prefix(2)), "pair hashes")
    try fm.removeItem(at: renamed[1])
    try await wait("lens removal") { player.current?.playable == false && player.image == nil }
    try fm.removeItem(at: renamed[0])
    try await wait("last removed") { player.takes.isEmpty }
    print("LRV removal, pair archive and restore, SHA-256, live removal OK")
  }
}
