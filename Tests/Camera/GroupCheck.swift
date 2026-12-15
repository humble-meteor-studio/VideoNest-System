// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main struct GroupCheck {
  static func main() async {
    do {
      try await run()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "fixture read or copy failed")
      exit(1)
    }
  }

  static func run() async throws {
    func check(_ condition: Bool, _ what: String) throws {
      if !condition { throw PreviewError(what) }
    }
    guard CommandLine.arguments.count == 2 else {
      throw PreviewError("Expected a private fixture folder.")
    }
    let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
      .standardizedFileURL
    let time = ContinuousClock.now
    let groups = try await TakeScan.scan(fixture)
    print("uncached", time.duration(to: .now), groups.count)
    for (i, take) in groups.enumerated() {
      print("sample", i + 1, take.count, take.members.count, take.issue ?? "verified")
      try check(
        take.playable && take.issue == nil && take.members.count == 3, "expected complete originals"
      )
    }
    try check(
      groups.map(\.count) == [6783, 281, 53974, 28933] && Set(groups.map(\.fingerprint)).count == 4,
      "group count or fingerprints")
    let again = ContinuousClock.now
    try check(try await TakeScan.scan(fixture, reusing: groups) == groups, "unstable scan")
    print("cached", again.duration(to: .now))
    for take in groups { try await TakeScan.revalidate(take) }

    // Restrict all mutations to a newly-created temporary directory.
    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: work, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: work) }
    let sample = groups[1]
    let files = sample.members.map { work.appendingPathComponent($0.lastPathComponent) }
    func read() async throws -> Take {
      let rows = try await TakeScan.scan(work)
      try check(rows.count == 1, "unexpected split")
      return rows[0]
    }
    try fm.copyItem(at: sample.members[0], to: files[0])
    try check(try await read().issue?.contains("Missing lens 10") == true, "missing 10")
    try fm.copyItem(at: sample.members[1], to: files[1])
    let pair = try await read()
    try check(
      pair.playable && pair.issue == nil && pair.fingerprint != sample.fingerprint,
      "pair without proxy")
    try await TakeScan.revalidate(pair)
    print("optional proxy and independent duplicate identity OK")
    for suffix in ["jpg", "JPEG", "mp4"] {
      let sidecar = files[0].deletingPathExtension().appendingPathExtension(suffix)
      try Data([1]).write(to: sidecar)
      try check(try await read() == pair, "sidecar changed pair membership")
      try await TakeScan.revalidate(pair)
      try fm.removeItem(at: sidecar)
    }
    print("JPEG and exported MP4 excluded from pair OK")
    let locked = try FileHandle(forWritingTo: files[0])
    try check(flock(locked.fileDescriptor, LOCK_EX | LOCK_NB) == 0, "test writer lock")
    if (try? await TakeScan.revalidate(pair)) != nil {
      throw PreviewError("active writer accepted")
    }
    try locked.close()
    try await TakeScan.revalidate(pair)
    print("exclusive writer rejected and recovery OK")
    let pending = Task { try await TakeScan.revalidate(pair) }
    try await Task.sleep(for: .milliseconds(70))
    try fm.copyItem(at: sample.members[2], to: files[2])
    if case .success = await pending.result {
      throw PreviewError("member changed during preflight")
    }
    print("membership changed while waiting OK")
    let complete = try await read()
    try check(
      complete.playable && complete.fingerprint == pair.fingerprint
        && complete.version != pair.version, "proxy insertion")
    try await TakeScan.revalidate(complete)

    let renamed = files.map {
      work.appendingPathComponent(
        $0.lastPathComponent.replacingOccurrences(
          of: "_" + String(pair.id.suffix(3)) + ".", with: "_12345."))
    }
    for (a, b) in zip(files, renamed) { try fm.moveItem(at: a, to: b) }
    let after = try await read()
    try check(
      after.fingerprint == complete.fingerprint && after.id != complete.id,
      "rating identity after rename")
    let wrong = renamed[2].deletingPathExtension().appendingPathExtension("lrv")
    try Data([1]).write(to: wrong)
    try check(try await read().issue != nil, "unrecognized sibling")
    try fm.removeItem(at: wrong)
    let extra = renamed[2].appendingPathExtension("part")
    try Data([2]).write(to: extra)
    try check(try await read().issue?.contains(extra.lastPathComponent) == true, "partial transfer")
    try fm.removeItem(at: extra)
    let duplicate = renamed[2].deletingPathExtension().appendingPathExtension("copy.insv")
    try Data([3]).write(to: duplicate)
    try check(try await read().issue != nil, "duplicate")
    try fm.removeItem(at: duplicate)
    print("rename, sidecar, partial transfer and duplicate OK")
    try fm.removeItem(at: renamed[2])
    try fm.copyItem(at: groups[0].members[2], to: renamed[2])
    let badLRV = try await read()
    try check(badLRV.issue != nil && badLRV.playable, "foreign proxy")
    try fm.removeItem(at: renamed[2])
    try fm.moveItem(at: renamed[0], to: wrong)
    try fm.moveItem(at: renamed[1], to: renamed[0])
    try fm.moveItem(at: wrong, to: renamed[1])
    try check(try await !read().playable, "swapped originals")
    try fm.removeItem(at: renamed[0])
    try check(try await read().issue?.contains("Missing lens 00") == true, "missing 00")
    try fm.createSymbolicLink(at: renamed[0], withDestinationURL: renamed[1])
    try check(try await !read().playable, "symlink")
    try fm.removeItem(at: renamed[0])
    try fm.linkItem(at: renamed[1], to: renamed[0])
    try check(try await !read().playable, "hard link")
    try fm.removeItem(at: renamed[0])
    try fm.moveItem(at: renamed[1], to: renamed[0])
    try fm.copyItem(at: sample.members[1], to: renamed[1])
    print("foreign LRV, reversed roles, missing lens and links OK")
    let stable = try await read()
    let handle = try FileHandle(forWritingTo: renamed[1])
    try handle.truncate(atOffset: handle.seekToEnd() - 1)
    try handle.close()
    try check(try await !read().playable, "truncated file")
    do { try await TakeScan.revalidate(stable) } catch { return }
    throw PreviewError("accepted stale snapshot")
  }
}
