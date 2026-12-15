// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation

@main @MainActor struct ResumeCheck {
  static func main() async {
    do {
      try await check()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "fixture or system failure")
      exit(1)
    }
  }

  static func check() async throws {
    func expect(_ ok: Bool, _ why: String) throws {
      if !ok { throw PreviewError(why) }
    }
    func reject(_ action: () throws -> Void) throws {
      do { try action() } catch { return }
      throw PreviewError("Unsafe update was accepted.")
    }
    guard CommandLine.arguments.count == 2 else { throw PreviewError("Expected fixture folder.") }
    let fixture = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
      .standardizedFileURL
    let originals = try await TakeScan.scan(fixture)
    try expect(
      originals.count == 4 && originals[1].count == 281 && originals[1].members.count == 3,
      "Missing short fixture")
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let storeDir = root.appending(path: "store", directoryHint: .isDirectory)
    let mixed = root.appending(path: "mixed", directoryHint: .isDirectory)
    try fm.createDirectory(at: mixed, withIntermediateDirectories: false)
    let members = originals[1].members
    let local = members.map { mixed.appendingPathComponent($0.lastPathComponent) }
    for i in members.indices { try fm.copyItem(at: members[i], to: local[i]) }
    // Lens 10 is a complete AVC MP4. Use a copy with a non-camera filename.
    let movie = mixed.appending(path: "ordinary.mp4")
    try fm.copyItem(at: members[1], to: movie)
    let tracks = try await AVURLAsset(url: movie).loadTracks(withMediaType: .video)
    try expect(tracks.count == 1, "Expected playable MP4 structure")
    try Data("unrelated".utf8).write(to: mixed.appending(path: "notes.txt"))
    let clips = try await TakeScan.scan(mixed)
    try expect(
      clips.count == 1 && clips[0].count == 281 && clips[0].members.count == 3, "Mixed listing")
    let take = clips[0]
    let store = ResumeStore(directory: storeDir)
    try expect(store.match(folder: mixed, takes: clips) == nil, "Unexpected initial position")
    try expect(!fm.fileExists(atPath: storeDir.path), "Unexpected disk write")
    try store.save(folder: mixed, take: take, frame: 0)
    try expect(store.match(folder: mixed, takes: clips)?.frame == 0, "Frame zero")
    try store.save(folder: mixed, take: take, frame: 17)
    try store.save(folder: mixed, take: take, frame: 280)
    let persisted = storeDir.appending(path: "resume-v1.json")
    let data = try Data(contentsOf: persisted)
    let rows = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]]
    try expect(
      rows?.count == 1 && rows?.keys.first?.count == 64
        && Set(rows!.values.first!.keys) == Set(["frame", "fingerprint"])
        && rows!.values.first!["fingerprint"] as? String == take.fingerprint,
      "Unexpected checkpoint data")
    try reject { try store.save(folder: mixed, take: take, frame: 281) }
    try reject { try store.save(folder: mixed, take: take, frame: -1) }
    try reject { try store.save(folder: mixed, take: originals[1], frame: 0) }
    let relaunched = ResumeStore(directory: storeDir)
    try expect(
      relaunched.match(folder: mixed, takes: clips)?.frame == 280, "Last frame after restart")
    try expect(
      relaunched.match(folder: mixed, takes: []) == nil
        && relaunched.match(folder: mixed, takes: clips + clips) == nil, "Ambiguous match")
    try store.save(folder: fixture, take: originals[0], frame: 5000)
    try expect(
      relaunched.match(folder: fixture, takes: originals.reversed())?.frame == 5000,
      "Independent folders or queue order")
    print("Mixed MP4 folder, 281-frame take, relaunch, bounds, duplicate and folder isolation OK")

    let saved = root.appending(path: "held")
    try fm.moveItem(at: local[1], to: saved)
    let incomplete = try await TakeScan.scan(mixed)
    try expect(
      incomplete.count == 1 && !incomplete[0].playable
        && relaunched.match(folder: mixed, takes: incomplete) == nil, "Missing lens")
    try reject { try store.save(folder: mixed, take: incomplete[0], frame: 0) }
    try fm.copyItem(at: saved, to: local[1])
    try expect(
      relaunched.match(folder: mixed, takes: try await TakeScan.scan(mixed)) == nil,
      "Replaced original")
    try fm.removeItem(at: local[1])
    try fm.moveItem(at: saved, to: local[1])
    try fm.removeItem(at: local[2])
    let pair = try await TakeScan.scan(mixed)
    try expect(
      pair[0].members.count == 2 && relaunched.match(folder: mixed, takes: pair)?.frame == 280,
      "Recovery without optional preview")
    for item in local.prefix(2) {
      let renamed =
        String(
          item.lastPathComponent.split(separator: ".")[0].dropLast(
            take.id.split(separator: "_").last!.count)) + "80421.insv"
      try fm.moveItem(at: item, to: mixed.appendingPathComponent(renamed))
    }
    let renamed = root.appending(path: "renamed", directoryHint: .isDirectory)
    try fm.moveItem(at: mixed, to: renamed)
    let renamedRows = try await TakeScan.scan(renamed)
    try expect(
      renamedRows.count == 1 && renamedRows[0].id != take.id
        && relaunched.match(folder: renamed, takes: renamedRows)?.frame == 280, "Rename recovery")
    try relaunched.clear(folder: renamed)
    try expect(
      store.match(folder: renamed, takes: renamedRows) == nil
        && store.match(folder: fixture, takes: originals)?.frame == 5000, "Clear one folder")
    print(
      "Missing, replaced and restored lens, optional preview, renamed pair and folder, clear OK")

    for bad in ["broken", "{\"invalid\":{\"fingerprint\":\"invalid\",\"frame\":12}}"] {
      let damaged = Data(bad.utf8)
      try damaged.write(to: persisted)
      try expect(store.match(folder: fixture, takes: originals) == nil, "Corrupt state matched")
      try reject { try store.save(folder: fixture, take: originals[0], frame: 12) }
      try reject { try store.clear(folder: fixture) }
      try expect(try Data(contentsOf: persisted) == damaged, "Corrupt state overwritten")
    }
    print("Corrupt checkpoints ignored without overwrite")
  }
}
