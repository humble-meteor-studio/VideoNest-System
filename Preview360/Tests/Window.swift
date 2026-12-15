// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

@MainActor func smoke(_ p: Player, _ w: NSWindow) async {
  func waitFor(_ reason: String, _ predicate: () -> Bool) async {
    for _ in 0..<200 {
      if predicate() { return }
      try? await Task.sleep(for: .milliseconds(40))
    }
    print(
      "FAIL", reason, p.message ?? "timeout", "draws", p.canvas?.draws ?? -1, "key", w.isKeyWindow,
      "active", NSApp.isActive)
    exit(1)
  }
  func key(_ key: UInt16, _ text: String = "", cmd: Bool = false) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: cmd ? .command : [], timestamp: 0,
      windowNumber: w.windowNumber, context: nil, characters: text,
      charactersIgnoringModifiers: text, isARepeat: false, keyCode: key)!
    if w.isKeyWindow {
      NSApp.sendEvent(event)
    } else {
      print("focus changed, sending directly to preview", key)
      _ = p.key(event)
    }
  }
  let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  p.open(folder)
  await waitFor("decode") { p.image != nil }
  await waitFor("present") { (p.canvas?.draws ?? 0) > 0 }
  print("rendered", p.index, "key", w.isKeyWindow)
  if CommandLine.arguments.contains("--load-only") {
    NSApp.terminate(nil)
    return
  }
  await waitFor("initial focus") { w.isKeyWindow }
  print("first frame", p.total)
  var lag = [Int: Double]()
  var seen = [Int: Double]()
  p.canvas?.presented = { i, t, ms in
    if seen[i] == nil { seen[i] = t }
    if lag[i] == nil { lag[i] = ms }
  }
  key(49, " ")
  await waitFor("play") { p.index > 90 && p.audio?.isRunning == true && p.audio?.muted == true }
  await waitFor("display timing") { lag.count > 60 }
  let lags = lag.values.sorted()
  print(
    "presented", lags.count, "first", lag.keys.min()!, "last", lag.keys.max()!, "median_ms",
    lags[lags.count / 2], "p95_ms", lags[lags.count * 95 / 100])
  let absolute95 = lags.map { abs($0) }.sorted()[lags.count * 95 / 100]
  print("abs_p95_ms", absolute95)
  guard absolute95 < 1000 / frameRate else {
    print("FAIL screen sync")
    exit(1)
  }
  let start = CACurrentMediaTime()
  let target = p.index + Int((5 * frameRate).rounded())
  key(124)
  guard p.position == target else {
    print("FAIL jump dispatch")
    exit(1)
  }
  await waitFor("playing jump") { seen[target] != nil && p.audio?.isRunning == true }
  print("compensation_ms", (p.canvas?.displayDelay ?? 0) * 1000)
  print("jump_to_present_ms", (seen[target]! - start) * 1000)
  p.canvas?.presented = nil
  key(49, " ")
  await waitFor("pause") { !p.playing }
  let frame = p.image!
  let canvas = p.canvas!
  let before = canvas.draws
  let size = canvas.drawableSize
  func mouse(_ type: NSEvent.EventType, _ x: Double, _ clicks: Int) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: NSPoint(x: x, y: 220), modifierFlags: [], timestamp: 0,
      windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
  }
  canvas.mouseDown(with: mouse(.leftMouseDown, 400, 1))
  canvas.mouseDragged(with: mouse(.leftMouseDragged, 140, 1))
  canvas.mouseUp(with: mouse(.leftMouseUp, 140, 1))
  key(24, "+", cmd: true)
  await waitFor("rotate") { canvas.draws > before && p.direction.yaw > 10 && p.direction.fov < 90 }
  let orientation = p.direction
  let reduced = canvas.drawableSize
  print("interaction", reduced)
  guard max(reduced.width, reduced.height) <= 1440 else {
    print("FAIL interaction")
    exit(1)
  }
  await waitFor("full resolution") { canvas.drawableSize == size }
  print("paused", p.index, "yaw", orientation.yaw, "fov", orientation.fov, "size", size)
  canvas.mouseDown(with: mouse(.leftMouseDown, 300, 2))
  await waitFor("fullscreen") { w.styleMask.contains(.fullScreen) && canvas.drawableSize != size }
  try? await Task.sleep(for: .seconds(1))
  let fullDraws = canvas.draws
  print("full screen", canvas.drawableSize)
  canvas.mouseDown(with: mouse(.leftMouseDown, 300, 2))
  await waitFor("windowed") {
    !w.styleMask.contains(.fullScreen) && canvas.draws > fullDraws && canvas.drawableSize == size
  }
  await waitFor("unchanged") { p.image === frame && p.direction == orientation }
  await waitFor("window focus") { w.isKeyWindow }
  try? await Task.sleep(for: .milliseconds(600))
  print("before reset", w.isKeyWindow, p.direction.yaw, p.index)
  key(29, "0", cmd: true)
  print("after reset", w.isKeyWindow, p.direction.yaw, p.index)
  await waitFor("reset") { p.direction == Direction() && p.image === frame }
  print("restored frame", p.index, "same textures and direction before reset")
  key(19, "2", cmd: true)
  await waitFor("dual view") { p.mode == .dual && p.image === frame }
  let rear = canvas.convert(NSPoint(x: canvas.bounds.width * 0.75, y: canvas.bounds.midY), to: nil)
  func clickOverview(_ clicks: Int = 1) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: rear, modifierFlags: [], timestamp: 0,
        windowNumber: w.windowNumber, context: nil, eventNumber: 2, clickCount: clicks, pressure: 1)!
      if type == .leftMouseDown {
        canvas.mouseDown(with: event)
      } else {
        canvas.mouseUp(with: event)
      }
    }
  }
  clickOverview()
  await waitFor("rear focus") {
    p.mode == .single && abs(abs(p.direction.yaw) - 180) < 0.01 && p.image === frame && !p.playing
  }
  key(20, "3", cmd: true)
  await waitFor("panorama") { p.mode == .panorama && p.image === frame }
  key(49, " ")
  await waitFor("moving panorama") { p.playing && p.index > frame.pair.index + 5 }
  let moving = p.image
  clickOverview()
  guard !p.playing && p.image === moving else {
    print("FAIL instant freeze")
    exit(1)
  }
  await waitFor("inspect moving panorama") { p.mode == .single && p.image === moving }
  key(19, "2", cmd: true)
  key(49, " ")
  await waitFor("moving dual") { p.mode == .dual && p.playing && p.index > moving!.pair.index + 5 }
  let liveIndex = p.index
  clickOverview()
  clickOverview(2)
  await waitFor("double click while playing") {
    w.styleMask.contains(.fullScreen) && p.mode == .dual && p.playing && p.index > liveIndex + 25
  }
  clickOverview()
  clickOverview(2)
  await waitFor("return to moving dual") {
    !w.styleMask.contains(.fullScreen) && p.mode == .dual && p.playing
      && canvas.drawableSize == size && w.isKeyWindow
  }
  p.pause()
  print("instant freeze and double-click playback in both directions OK")
  key(18, "1", cmd: true)
  await waitFor("single view") { p.mode == .single && !p.playing }
  print("dual, rear click, panorama and single view OK")
  key(125)
  await waitFor("next") { p.total == 281 && p.image != nil }
  key(21, "4", cmd: true)
  await waitFor("little planet") { p.mode == .planet && p.canBookmark }
  key(2, "d", cmd: true)
  await waitFor("bookmark") { p.bookmarks.count == 1 && p.bookmarkFeedback != nil }
  let mark = p.bookmarks[0]
  p.toggleMotion()
  await waitFor("motion smoothing") { p.smoothing != nil }
  p.seek(125, resume: false)
  await waitFor("smoothed seek") { p.index == 125 && p.smoothing != nil }
  key(18, "1", cmd: true)
  p.jump(to: mark)
  await waitFor("bookmark restore") { p.index == mark.frame && p.mode == .planet && !p.playing }
  for kind in [PNGKind.capture, .sheet] {
    p.exportPNG(kind)
    await waitFor("export dialog") { w.attachedSheet is NSSavePanel }
    (w.attachedSheet as? NSSavePanel)?.cancel(nil)
    await waitFor("cancel export") { w.attachedSheet == nil && w.isKeyWindow }
  }
  p.removeBookmark(mark)
  p.toggleMotion()
  print("planet, motion smoothing, bookmark jump, both export cancellations OK")
  p.playSamples(.pan)
  await waitFor("sample pan") { p.tour == .pan && p.index > 33 && p.audio?.isRunning == true }
  canvas.mouseDown(with: mouse(.leftMouseDown, 400, 1))
  canvas.mouseDragged(with: mouse(.leftMouseDragged, 140, 1))
  canvas.mouseUp(with: mouse(.leftMouseUp, 140, 1))
  let stopped = p.index
  try? await Task.sleep(for: .milliseconds(200))
  await waitFor("stop tour by dragging") {
    !p.playing && p.tour == nil && p.index == stopped && p.audio?.isRunning == false
  }
  print("pan stopped by drag at frame", stopped)
  p.seek(280, resume: false)
  await waitFor("end") { p.index == 280 }
  key(123)
  await waitFor("step") { p.index == 279 }
  key(124)
  await waitFor("forward") {
    p.index == 280 && p.audio?.isRunning == false && p.image?.isProxy == false
  }
  key(126)
  await waitFor("previous") { p.total == 6783 && p.image != nil }
  key(15, "r", cmd: true)
  await waitFor("review mode") { p.reviewing && p.sidebar && p.takes.count == 4 }
  let first = p.takes[0]
  key(40, "k")
  await waitFor("rating and advance") {
    p.ratings.rating(first) == .keep && p.total == 281 && p.image != nil
  }
  key(33, "[", cmd: true)
  await waitFor("return to rated take") { p.current?.id == first.id && p.image != nil }
  key(32, "u")
  await waitFor("clear") { p.ratings.rating(first) == nil }
  key(34, "i", cmd: true)
  await waitFor("inspector") { p.inspecting && w.attachedSheet != nil }
  p.inspecting = false
  await waitFor("dismiss inspector") { w.attachedSheet == nil && w.isKeyWindow }
  key(0, "a")
  await waitFor("group confirmation") {
    p.confirmation?.take.members.count == 3 && w.attachedSheet != nil
  }
  p.confirmation = nil
  await waitFor("cancel group confirmation") {
    w.attachedSheet == nil && w.isKeyWindow && !p.busy && !p.canUndo
  }
  key(11, "b", cmd: true)
  await waitFor("dismiss sidebar") { !p.sidebar }
  print("review count, keys, inspector and sidebar OK")
  print("PASS")
  NSApp.terminate(nil)
}
