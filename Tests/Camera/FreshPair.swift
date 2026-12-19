// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

/// Accept a synthetic ONE R lens pair. All mutations are confined to disposable copies.
@main struct FreshPair {
  static func main() async {
    do { try await run() }
    catch { print("FAIL", error.localizedDescription); exit(1) }
  }

  static func require(_ yes: Bool, _ why: String) throws {
    if !yes { throw PreviewError(why) }
  }

  static func run() async throws {
    guard CommandLine.arguments.count == 2 else { throw PreviewError("Expected a synthetic lens 00.") }
    let source = try Recording(URL(fileURLWithPath: CommandLine.arguments[1]))
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let a = dir.appendingPathComponent(source.a.lastPathComponent)
    let b = dir.appendingPathComponent(source.b.lastPathComponent)
    try fm.copyItem(at: source.a, to: a)
    try fm.copyItem(at: source.b, to: b)
    func permissions(_ mode: mode_t) throws {
      try require(chmod(b.path, mode) == 0, "Could not set metadata on copy")
    }
    func begin() -> Task<[Take], Error> {
      Task { try await TakeScan.scan(dir) }
    }
    func shortDelay() async throws { try await Task.sleep(for: .milliseconds(120)) }

    try permissions(0o600)
    let initial = begin()
    try await Task.sleep(for: .milliseconds(500))
    try permissions(0o640)
    let result = try await initial.value
    guard result.count == 1, let pair = result.first, TakeScan.stillCurrent(pair) else {
      throw PreviewError("A metadata update during the initial scan invalidated a complete pair")
    }
    try await TakeScan.revalidate(pair)
    try require(try await TakeScan.scan(dir, reusing: result) == result, "Stable row changed")
    print("PASS fresh copy, late metadata, full revalidation and cache reuse")

    try permissions(0o600)
    try require(!TakeScan.matchesVersion(pair), "A published stamp ignored a metadata change")
    try require((try? await TakeScan.revalidate(pair)) == nil, "Stale action accepted")
    let cancelled = begin()
    try await shortDelay()
    cancelled.cancel()
    do {
      _ = try await cancelled.value
      throw PreviewError("Cancelled opening produced a row")
    } catch is CancellationError {}
    print("PASS stale action rejected and pending scan cancelled")

    try permissions(0o640)
    let replaced = begin()
    try await shortDelay()
    try fm.removeItem(at: b)
    try fm.copyItem(at: source.b, to: b)
    let changed = try await replaced.value
    try require(changed.count == 1 && !changed[0].playable, "Same-size replacement accepted")

    try permissions(0o600)
    let partial = begin()
    try await shortDelay()
    try Data([1]).write(to: a.appendingPathExtension("part"), options: .withoutOverwriting)
    let added = try await partial.value
    try require(added.count == 1 && !added[0].playable, "New group member accepted")

    try fm.removeItem(at: a.appendingPathExtension("part"))
    try permissions(0o640)
    let writing = begin()
    try await shortDelay()
    let handle = try FileHandle(forWritingTo: b)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data([1]))
    try handle.close()
    let modified = try await writing.value
    try require(modified.count == 1 && !modified[0].playable, "Growing file accepted")
    print("PASS same-size replacement, partial transfer and growing file blocked")
  }
}
