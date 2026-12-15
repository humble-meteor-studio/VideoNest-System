// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import MetalKit

@main @MainActor struct ViewsCheck {
  static func main() async {
    do {
      try await run()
      print("PASS")
    } catch {
      print("FAIL", (error as? PreviewError)?.errorDescription ?? "test system failure")
      exit(1)
    }
  }

  static func run() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let fm = FileManager.default
    let store = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: store, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: store) }
    let gpu = try Renderer(shader: URL(fileURLWithPath: "Sphere.metal"))
    func player() -> Player {
      let p = Player(gpu: gpu, keys: ReviewKeys(), viewStore: ViewStore(directory: store))
      p.muted = true
      return p
    }
    func check(_ ok: Bool, _ why: String) throws { if !ok { throw PreviewError(why) } }
    func wait(_ reason: String, _ predicate: () -> Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(6))
      while !predicate() {
        try check(ContinuousClock.now < deadline, "timeout " + reason)
        try await Task.sleep(for: .milliseconds(5))
      }
    }
    func key(_ p: Player, _ code: UInt16, _ text: String) throws {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: 0, context: nil, characters: text,
        charactersIgnoringModifiers: text,
        isARepeat: false, keyCode: code)!
      try check(p.key(event), "shortcut")
    }
    let p = player()
    defer { p.shutdown() }
    p.open(dir)
    try await wait("first recording") { p.canBookmark && p.takes.count == 4 }
    let a = p.takes[0]
    let b = p.takes[1]
    try check(!p.lockDirection && !p.rememberView && p.bookmarks.isEmpty, "opt-in defaults")
    p.rotate(50, 27)
    p.select(b)
    try await wait("fresh view") { p.canBookmark && p.direction == Direction() }
    p.toggleRememberView()
    p.rotate(171, -35)
    p.zoom(0.65)
    let first = p.direction
    p.seek(b.count - 1, resume: false)
    try check(!p.canBookmark, "pending seek")
    try await wait("last frame") { p.canBookmark && p.index == b.count - 1 }
    try key(p, 2, "d")
    p.addBookmark()
    try check(p.bookmarks.count == 1 && p.bookmarkFeedback == "Already bookmarked", "no duplicates")
    let last = p.bookmarks[0]
    try key(p, 21, "4")
    p.rotate(31, 26)
    p.zoom(1.25)
    let planet = p.direction
    try check(p.mode == .planet && planet.pitch == 0 && planet.fov > first.fov, "planet controls")
    p.addBookmark()
    p.seek(0, resume: false)
    try await wait("start frame") { p.canBookmark && p.index == 0 }
    p.addBookmark()
    try check(
      p.bookmarks.map(\.frame) == [0, b.count - 1, b.count - 1], "order and separate angles")
    let start = p.bookmarks[0]
    p.toggle()
    try await wait("live") { p.index > 2 && p.playing }
    p.jump(to: last)
    try await wait("jump paused") {
      p.canBookmark && p.index == last.frame && !p.playing && p.audio?.isRunning == false
    }
    try check(p.direction == first && p.mode == .single, "restore exact view")
    p.select(a)
    try check(p.bookmarkFeedback == nil, "feedback lifetime")
    try await wait("different take") { p.canBookmark && p.bookmarks.isEmpty }
    p.jump(to: last)
    try check(p.position == 0 && p.direction == Direction(), "stale jump")
    print(
      "Opt-in defaults, shortcuts, projection, ordering, duplicate and stale handling, paused jump OK"
    )
    p.rotate(11, 12)
    p.toggleLockDirection()
    p.rotate(90, 8)
    let locked = p.direction
    p.select(b)
    try await wait("lock") { p.canBookmark && p.direction == locked && p.bookmarks.count == 3 }
    p.toggleLockDirection()
    p.select(a)
    try await wait("first memory") { p.canBookmark && p.direction == Direction(yaw: 11, pitch: 12) }
    p.select(b)
    try await wait("second memory") { p.canBookmark && p.direction == first }
    p.jump(to: start)
    try await wait("planet") { p.index == 0 && p.mode == .planet && p.direction == planet }
    p.removeBookmark(last)
    p.shutdown()
    let q = player()
    defer { q.shutdown() }
    q.open(b.master!)
    try await wait("relaunch") { q.canBookmark && q.mode == .planet && q.bookmarks.count == 2 }
    try check(
      q.rememberView && !q.lockDirection && q.direction == planet && q.bookmarks[0] == start,
      "persistent views")
    q.playSamples(.guided)
    try await wait("tour") { q.tour != nil && q.index > 30 }
    q.select(a)
    try await wait("after tour") { q.canBookmark && q.current == a }
    q.select(b)
    try await wait("preserved manual pose") {
      q.canBookmark && q.mode == .planet && q.direction == planet
    }
    q.toggleRememberView()
    q.shutdown()
    print("Lock overrides saved views, separate memories, relaunch, removal and tour isolation OK")
    let db = ViewStore(directory: store)
    let disk = store.appending(path: "views-v1").appending(path: b.fingerprint + ".json")
    let encoded = try String(contentsOf: disk, encoding: .utf8)
    try check(
      !encoded.contains(b.id) && !encoded.contains(dir.path) && !encoded.contains(".insv"),
      "private")
    let enabled = try db.remember()
    try check(!enabled, "persist off")
    for bad in [
      ViewBookmark(id: UUID(), frame: b.count, view: start.view),
      ViewBookmark(id: UUID(), frame: 0, view: ViewPose(Direction(yaw: .nan), mode: .single)),
      ViewBookmark(id: UUID(), frame: 0, view: ViewPose(Direction(fov: 0), mode: .single)),
    ] {
      let result = try? db.update(b) { $0.bookmarks.append(bad) }
      try check(result == nil, "invalid view")
    }
    try check(
      start.title.contains("Little Planet") && last.title.contains("360° View"), "projection labels"
    )
    let mixed = store.appending(path: "mixed", directoryHint: .isDirectory)
    try fm.createDirectory(at: mixed, withIntermediateDirectories: false)
    let pair = b.members.prefix(2).map { mixed.appending(path: $0.lastPathComponent) }
    for i in pair.indices { try fm.copyItem(at: b.members[i], to: pair[i]) }
    try fm.copyItem(at: b.members[1], to: mixed.appending(path: "ordinary.mp4"))
    let clips = try await TakeScan.scan(mixed)
    try check(clips.count == 1 && clips[0].playable, "mixed folder")
    try check(try db.load(clips[0]).bookmarks.isEmpty, "copy must not inherit bookmarks")
    try db.update(clips[0]) { $0.bookmarks = [start] }
    for item in pair {
      let renamed =
        item.deletingPathExtension().lastPathComponent.dropLast(
          clips[0].id.split(separator: "_").last!.count) + "88421.insv"
      try fm.moveItem(at: item, to: mixed.appending(path: String(renamed)))
    }
    let renamed = try await TakeScan.scan(mixed)
    try check(renamed.count == 1 && renamed[0].id != clips[0].id, "renamed pair")
    try check(try db.load(renamed[0]).bookmarks == [start], "bookmark missing after rename")
    print("Ordinary MP4 ignored, new copies independent, renamed pair retained bookmark")
    let bytes = Data("invalid".utf8)
    try bytes.write(to: disk)
    let blocked = try? db.update(b) { $0.pose = nil }
    let remaining = try Data(contentsOf: disk)
    try check(blocked == nil && bytes == remaining, "damaged storage")
    print(
      "No path in data, persisted opt-out, invalid frames and angles rejected, corrupt files preserved"
    )
  }
}
