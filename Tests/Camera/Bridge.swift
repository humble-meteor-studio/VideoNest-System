// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

// The test runner supplies isolated settings, review storage and a disposable five-file folder.
// Verify only these private copies. Never perform file actions on a supplied original.
@MainActor func smokeBridge(_ app: Playback, _ host: NSWindow) async {
  func fail(_ reason: String) -> Never {
    print("FAIL", reason, "phase", app.phase, "camera", app.cameraActive, "videos",
          app.visibleVideoCount, "index", app.queue?.index ?? -1, "frame", app.camera?.index ?? -1,
          "draws", app.camera?.canvas?.draws ?? -1, "presented", app.camera?.presentedMaster == true,
          "reviewing",app.reviewing, "display", app.displayReady,"canSkip",app.canSkipReview,"review", app.canRate, "key", host.isKeyWindow, "error", app.openError != nil)
    exit(1)
  }
  func check(_ ok: Bool, _ why: String) { if !ok { fail(why) } }
  func delay(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
  func wait(_ why: String, _ ready: () -> Bool) async {
    for _ in 0..<500 {
      if ready() { return }
      await delay(20)
    }
    print("diagnostics: current stamp",app.camera?.current.map(TakeScan.matchesVersion) == true,
          "notice",app.camera?.notice != nil, "canRate",app.camera?.canRate == true)
    fail(why)
  }
  func key(_ code: UInt16, _ text: String = "", down: Bool = true, repeated: Bool = false) {
    guard let event = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: host.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code)
    else { fail("key synthesis") }
    NSApp.sendEvent(event)
  }
  guard let path = ProcessInfo.processInfo.environment["VN_BRIDGE_FOLDER"],
        let profile = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"],
        URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent.hasPrefix("vn-fixture."), path.hasSuffix("/clips"),
        path.dropLast(5) + "session" == profile
  else { fail("isolated test folders required") }
  let dir = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
  let files = try! FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).map { $0.standardizedFileURL }
  let mp4 = dir.appending(path: "A.mp4").standardizedFileURL
  let avi = dir.appending(path: "Z.avi").standardizedFileURL
  let members = files.filter { $0.pathExtension == "insv" }.sorted { $0.path < $1.path }
  check(files.count == 5 && members.count == 3 && files.contains(mp4) && files.contains(avi),
        "test fixtures")
  let menu = NSApp.mainMenu
  NSApp.activate()
  host.makeKeyAndOrderFront(nil)
  UserDefaults.standard.set(true, forKey: "reviewAdvance")
  UserDefaults.standard.set(true, forKey: PlayerPreferences.startPaused)
  app.player.isMuted = true
  func cameraReady() -> Bool {
    app.cameraActive && app.phase == .ready && app.camera?.canRate == true && app.visibleVideoCount == 3
  }
  func ordinaryReady(_ file: URL) -> Bool {
    app.activeFile?.path == file.path && app.phase == .ready && app.visibleVideoCount == 3 && app.displayReady
  }
  app.open([members[2], mp4, members[1], avi, members[0]])
  await wait("camera-first multi-select", cameraReady)
  guard let camera = app.camera, let take = camera.current, let master = take.master else {
    fail("no master")
  }
  check(take.members.count == 3 && camera.muted && camera.audio?.muted == true && !camera.playing,
        "start paused and inherit mute")
  camera.toggleMute()
  check(!app.player.isMuted && !camera.playing, "unmute while paused carries over")
  camera.toggleMute()
  check(app.player.isMuted && camera.muted, "mute returns to ordinary player")
  UserDefaults.standard.set(false, forKey: PlayerPreferences.startPaused)
  print("PASS paused first open and shared mute")
  print("Selected", app.visibleFiles.map { $0.pathExtension }, "first in queue", app.queue?.index ?? -1)
  check(app.visibleFiles.map { $0.path } == [master.path, mp4.path, avi.path], "keep camera-first order")
  app.open([mp4, members[0], avi, members[2], members[1]])
  await wait("ordinary-first multi-select") { ordinaryReady(mp4) }
  check(app.visibleFiles.map { $0.path } == [mp4.path, master.path, avi.path], "keep ordinary-first order")
  // Change a copied lens between multi-selection and open. A transient
  // timestamp change needs a full reopen even if the pair ID remains stable.
  let fm = FileManager.default
  try! fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 90)], ofItemAtPath: master.path)
  check(!TakeScan.matchesVersion(take), "timestamp change invalidates snapshot")
  app.select(master)
  await wait("new file stamp after metadata change") {
    cameraReady() && camera.current?.version != take.version && camera.current?.fingerprint == take.fingerprint
  }
  app.select(mp4)
  await wait("return after changed stamp") { ordinaryReady(mp4) }
  let backup = dir.deletingLastPathComponent().appending(path: "previous-master.insv")
  try! fm.moveItem(at: master, to: backup)
  try! fm.copyItem(at: backup, to: master)
  app.select(master)
  await wait("new identity on replacement") {
    cameraReady() && camera.current?.fingerprint != take.fingerprint && camera.bookmarks.isEmpty
  }
  check(!camera.playing, "changed recording must reopen paused")
  print("PASS changed version and replacement revalidated in a multi-selection")
  app.select(mp4)
  await wait("return after replacement") { ordinaryReady(mp4) }
  for file in members {
    app.open([file])
    await wait("open group member", cameraReady)
    check(app.activeFile == master && app.player.rate == 0, "one group and no ordinary playback")
    app.open([mp4])
    await wait("ordinary siblings") { ordinaryReady(mp4) && camera.image == nil }
  }
  print("PASS mixed selection and direct opens of all three group members")
  app.select(master)
  await wait("before folder open", cameraReady)
  app.open([dir])
  await wait("folder") { app.browser.root == dir && ordinaryReady(mp4) }
  app.startReview()
  await wait("start review") { app.canRate && app.activeFile == mp4 }
  key(125)
  await wait("down to recording") { cameraReady() && app.canRate }
  if camera.playing { key(49, " ") }
  await wait("pause") { !camera.playing }
  camera.seek(25, resume: false)
  await wait("accurate seek") { camera.frame == 25 && app.canRate }
  key(124)
  await wait("hold arrow") { camera.frame >= 28 }
  key(124, down: false)
  await delay(120)
  let after = camera.frame
  await delay(220)
  check(after == camera.frame, "release ended frame stepping")
  key(123)
  key(123, down: false)
  await wait("single back step") { app.canRate && camera.frame == after - 1 }
  for delta in [1, -1] {
    let start = camera.frame
    for _ in 0..<4 { app.stepFrame(delta) }
    await wait("accumulate burst steps") { camera.frame == start + 4 * delta && app.canRate }
  }
  camera.rotate(156, 15)
  camera.zoom(0.7)
  func viewPresented() -> Bool {
    camera.visibleFrame?.pose == ViewPose(camera.direction, mode: camera.mode)
      && camera.visibleFrame?.image.pair.index == camera.frame
  }
  await wait("present bookmark view", viewPresented)
  await wait("ready for Studio") { app.canEditVideo }
  let studioFrame = camera.frame
  let studioDirection = camera.direction
  key(14, "e")
  await wait("E opens Studio") { app.workspace == .studio && app.studioPlayer === camera && camera.cancelStudio != nil }
  await delay(350)
  print("Studio window", host.isKeyWindow, "sheet", host.attachedSheet != nil, "modal", NSApp.modalWindow != nil)
  key(53, "\u{1b}")
  await delay(250)
  print("Studio return", app.workspace, "sheet", host.attachedSheet != nil)
  await wait("cancel Studio") { app.workspace == .player && cameraReady() }
  check(camera.frame == studioFrame && camera.direction == studioDirection, "Studio restores view")
  print("PASS Studio entry and return to the same frame and direction")
  camera.addBookmark()
  guard let mark = camera.bookmarks.first else { fail("add bookmark") }
  key(40, "k")
  key(40, "k", repeated: true)
  await wait("advance to AVI") { ordinaryReady(avi) && app.canRate }
  check(app.reviewed == 1 && app.reviews.status(for: master) == .keep, "exactly one rating")
  key(126)
  await wait("back to recording", cameraReady)
  camera.jump(to: mark)
  await wait("restore bookmark") { !camera.playing && app.canRate && camera.frame == mark.frame
    && camera.direction == mark.view.direction }
  print("PASS navigation, pause, held and single steps, Keep once, automatic advance, bookmark")
  func archiveAndRestore(_ count: Int) async {
    do {
      guard let current = camera.current else { fail("missing group") }
      check(current.members.count == count && current.members.allSatisfy {
              $0.deletingLastPathComponent().standardizedFileURL == dir
            }, "only test copies")
      let moves = RecordingMoves(directory: ReviewStore.storageDirectory, legacy: nil)
      let request = try moves.prepare(current, trash: false, archiveName: "archive")
      app.confirmRecordingMove(request)
      await wait("archive") { !app.fileOperation && app.visibleVideoCount == 2 && app.canUndoTrash }
      app.undoTrash()
      await wait("undo") { !app.fileOperation && app.visibleVideoCount == 3 }
      app.select(master)
      await wait("load after undo", cameraReady)
      check(app.reviews.status(for: master) == .keep && camera.bookmarks.contains(mark),
            "undo keeps rating and bookmark")
    } catch { fail("group move / undo: " + error.localizedDescription) }
  }
  // Check that the ordinary sample controller hands over to this session and
  // relinquishes it when the viewer takes over.
  camera.toggleLockDirection()
  let locked = camera.direction
  let tour = QuickReviewPlan(count: 2, seconds: 2, minimum: 0, sound: false)
  app.quickReview.start(app, plan: tour)
  await wait("camera tour moves away from locked view") {
    camera.tour == .guided && camera.playing && camera.direction != locked && camera.canRate
  }
  key(49, " ")
  await wait("space pauses once") { !camera.playing && camera.tour == nil && !app.quickReview.isRunning }
  app.select(avi)
  await wait("muted AVI after tour") { ordinaryReady(avi) && app.player.isMuted }
  app.select(master)
  await wait("direction restored") { cameraReady() && camera.direction == locked && camera.lockDirection }
  camera.toggleLockDirection()
  app.quickReview.start(app, plan: tour)
  await wait("tour before skip") { camera.tour != nil && camera.playing && camera.canRate }
  app.skip(1)
  await wait("skip leaves tour playing") { camera.tour == nil && camera.playing && camera.canRate }
  camera.pause()
  print("PASS step bursts, tour pause, skip, locked direction and mute across engines")
  app.quickReview.start(app, plan: tour)
  await wait("sample handoff") { camera.tour == .guided && camera.sampleTotal == 2 && app.quickReview.isRunning }
  camera.rotate(1, 0)
  await wait("manual handoff") { camera.tour == nil && !app.quickReview.isRunning && !camera.playing }
  camera.jump(to: mark)
  await wait("sample return") { camera.frame == mark.frame && app.canRate }
  await archiveAndRestore(3)
  app.endReview()
  guard let canvas = camera.canvas else { fail("no canvas") }
  camera.pause()
  camera.reset()
  camera.setMode(.dual)
  await wait("dual view presented", viewPresented)
  let frozen = camera.image
  let rear = canvas.convert(NSPoint(x: canvas.bounds.width * 0.75, y: canvas.bounds.midY), to: nil)
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    let event = NSEvent.mouseEvent(
      with: type, location: rear, modifierFlags: [], timestamp: 0,
      windowNumber: host.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
    if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
  }
  await wait("rear focus") {
    camera.mode == .single && abs(abs(camera.direction.yaw) - 180) < 0.01
      && camera.image === frozen && !camera.playing
  }
  camera.setMode(.panorama)
  await wait("panorama presented", viewPresented)
  print("PASS Quick Review and manual input, precise rear inspection in Dual View")
  func doubleClick(_ surface: Canvas) {
    let point = surface.convert(NSPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
    surface.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                             timestamp: 0, windowNumber: host.windowNumber, context: nil,
                                             eventNumber: 1, clickCount: 2, pressure: 1)!)
  }
  doubleClick(canvas)
  await wait("enter full screen") { host.styleMask.contains(.fullScreen) }
  await delay(900)
  check(camera.mode == .panorama && camera.image === frozen, "double-click keeps projection and frame")
  let proxy = members[0]
  check(proxy.lastPathComponent.hasPrefix("LRV_"), "expected LRV copy")
  let saved = dir.deletingLastPathComponent().appending(path: proxy.lastPathComponent)
  try! FileManager.default.moveItem(at: proxy, to: saved)
  await wait("proxy removed") { cameraReady() && camera.current?.members.count == 2 }
  await archiveAndRestore(2)
  try! FileManager.default.moveItem(at: saved, to: proxy)
  await wait("proxy restored") { cameraReady() && camera.proxy != nil }
  print("PASS full screen, live proxy removal and arrival, two- and three-file archive and undo")
  for i in 0..<50 {
    let file = (i % 2 == 0) ? mp4 : avi
    camera.seek((37 * i) % camera.total, resume: true)
    app.select(file)
    await wait("ordinary switch") { ordinaryReady(file) && camera.image == nil }
    check(camera.audio == nil && host.styleMask.contains(.fullScreen), "release camera")
    app.select(master)
    await wait("camera switch", cameraReady)
    check(app.player.rate == 0 && camera.canvas?.window === host && NSApp.mainMenu === menu,
          "same window, menu and only one audio source")
  }
  guard let last = camera.canvas else { fail("no canvas after switching") }
  doubleClick(last)
  await wait("exit full screen") { !host.styleMask.contains(.fullScreen) }
  await delay(900)
  print("PASS mixed playback, 100 switches with pending seeks and original menu/window")
  RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
}
