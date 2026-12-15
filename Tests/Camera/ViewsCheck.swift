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
      let p = Player(gpu: gpu, viewStore: ViewStore(directory: store))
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
    // No window in this test. Simulate the Metal presentation receipt explicitly.
    func present(_ p: Player) -> Bool {
      guard !p.loading, let image = p.image, p.position == p.index else { return false }
      let visible = CameraPresentation(image: image, pose: ViewPose(p.direction, mode: p.mode),
        motion: p.smoothing, size: CGSize(width: 1280, height: 800))
      p.didPresent(visible, token: p.presentation, at: CACurrentMediaTime())
      return p.presentedMaster
    }
    let p = player()
    defer { p.closeIntegrated() }
    let takes = try await TakeScan.scan(dir)
    try check(takes.count == 4, "fixture")
    p.openIntegrated(takes[0])
    try await wait("first recording") { present(p) && p.canBookmark && takes.count == 4 }
    let a = takes[0]
    let b = takes[1]
    try check(!p.lockDirection && !p.rememberView && p.bookmarks.isEmpty, "opt-in defaults")
    p.rotate(50, 27)
    p.openIntegrated(b)
    try await wait("fresh view") { present(p) && p.canBookmark && p.direction == Direction() }
    p.toggleRememberView()
    p.rotate(171, -35)
    p.zoom(0.65)
    let first = p.direction
    p.seek(b.count - 1, resume: false)
    try check(!p.canBookmark, "pending seek")
    try await wait("last frame") { present(p) && p.canBookmark && p.index == b.count - 1 }
    p.addBookmark()
    p.addBookmark()
    try check(p.bookmarks.count == 1 && p.bookmarkFeedback == "Already bookmarked", "no duplicates")
    let last = p.bookmarks[0]
    p.setMode(.planet)
    p.rotate(31, 26)
    p.zoom(1.25)
    let planet = p.direction
    try check(p.mode == .planet && planet.pitch == 0 && planet.fov > first.fov, "planet controls")
    try check(present(p), "new projection presented")
    p.addBookmark()
    p.seek(0, resume: false)
    try await wait("start frame") { present(p) && p.canBookmark && p.index == 0 }
    p.addBookmark()
    try check(
      p.bookmarks.map(\.frame) == [0, b.count - 1, b.count - 1], "order and separate angles")
    let start = p.bookmarks[0]
    p.toggle()
    try await wait("live") { p.index > 2 && p.playing }
    p.jump(to: last)
    try await wait("jump paused") {
      present(p) && p.canBookmark && p.index == last.frame && !p.playing && p.audio?.isRunning == false
    }
    try check(p.direction == first && p.mode == .single, "restore exact view")
    p.openIntegrated(a)
    try check(p.bookmarkFeedback == nil, "feedback lifetime")
    try await wait("different take") { present(p) && p.canBookmark && p.bookmarks.isEmpty }
    p.jump(to: last)
    try check(p.position == 0 && p.direction == Direction(), "stale jump")
    print(
      "Opt-in defaults, bookmarks, projection, ordering, duplicate and stale handling, paused jump OK"
    )
    p.rotate(11, 12)
    p.toggleLockDirection()
    p.rotate(90, 8)
    let locked = p.direction
    p.openIntegrated(b)
    try await wait("lock") { present(p) && p.canBookmark && p.direction == locked && p.bookmarks.count == 3 }
    p.toggleLockDirection()
    p.openIntegrated(a)
    try await wait("first memory") { present(p) && p.canBookmark && p.direction == Direction(yaw: 11, pitch: 12) }
    p.openIntegrated(b)
    try await wait("second memory") { present(p) && p.canBookmark && p.direction == first }
    p.jump(to: start)
    try await wait("planet") { p.index == 0 && p.mode == .planet && p.direction == planet }
    p.removeBookmark(last)
    p.closeIntegrated()
    let q = player()
    defer { q.closeIntegrated() }
    q.openIntegrated(b)
    try await wait("relaunch") { present(q) && q.canBookmark && q.mode == .planet && q.bookmarks.count == 2 }
    try check(
      q.rememberView && !q.lockDirection && q.direction == planet && q.bookmarks[0] == start,
      "persistent views")
    q.playSamples(.guided)
    try await wait("tour") { q.tour != nil && q.index > 30 }
    q.openIntegrated(a)
    try await wait("after tour") { present(q) && q.canBookmark && q.current == a }
    q.openIntegrated(b)
    try await wait("preserved manual pose") {
      present(q) && q.canBookmark && q.mode == .planet && q.direction == planet
    }
    q.toggleRememberView()
    q.closeIntegrated()
    let control = player()
    defer { control.closeIntegrated() }
    control.openIntegrated(b)
    try await wait("first decoded") { control.image != nil && !control.loading }
    try check(!control.canBookmark && !control.presentedMaster, "decoded is not presented")
    control.rotate(70, 0)
    control.toggleLockDirection()
    let pinned = control.direction
    for style in TourStyle.allCases {
      control.playSamples(style, count: 2, seconds: 1, sound: false)
      try await wait("turn during tour") { control.direction != pinned && control.tour != nil }
      if style == .guided { control.stopSamples() }
      else { try await wait("natural end") { control.tour == nil } }
      control.openIntegrated(a)
      try await wait("locked next") { control.image != nil && control.direction == pinned }
      control.openIntegrated(b)
      try await wait("locked return") { control.image != nil && control.direction == pinned }
    }
    control.toggleLockDirection()
    control.toggleMotion()
    try await wait("sensor ready") { control.smoothing != nil }
    try check(present(control), "visible master")
    guard let shown = control.visibleFrame else { throw PreviewError("missing receipt") }
    let token = control.presentation
    control.toggle()
    try await wait("decode ahead") { control.index >= 3 }
    control.rotate(15, 0)
    control.addBookmark()
    let marked = control.bookmarks.first { $0.view == shown.pose && $0.motionEnabled == true }
    guard let marked else { throw PreviewError("wrong bookmark pose or motion") }
    try check(marked.frame == shown.image.pair.index, "used decoded frame instead of presentation")
    control.freeze(shown)
    try check(control.image === shown.image && control.direction == shown.pose.direction,
              "inspection must use displayed image")
    control.openIntegrated(b)
    try await wait("restored store") { control.image != nil && control.bookmarks.contains(marked) }
    control.didPresent(shown, token: token, at: CACurrentMediaTime())
    try check(!control.canBookmark, "late receipt after switch")
    control.jump(to: marked)
    try await wait("restored motion") {
      control.smoothing != nil && control.direction == pinned && control.index == marked.frame
    }
    control.removeBookmark(marked)
    control.closeIntegrated()
    print("Presentation receipt, locked tours, delayed callback and motion bookmark OK")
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
    var stale = 0
    control.onRecordingChanged = { stale += 1 }
    control.openIntegrated(clips[0])
    try await wait("changed files blocked") { stale == 1 && !control.loading }
    try check(!control.canBookmark && control.image == nil, "revalidate before opening")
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
