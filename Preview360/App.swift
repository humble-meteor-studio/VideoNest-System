// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct VideoSurface: NSViewRepresentable {
  @ObservedObject var player: Player
  func makeNSView(context: Context) -> Canvas { Canvas(player) }
  func updateNSView(_ view: Canvas, context: Context) { view.needsDisplay = true }
}

extension ViewMode {
  var symbol: String {
    switch self {
    case .single: "view.3d"
    case .dual: "rectangle.split.2x1"
    case .panorama: "pano"
    case .planet: "globe"
    }
  }
}
struct PlayerUI: View {
  @ObservedObject var player: Player
  func button(_ icon: String, _ title: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).frame(width: 24, height: 26).contentShape(Rectangle())
    }
    .buttonStyle(.plain).help(title).accessibilityLabel(title)
  }
  func time(_ frame: Int) -> String {
    let t = Int(Double(frame) / frameRate)
    return String(format: "%02d:%02d", t / 60, t % 60)
  }
  @ViewBuilder var viewOverlay: some View {
    if let tour = player.tour {
      Button {
        player.stopSamples()
      } label: {
        Label(
          "\(tour == .guided ? "Guided Tour" : "Slow Pan")  ·  \(player.sampleNumber) / \(player.sampleTotal)",
          systemImage: "stop.fill"
        )
        .font(.callout.weight(.medium)).monospacedDigit().padding(.horizontal, 16).padding(
          .vertical, 8)
      }.buttonStyle(.plain).glassEffect().help("Stop samples and inspect this frame")
        .accessibilityLabel("Stop samples")
    } else if player.controls && player.mode != .single {
      if player.mode == .dual {
        HStack(spacing: 0) {
          ForEach([0, 180], id: \.self) { offset in
            let heading = (Int(player.direction.yaw.rounded()) + offset + 720) % 360
            Text(heading == 0 ? "Front" : heading == 180 ? "Rear" : "\(heading)°")
              .font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 6)
              .glassEffect().frame(maxWidth: .infinity)
          }
        }.allowsHitTesting(false)
      } else {
        Text(player.mode.title + "  ·  Click to inspect").font(.callout.weight(.medium))
          .padding(.horizontal, 14).padding(.vertical, 6).glassEffect().allowsHitTesting(false)
      }
    }
  }

  var bar: some View {
    HStack(spacing: 10) {
      button("sidebar.left", "Recordings (⌘B)") {
        player.sidebar.toggle()
        player.activate()
      }
      button("folder", "Open recording or folder (⌘O)", player.choose)
      button("info.circle", "File Inspector (⌘I)") { player.inspecting = true }
      Menu {
        Picker("View", selection: Binding(get: { player.mode }, set: player.setMode)) {
          ForEach(ViewMode.allCases, id: \.self) { mode in
            Label(mode.title, systemImage: mode.symbol).tag(mode)
          }
        }.pickerStyle(.inline)
        Divider()
        ViewChoices(player: player)
        Toggle(
          player.loadingMotion ? "Reading Motion…" : "Motion Smoothing (Experimental)",
          isOn: Binding(get: { player.smoothing != nil }, set: { _ in player.toggleMotion() })
        )
        .disabled(!player.canSmooth)
        Divider()
        if player.tour != nil {
          Button("Stop Samples", systemImage: "stop.fill") { player.stopSamples() }
        } else {
          Menu("Play Samples") { SampleChoices(player: player) }
        }
      } label: {
        Image(systemName: player.mode.symbol).frame(width: 24, height: 26)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("View and Play Samples").accessibilityLabel("View and Play Samples")
      button(
        player.playing ? "pause.fill" : "play.fill", player.playing ? "Pause" : "Play",
        player.toggle)
      button(
        player.audioUnavailable
          ? "speaker.slash" : (player.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"),
        player.audioUnavailable ? "Audio unavailable" : (player.muted ? "Unmute (M)" : "Mute (M)")
      ) {
        player.muted.toggle()
        player.activate()
      }.disabled(player.audioUnavailable)
      Text(time(player.position)).monospacedDigit()
      Slider(
        value: Binding(
          get: { Double(player.position) }, set: { player.scrub(Int($0.rounded()), final: false) }),
        in: 0...Double(max(player.total - 1, 1)),
        onEditingChanged: { editing in if !editing { player.scrub(player.position, final: true) } }
      )
      .accessibilityLabel("Playback position")
      Text(time(player.total)).monospacedDigit()
      Divider().frame(height: 18)
      button("location.north.circle", "Reset view (⌘0)", player.reset)
        .rotationEffect(.degrees(-player.direction.yaw))
      Text("\((Int(player.direction.yaw.rounded())%360+360)%360)°")
        .monospacedDigit().frame(width: 34, alignment: .trailing).help(
          "Heading relative to the starting view")
      button("arrow.up.left.and.arrow.down.right", "Toggle full screen", player.fullscreen)
    }
    .font(.system(size: 14, weight: .medium))
    .padding(.horizontal, 20).padding(.vertical, 11)
    .glassEffect(.regular, in: Capsule())
    .frame(maxWidth: 740)
    .padding(18)
    .onHover { player.hovering($0) }
  }
  var body: some View {
    GeometryReader { geo in
      let wide = geo.size.width > 900
      ZStack(alignment: .bottom) {
        Color.black
        if player.image != nil {
          let inset: CGFloat = player.sidebar && wide && player.mode != .single ? 309 : 0
          VideoSurface(player: player).padding(.leading, inset)
            .overlay(alignment: .top) {
              VStack(spacing: 8) {
                viewOverlay
                if let feedback = player.bookmarkFeedback {
                  Label(feedback, systemImage: "bookmark.fill")
                    .font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 7)
                    .glassEffect().allowsHitTesting(false)
                }
              }.padding(.leading, inset).padding(.top, 16)
            }
          if player.controls {
            bar.padding(.leading, wide && player.sidebar ? 300 : 0)
              .transition(.move(edge: .bottom).combined(with: .opacity))
          }
          if let warning = player.current?.issue {
            Button {
              player.inspecting = true
            } label: {
              Label(warning, systemImage: "exclamationmark.triangle")
                .font(.callout).multilineTextAlignment(.leading).padding(10)
            }.buttonStyle(.plain).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
              .padding(.leading, player.sidebar ? 300 : 0).padding(12).padding(
                .top, player.mode == .single && player.tour == nil ? 0 : 44
              )
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          }
        } else {
          VStack(spacing: 16) {
            if player.loading {
              ProgressView().controlSize(.large)
              if player.busy { Text("Checking recording files…") }
            } else {
              Image(systemName: player.message == nil ? "view.3d" : "exclamationmark.triangle")
                .font(.system(size: 40, weight: .light)).foregroundStyle(.secondary)
              Text(player.message == nil ? "360° Preview" : "Cannot open this recording").font(
                .title2.bold())
              Text(
                player.message
                  ?? "Open an Insta360 ONE R video or a folder of paired originals."
              )
              .foregroundStyle(.secondary).multilineTextAlignment(.center)
              Button("Open Recording…", action: player.choose).buttonStyle(.glassProminent)
                .controlSize(.large)
              if !player.sidebar && (!player.takes.isEmpty || player.canUndo) {
                Button("Show Recordings") { player.sidebar = true }
              }
              Text("Drag to look around  ·  Pinch to zoom  ·  ⌘0 to reset")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 10)
            }
          }.padding(.horizontal, 16).padding(.leading, player.sidebar ? 300 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .overlay(alignment: .leading) {
        if player.sidebar {
          ReviewPanel(player: player, ratings: player.ratings)
            .padding(12).padding(.bottom, !wide && player.image != nil ? 76 : 0)
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
      }
      .animation(.easeInOut(duration: 0.23), value: player.sidebar)
      .animation(.easeInOut(duration: 0.23), value: player.controls)
    }
    .sheet(isPresented: $player.inspecting) { TakeInspector(player: player) }
    .sheet(item: $player.confirmation) { intent in
      VStack(alignment: .leading, spacing: 14) {
        Text(intent.trash ? "Move recording to Trash?" : "Archive recording?").font(.title2.bold())
        Text(
          intent.trash
            ? "All files below will move to the Trash together."
            : "Move all files below to the “\(player.keys.archiveName)” subfolder.")
        ForEach(intent.take.members, id: \.self) { file in
          Label(
            file.lastPathComponent,
            systemImage: file.lastPathComponent.hasPrefix("LRV_") ? "film" : "video")
        }
        Text(
          "You can undo this move while this folder is open, as long as all files remain in place."
        ).foregroundStyle(.secondary)
        HStack {
          Spacer()
          Button("Cancel") { player.confirmation = nil }.keyboardShortcut(.cancelAction)
          Button(
            intent.trash ? "Move to Trash" : "Archive", role: intent.trash ? .destructive : nil
          ) {
            player.confirmMove(intent)
          }.disabled(player.busy || player.current != intent.take)
        }
      }.padding(24).frame(width: 470)
    }
    .sheet(item: $player.notice) { notice in
      VStack(alignment: .leading, spacing: 14) {
        Label("Recording needs attention", systemImage: "exclamationmark.triangle").font(.headline)
        ScrollView {
          Text(verbatim: notice.text).textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Spacer()
          if notice.note != nil {
            Button("Remind Me Next Launch") { player.notice = nil }
            Button("I Checked the Files") { player.acknowledgeNotice(notice) }
          } else {
            Button("OK") { player.notice = nil }.keyboardShortcut(.defaultAction)
          }
        }
      }.padding(24).frame(width: 480, height: 240)
    }
    .frame(minWidth: 550, minHeight: 320)
    .preferredColorScheme(.dark)
    .dropDestination(for: URL.self) { urls, _ in
      if let url = urls.first {
        player.open(url)
        return true
      }
      return false
    }
  }
}

#if !EMBEDDED_360
  @main
#endif
@MainActor
final class Preview: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard let player, !player.busy, window?.attachedSheet == nil else { return false }
    switch item.action {
    case #selector(capture), #selector(sheet): return player.canExportPNG
    case #selector(addMark): return player.canBookmark
    case #selector(smooth):
      item.state = player.smoothing == nil ? .off : .on
      item.title = player.loadingMotion ? "Reading Motion…" : "Motion Smoothing (Experimental)"
      return player.canSmooth
    case #selector(remember):
      item.state = player.rememberView ? .on : .off
      return !player.lockDirection
    case #selector(lock):
      item.state = player.lockDirection ? .on : .off
      return true
    case #selector(trash):
      return player.trashAvailable && player.current?.issue == nil && player.movie != nil
    case #selector(archive):
      return player.current?.issue == nil && player.movie != nil
    case #selector(pickMode):
      item.state = ViewMode.allCases[item.tag] == player.mode ? .on : .off
      return player.movie != nil
    case #selector(startTour): return player.movie != nil
    case #selector(stopTour): return player.tour != nil
    case #selector(previousRated): return player.reviewing
    case #selector(inspect): return player.current != nil
    case #selector(undoMove): return player.canUndo
    default: return true
    }
  }
  var player: Player?
  var window: NSWindow?
  var monitor: Any?
  var initial: URL?
  var cameraMenu: NSMenu?
  var onActivate: (() -> Void)?
  var onClose: (() -> Void)?
  static func main() {
    let app = NSApplication.shared
    let delegate = Preview()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    guard let url = urls.first, url.isFileURL else { return }
    if let player { player.open(url) } else { initial = url }
  }
  func applicationDidFinishLaunching(_ notification: Notification) { present() }

  func present() {
    do {
      guard let shader = Bundle.main.url(forResource: "Sphere", withExtension: "metal") else {
        throw PreviewError("Missing Metal shader.")
      }
      let gpu = try Renderer(shader: shader)
      #if PREVIEW_TEST || BRIDGE_TEST
        let player = Player(gpu: gpu)
      #else
        let journal = MoveJournal(
          directory: URL.applicationSupportDirectory.appending(
            path: "app.humblemeteor.videonest.preview360"))
        let player = Player(
          gpu: gpu, journal: journal, resumeStore: ResumeStore(directory: journal.directory))
      #endif
      self.player = player
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1060, height: 650),
        styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
        defer: false)
      self.window = window
      player.window = window
      window.isReleasedWhenClosed = false
      window.title = "VideoNest System 3.0.0 · 360° Preview 6"
      window.collectionBehavior = [.fullScreenPrimary]
      window.isRestorable = false
      window.tabbingMode = .disallowed
      window.minSize = NSSize(width: 560, height: 380)
      window.appearance = NSAppearance(named: .darkAqua)
      window.delegate = self
      window.contentView = NSHostingView(rootView: PlayerUI(player: player))
      window.setContentSize(NSSize(width: 1060, height: 650))
      window.center()
      let main = NSMenu()
      let app = NSMenu()
      app.addItem(
        withTitle: "Quit VideoNest 360° Preview", action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q")
      main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app
      let file = NSMenu(title: "File")
      file.addItem(withTitle: "Open Recording…", action: #selector(openFile), keyEquivalent: "o")
        .target = self
      file.addItem(
        withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
      file.addItem(.separator())
      file.addItem(withTitle: "File Inspector", action: #selector(inspect), keyEquivalent: "i")
        .target = self
      file.addItem(withTitle: "Capture View…", action: #selector(capture), keyEquivalent: "")
        .target = self
      file.addItem(withTitle: "360° Contact Sheet…", action: #selector(sheet), keyEquivalent: "")
        .target = self
      file.addItem(.separator())
      file.addItem(withTitle: "Archive Recording…", action: #selector(archive), keyEquivalent: "")
        .target = self
      file.addItem(
        withTitle: "Move Recording to Trash…", action: #selector(trash), keyEquivalent: "\u{8}"
      ).target = self
      file.addItem(
        withTitle: "Undo Recording Move", action: #selector(undoMove), keyEquivalent: "z"
      ).target = self
      main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = file
      let view = NSMenu(title: "View")
      view.addItem(withTitle: "Toggle Recordings", action: #selector(sidebar), keyEquivalent: "b")
        .target = self
      view.addItem(withTitle: "Toggle Review Mode", action: #selector(review), keyEquivalent: "r")
        .target = self
      view.addItem(.separator())
      for (i, mode) in ViewMode.allCases.enumerated() {
        let item = view.addItem(
          withTitle: mode.title, action: #selector(pickMode(_:)), keyEquivalent: String(i + 1))
        item.target = self
        item.tag = i
      }
      view.addItem(.separator())
      view.addItem(withTitle: "Remember View", action: #selector(remember), keyEquivalent: "")
        .target = self
      view.addItem(withTitle: "Lock Direction", action: #selector(lock), keyEquivalent: "").target =
        self
      view.addItem(withTitle: "Add 360° Bookmark", action: #selector(addMark), keyEquivalent: "d")
        .target = self
      let marks = NSMenu(title: "360° Bookmarks")
      marks.delegate = self
      view.addItem(withTitle: marks.title, action: nil, keyEquivalent: "").submenu = marks
      view.addItem(.separator())
      view.addItem(
        withTitle: "Motion Smoothing (Experimental)", action: #selector(smooth), keyEquivalent: ""
      ).target = self
      let samples = NSMenu(title: "Play Samples")
      for (i, title) in ["Guided Tour", "Slow Pan"].enumerated() {
        let item = samples.addItem(
          withTitle: title, action: #selector(startTour(_:)), keyEquivalent: "")
        item.target = self
        item.tag = i
      }
      samples.addItem(withTitle: "Stop Samples", action: #selector(stopTour), keyEquivalent: "")
        .target = self
      view.addItem(withTitle: "Play Samples", action: nil, keyEquivalent: "").submenu = samples
      view.addItem(
        withTitle: "Previous Rated Recording", action: #selector(previousRated), keyEquivalent: "["
      ).target = self
      view.addItem(.separator())
      view.addItem(withTitle: "Reset View", action: #selector(reset), keyEquivalent: "0").target =
        self
      view.addItem(
        withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
        keyEquivalent: "f"
      ).keyEquivalentModifierMask = [.command, .control]
      main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = view
      cameraMenu = main
      NSApp.mainMenu = main
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak player] event in
        guard let player, player.window?.isKeyWindow == true, player.window?.attachedSheet == nil
        else { return event }
        return player.key(event) ? nil : event
      }
      window.makeKeyAndOrderFront(nil)
      NSApp.activate()
      #if BRIDGE_TEST
        player.muted = true
        if let url = initial { player.open(url) }
      #elseif PREVIEW_TEST
        player.muted = true
        Task { await smoke(player, window) }
      #else
        if let url = initial { player.open(url) }
      #endif
    } catch {
      #if PREVIEW_TEST || BRIDGE_TEST
        print(error)
        exit(1)
      #else
        NSAlert(error: error).runModal()
        #if !EMBEDDED_360
          NSApp.terminate(nil)
        #endif
      #endif
    }
  }
  @objc func smooth() { player?.toggleMotion() }
  @objc func remember() { player?.toggleRememberView() }
  @objc func lock() { player?.toggleLockDirection() }
  @objc func addMark() { player?.addBookmark() }
  @objc func capture() { player?.exportPNG(.capture) }
  @objc func sheet() { player?.exportPNG(.sheet) }
  @objc func pickMode(_ item: NSMenuItem) { player?.setMode(ViewMode.allCases[item.tag]) }
  @objc func startTour(_ item: NSMenuItem) { player?.playSamples(TourStyle.allCases[item.tag]) }
  @objc func stopTour() { player?.stopSamples() }
  @objc func previousRated() { player?.previousRated() }
  @objc func inspect() { if player?.current != nil { player?.inspecting = true } }
  @objc func sidebar() { player?.sidebar.toggle() }
  @objc func review() { player?.reviewing.toggle() }
  @objc func archive() { player?.requestMove(trash: false) }
  @objc func trash() { player?.requestMove(trash: true) }
  @objc func undoMove() { player?.undoMove() }
  func windowShouldClose(_ sender: NSWindow) -> Bool { player?.busy != true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    player?.busy == true ? .terminateCancel : .terminateNow
  }
  @objc func openFile() { player?.choose() }
  @objc func reset() { player?.reset() }
  func applicationWillTerminate(_ notification: Notification) { player?.shutdown() }
  func windowWillClose(_ notification: Notification) {
    player?.shutdown()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    onClose?()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func windowDidBecomeKey(_ notification: Notification) {
    onActivate?()
    if let cameraMenu { NSApp.mainMenu = cameraMenu }
    player?.canvas?.needsDisplay = true
  }
  func windowDidEnterFullScreen(_ notification: Notification) {
    player?.canvas?.needsDisplay = true
    player?.activate()
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    player?.canvas?.needsDisplay = true
    player?.activate()
  }
}

extension Preview: NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let player, !player.bookmarks.isEmpty else {
      menu.addItem(withTitle: "No Bookmarks", action: nil, keyEquivalent: "")
      return
    }
    let remove = NSMenu(title: "Remove Bookmark")
    for mark in player.bookmarks {
      for (parent, action) in [
        (menu, #selector(jumpToMark(_:))), (remove, #selector(removeMark(_:))),
      ] {
        let item = parent.addItem(withTitle: mark.title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = mark.id
      }
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: remove.title, action: nil, keyEquivalent: "").submenu = remove
  }
  private func mark(_ item: NSMenuItem) -> ViewBookmark? {
    guard let id = item.representedObject as? UUID else { return nil }
    return player?.bookmarks.first { $0.id == id }
  }
  @objc func jumpToMark(_ item: NSMenuItem) {
    if let mark = mark(item) { player?.jump(to: mark) }
  }
  @objc func removeMark(_ item: NSMenuItem) {
    if let mark = mark(item) { player?.removeBookmark(mark) }
  }
}

#if EMBEDDED_360
  /// Keep the paired-file queue and its move confirmations separate from ordinary files.
  @MainActor public final class CameraReview {
    private var controller: Preview?
    public init() {}
    #if BRIDGE_TEST
      public var prepared: Bool {
        controller?.player?.image != nil && controller?.player?.takes.count == 1
      }
      public var testWindow: NSWindow? { controller?.window }
      public var testError: String? { controller?.player?.message }
    #endif
    public var busy: Bool { controller?.player?.busy == true }
    public func show(_ url: URL?, activate: @escaping () -> Void, close: @escaping () -> Void) {
      // Opening from Finder is possible before AppKit brings the window to the front.
      if let controller, let window = controller.window {
        activate()
        NSApp.mainMenu = controller.cameraMenu
        window.makeKeyAndOrderFront(nil)
        guard window.attachedSheet == nil, !busy else { return }
        if let url { controller.player?.open(url) } else { controller.player?.choose() }
        return
      }
      let preview = Preview()
      preview.initial = url
      preview.onActivate = activate
      preview.onClose = { [weak self] in
        self?.controller = nil
        close()
      }
      preview.present()
      guard preview.window != nil else { return }
      activate()
      controller = preview
      if url == nil { preview.player?.choose() }
    }
    public func pause() {
      if let player = controller?.player, player.playing { player.pause() }
    }
    public func shutdown() { controller?.player?.shutdown() }
  }
#endif
