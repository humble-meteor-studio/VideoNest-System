// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import AppKit
import Nest360

// Only use disposable copies in the test app. Nothing is opened by extension registration.
@MainActor func smokeBridge(_ player: Playback, _ host: NSWindow, _ camera: CameraReview) async {
  func wait(_ title: String, _ predicate: () -> Bool) async {
    for _ in 0..<300 {
      if predicate() {
        print("PASS", title)
        return
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    print(
      "FAIL", title, player.openError ?? camera.testError ?? "timeout", camera.prepared,
      camera.testWindow?.isVisible == true, player.player.rate)
    exit(1)
  }
  guard let path = ProcessInfo.processInfo.environment["VN_BRIDGE_FOLDER"] else { exit(2) }
  let dir = URL(fileURLWithPath: path, isDirectory: true)
  let files = try! FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
  let ordinary = files.first { $0.pathExtension == "mp4" }!
  let cameraFiles = files.filter { $0.pathExtension == "insv" }.sorted {
    $0.lastPathComponent < $1.lastPathComponent
  }
  precondition(cameraFiles.count == 3)
  let originalMenu = NSApp.mainMenu
  player.player.isMuted = true
  player.open([ordinary])
  await wait("one ordinary clip, camera files excluded") {
    player.phase == .ready && player.visibleVideoCount == 1 && player.player.rate > 0
  }
  let item = player.player.currentItem
  for url in cameraFiles {
    player.open([url])
    await wait("paired recording, separate camera menu, paused ordinary player") {
      camera.prepared && camera.testWindow?.isVisible == true && NSApp.mainMenu !== originalMenu
        && player.player.rate == 0
    }
    camera.testWindow?.performClose(nil)
    await wait("ordinary window and menu restored without reopening movie") {
      camera.testWindow == nil && NSApp.mainMenu === originalMenu
        && player.player.currentItem === item && host.isVisible
    }
  }
  player.togglePlaying()
  await wait("ordinary playback resumes") { player.player.rate > 0 }
  print("PASS mixed folder")
  RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
}
