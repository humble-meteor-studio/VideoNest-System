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
    let player = Player(gpu: try Renderer(shader: URL(fileURLWithPath: "Sphere.metal")),
                        viewStore: ViewStore(directory: root))
    let mover = RecordingMoves(directory: root.appending(path: "notes"), legacy: nil)
    player.muted = true
    defer { player.closeIntegrated() }
    func scanned() async throws -> Take {
      let result = try await TakeScan.scan(root)
      try check(result.count == 1, "one take")
      return result[0]
    }
    try fm.copyItem(at: inputs[1].members[1], to: copies[1])
    player.openIntegrated(try await scanned())
    try check(!player.canRate && !player.canExport && player.image == nil, "missing lens")
    try fm.copyItem(at: inputs[1].members[0], to: copies[0])
    let pair = try await scanned()
    player.openIntegrated(pair, at: 100)
    try await wait("master pair") { player.index == 100 }
    player.rotate(75, -15)
    player.addBookmark()
    let frozen = player.image
    let stale = try mover.prepare(pair, trash: false, archiveName: "sorted")
    try fm.copyItem(at: inputs[1].members[2], to: copies[2])
    let full = try await scanned()
    player.refreshIntegrated(full)
    try await wait("LRV arrival") { player.proxy != nil }
    try check(player.image === frozen && player.current == full && player.direction.yaw == 75
              && player.bookmarks.count == 1, "LRV changed selection")
    let staleResult = try? await mover.perform(stale)
    try check(try staleResult == nil && hashes(copies) == expected, "stale confirmation")
    player.closeIntegrated()
    let request = try mover.prepare(full, trash: false, archiveName: "sorted")
    let receipt = try await mover.perform(request)
    try check(try hashes(receipt.destinations) == expected, "archived data")
    try Data([6,8,2]).write(to: copies[0], options: .withoutOverwriting)
    let blocked = try? await mover.undo(receipt)
    try check(try blocked == nil && hashes(receipt.destinations) == expected, "undo conflict")
    try fm.removeItem(at: copies[0])
    let restored = try await mover.undo(receipt)
    try check(try hashes(restored.members) == expected, "undo SHA-256")
    player.openIntegrated(restored)
    try await wait("restored bookmarks") { player.bookmarks.count == 1 }
    try fm.removeItem(at: copies[2])
    player.refreshIntegrated(try await scanned())
    try check(player.proxy == nil && player.bookmarks.count == 1, "proxy removal")
    player.closeIntegrated()
    let pairRequest = try mover.prepare(try await scanned(), trash: false, archiveName: "sorted")
    let pairReceipt = try await mover.perform(pairRequest)
    let pairRestored = try await mover.undo(pairReceipt)
    try check(try hashes(pairRestored.members) == Array(expected.prefix(2)), "pair restore")
    print("Missing lens, late proxy, stale confirmation, bookmark recovery, archive and undo SHA-256 OK")
  }
}
