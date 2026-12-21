// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

/// The preview and writer evaluate the same immutable motion at absolute
/// recording frames. Interpolate through the shortest arc across ±180°.
struct StudioMotion: Equatable, Sendable {
  struct Point: Equatable, Sendable, Identifiable {
    let id: Int
    let view: Direction
  }
  var base: Direction
  private(set) var points: [Point] = []

  mutating func set(_ view: Direction, at frame: Int) {
    remove(at: frame)
    let i = points.firstIndex(where: { $0.id > frame }) ?? points.count
    points.insert(Point(id: frame, view: view), at: i)
  }

  mutating func remove(at frame: Int) {
    points.removeAll { $0.id == frame }
  }

  func view(at frame: Int) -> Direction {
    guard let first = points.first, let last = points.last else { return base }
    if frame <= first.id { return first.view }
    if frame >= last.id { return last.view }
    var a = 0, b = points.count - 1
    while b - a > 1 {
      let i = (a + b) / 2
      if points[i].id <= frame { a = i } else { b = i }
    }
    let left = points[a], right = points[b]
    let t = Double(frame - left.id) / Double(right.id - left.id)
    var arc = (right.view.yaw - left.view.yaw).truncatingRemainder(dividingBy: 360)
    if arc > 180 { arc -= 360 }
    if arc < -180 { arc += 360 }
    return Direction(
      yaw: (left.view.yaw + t * arc).truncatingRemainder(dividingBy: 360),
      pitch: left.view.pitch + t * (right.view.pitch - left.view.pitch),
      fov: left.view.fov + t * (right.view.fov - left.view.fov))
  }
}

struct StudioView: View {
  @ObservedObject var camera: Player
  let close: (URL?) -> Void
  @State private var take: Take?
  @State private var original: CameraPresentation?
  @State private var path = StudioMotion(base: Direction())
  @State private var start = 0
  @State private var last = 0
  @State private var drag: Direction?
  @State private var preview = false
  @State private var discard = false
  @State private var confirm = false
  @State private var destination: URL?
  @State private var saved: URL?
  @State private var error: String?
  @State private var work: Task<Void, Never>?
  @State private var progress = 0.0
  @State private var restored = false

  private var frame: Int { min(end, camera.position) }
  private var end: Int { max(1, (take?.count ?? 2) - 1) }
  private var frames: Range<Int> { start..<(last + 1) }
  private var adjusted: Bool { start != 0 || last != end || !path.points.isEmpty }
  private var view: Direction { path.view(at: frame) }
  private var point: Bool { path.points.contains { $0.id == frame } }

  private var controls: some View {
    VStack(spacing: 8) {
      HStack {
        Button("Cancel", action: cancel)
        Spacer()
        Label("360° Studio", systemImage: "viewfinder").font(.headline)
        Spacer()
        Button("Save Copy…", action: choose)
          .amberPrimary().keyboardShortcut("s")
          .disabled(take == nil || camera.current != take || camera.image == nil)
      }.padding(.horizontal, 12)
      canvas.disabled(take == nil || camera.current != take)
      VStack(spacing: 7) {
        trim
        timeline
        ViewThatFits(in: .horizontal) {
          HStack { transport; Spacer(); angles; Spacer(); points }
          HStack { transport; Spacer(); points; Menu("Adjust View") { angleControls } }
          HStack {
            transport
            Spacer()
            Menu("Camera") {
              angleControls
              Divider()
              Button(point ? "Remove Point" : "Add Point") {
                camera.pause()
                if point { path.remove(at: frame) } else { path.set(view, at: frame) }
              }
              pointMenu
            }
          }
        }
      }
      .disabled(take == nil || camera.current != take)
      .padding(.horizontal, 14).padding(.vertical, 10)
      .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
      .padding(.horizontal, 8)
    }
    .padding(.vertical, 8).background(Color.black).preferredColorScheme(.dark)
    .disabled(work != nil)
  }

  var body: some View {
    controls
    .overlay {
      if work != nil {
        VStack {
          ProgressView("Saving 360° view…", value: progress).frame(width: 220)
          Button("Stop Export") { work?.cancel() }
        }.padding(20).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
      }
    }
    .onAppear {
      open()
      camera.cancelStudio = cancel
    }
    .onChange(of: camera.index) {
      if preview, camera.index >= last {
        camera.pause()
        if camera.index != last { camera.seek(last, resume: false) }
        preview = false
      }
    }
    .onChange(of: camera.playing) { if !camera.playing { preview = false } }
    .onChange(of: camera.current) {
      if take != nil, camera.current != take {
        work?.cancel()
        error = "The recording changed. Reopen it before exporting."
      }
    }
    .onDisappear { camera.cancelStudio = nil; work?.cancel(); restore() }
    #if SWIFT_PACKAGE
    .guideOverlay(confirm || work != nil || saved != nil || (error != nil && destination != nil)
      ? "panorama-export-a-flat-movie" : "")
    #endif
    .onExitCommand(perform: cancel)
    .alert("Discard this camera path?", isPresented: $discard) {
      Button("Keep Editing", role: .cancel) {}
      Button("Discard", role: .destructive) { finish(nil) }
    }
    .alert("Save a flat movie?", isPresented: $confirm) {
      Button("Cancel", role: .cancel) {}
      Button("Export", action: save)
    } message: {
      Text("\(destination?.lastPathComponent ?? "")\n\(stamp(frames.count)) • 1280 × 720 • 29.97 fps\nRe-encode the selected view and audio to H.264 and AAC. The rest of the sphere, motion data and camera metadata are omitted. The original recording stays intact.")
    }
    .alert("Copy saved", isPresented: Binding(get: { saved != nil }, set: { _ in })) {
      Button("Return to Original") { finish(nil) }
      Button("Play Copy") { finish(saved) }
    } message: { Text(saved?.lastPathComponent ?? "") }
    .alert("360° Studio", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("OK") { error = nil }
    } message: { Text(error ?? "") }
  }

  private var canvas: some View {
    GeometryReader { geo in
      let width = min(geo.size.width, geo.size.height * 16 / 9)
      StudioSurface(camera: camera, direction: path.view(at: camera.index))
        .frame(width: width, height: width * 9 / 16)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
          .onChanged { event in
            if drag == nil { camera.pause(); drag = view }
            guard var current = drag else { return }
            let factor = current.fov / max(1, width)
            current.rotate(-event.translation.width * factor, event.translation.height * factor)
            path.set(current, at: frame)
          }.onEnded { _ in drag = nil })
        .accessibilityLabel("360° preview")
        .accessibilityHint("Adjust the view with the Pan, Tilt and Field of View controls.")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var trim: some View {
    HStack {
      Button("In") { camera.pause(); start = frame; last = max(last, start) }
        .disabled(camera.index != frame).keyboardShortcut("i", modifiers: []).help("Start at this frame")
      Button(stamp(start)) { seek(start) }.buttonStyle(.plain).help("Go to start")
      Spacer()
      Text(stamp(frames.count)).foregroundStyle(.secondary).accessibilityLabel("Duration \(stamp(frames.count))")
      Spacer()
      Button(stamp(last + 1)) { seek(last) }.buttonStyle(.plain).help("Go to last included frame")
      Button("Out") { camera.pause(); last = frame; start = min(start, last) }
        .disabled(camera.index != frame).keyboardShortcut("o", modifiers: []).help("End after this frame")
    }.monospacedDigit()
  }

  private var timeline: some View {
    GeometryReader { area in
      let length = max(1, area.size.width - 16)
      let step = length / CGFloat(end)
      ZStack(alignment: .leading) {
        Capsule().fill(EditSurfaceStyle.overlayAccent.opacity(0.5))
          .frame(width: max(2, CGFloat(last - start) * step), height: 7)
          .offset(x: 8 + CGFloat(start) * step)
        Slider(value: Binding(get: { Double(frame) }, set: { seek(Int($0.rounded())) }),
               in: 0...Double(end), step: 1)
          .amberControl().accessibilityLabel("Recording frame").accessibilityValue(stamp(frame))
        ForEach(path.points) { p in
          Image(systemName: "diamond.fill").font(.system(size: 8))
            .foregroundStyle(frames.contains(p.id) ? EditSurfaceStyle.key : Color.gray)
            .offset(x: 4 + CGFloat(p.id) * step, y: 10)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
    }.frame(height: 24)
      .previewScrub {
        guard take != nil, work == nil else { return nil }
        let fps = 30_000.0 / 1_001.0
        return PreviewScrub(Double(frame)/fps,bounds:0...Double(end)/fps,present:{ seconds, _ in
          seek(Int((seconds * fps).rounded()))
        })
      }
  }

  private var transport: some View {
    HStack {
      Button { seek(frame - 1) } label: { Label("Previous frame", systemImage: "backward.frame.fill") }
        .keyboardShortcut(.leftArrow, modifiers: [])
      Button(action: toggle) {
        Label(camera.playing ? "Pause" : "Preview Selection", systemImage: camera.playing ? "pause.fill" : "play.fill")
      }.keyboardShortcut(.space, modifiers: [])
      Button { seek(frame + 1) } label: { Label("Next frame", systemImage: "forward.frame.fill") }
        .keyboardShortcut(.rightArrow, modifiers: [])
      Text(stamp(frame)).monospacedDigit()
    }.labelStyle(.iconOnly)
  }

  private var points: some View {
    HStack {
      Button {
        camera.pause()
        if point { path.remove(at: frame) } else { path.set(view, at: frame) }
      } label: {
        Label(point ? "Remove Point" : "Add Point", systemImage: point ? "minus.diamond" : "plus.diamond")
      }.help("Changing the view adds or updates a point at this frame.")
      Menu { pointMenu } label: {
        Text(path.points.count == 1 ? "1 point" : "\(path.points.count) points")
      }.fixedSize()
    }
  }

  /// Copy poses into the local path only. A 360° view with a different
  /// motion setting would not match its saved direction on the projected frame.
  private var compatible: [ViewBookmark] {
    camera.bookmarks.filter {
      $0.view.valid && $0.view.mode == .single && (0...end).contains($0.frame)
        && ($0.motionEnabled ?? false) == (original?.motion != nil)
    }
  }

  @ViewBuilder private var pointMenu: some View {
    Menu("Import Saved Views") {
      let marks = compatible
      if marks.isEmpty {
        Text("No matching single views with this motion setting")
      } else {
        Button("Add All at Empty Frames") {
          guard let take, TakeScan.stillCurrent(take) else { error = "Reopen the original recording."; return }
          camera.pause()
          for mark in marks where !path.points.contains(where: { $0.id == mark.frame }) {
            path.set(mark.view.direction, at: mark.frame)
          }
        }
        Divider()
        ForEach(marks) { mark in
          Button("\(stamp(mark.frame)) • \(Int(mark.view.yaw.rounded()))°") {
            guard let take, TakeScan.stillCurrent(take) else { error = "Reopen the original recording."; return }
            path.set(mark.view.direction, at: mark.frame)
            seek(mark.frame)
          }
        }
      }
    }
    ForEach(path.points) { p in
      Button("Go to \(stamp(p.id))") { seek(p.id) }
    }
    if !path.points.isEmpty {
      Divider()
      Button("Clear Points") { camera.pause(); path = StudioMotion(base: path.base) }
    }
    Button("Use Full Recording") { start = 0; last = end }
  }

  private var angles: some View {
    HStack {
      angle("Pan", \.yaw, -360...360)
      angle("Tilt", \.pitch, -90...90)
      angle("FOV", \.fov, 30...115)
    }
  }

  private func angle(_ name: String, _ key: WritableKeyPath<Direction, Double>, _ bounds: ClosedRange<Double>) -> some View {
    Stepper("\(name) \(Int(view[keyPath: key].rounded()))°", value: Binding(
      get: { view[keyPath: key] },
      set: { value in
        camera.pause()
        var adjusted = view
        adjusted[keyPath: key] = value
        path.set(adjusted, at: frame)
      }), in: bounds, step: 1).monospacedDigit().fixedSize()
  }

  @ViewBuilder private var angleControls: some View {
    Button("Pan Left") { nudge(-5, 0, 1) }
    Button("Pan Right") { nudge(5, 0, 1) }
    Button("Tilt Up") { nudge(0, 5, 1) }
    Button("Tilt Down") { nudge(0, -5, 1) }
    Button("Zoom In") { nudge(0, 0, 0.95) }
    Button("Zoom Out") { nudge(0, 0, 1.05) }
  }

  private func nudge(_ x: Double, _ y: Double, _ factor: Double) {
    camera.pause()
    var next = view
    next.rotate(x, y)
    next.zoom(factor)
    path.set(next, at: frame)
  }

  private func stamp(_ frame: Int) -> String {
    let ms = Int((Double(frame) / frameRate * 1000).rounded())
    return String(format: "%02d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
  }

  private func open() {
    guard take == nil else { return }
    guard let current = camera.current, current.reviewable,
          let visible = camera.visibleFrame, !visible.image.isProxy else {
      error = "Wait for the original lens pair to load, then reopen 360° Studio."
      return
    }
    take = current
    original = visible
    camera.freeze(visible)
    path = StudioMotion(base: visible.pose.direction)
    last = current.count - 1
  }

  private func seek(_ index: Int) {
    preview = false
    camera.seek(max(0, min(index, end)), resume: false)
  }

  private func toggle() {
    if camera.playing { camera.pause(); preview = false }
    else if start == last { seek(start) }
    else { preview = true; camera.seek(start, resume: true) }
  }

  private func restore() {
    guard !restored else { return }
    restored = true
    if let original, camera.current == take { camera.freeze(original) }
  }

  private func finish(_ file: URL?) { restore(); close(file) }

  private func cancel() {
    camera.pause()
    if let work { work.cancel() }
    else if adjusted && take != nil { discard = true }
    else { finish(nil) }
  }

  private func choose() {
    camera.pause()
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.quickTimeMovie]
    panel.isExtensionHidden = false
    panel.nameFieldStringValue = "VideoNest View.mov"
    panel.message = "Choose a new name. Existing files cannot be replaced."
    let validator = StudioName()
    panel.delegate = validator
    guard withExtendedLifetime(validator, { panel.runModal() }) == .OK, let url = panel.url else { return }
    destination = url
    confirm = true
  }

  private func save() {
    guard let take, camera.current == take, let destination,
          let shader = Bundle.main.url(forResource: "Sphere", withExtension: "metal")
    else { error = "The recording or projection shader is unavailable."; return }
    let snapshot = path
    let interval = frames
    let smoothing = original?.motion
    progress = 0
    work = Task {
      defer { work = nil }
      do {
        try await StudioExport.save(take: take, frames: interval, direction: { snapshot.view(at: $0) },
                                    motion: smoothing, shader: shader, to: destination) { fraction in
          Task { @MainActor in progress = fraction }
        }
        saved = destination
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}

final class StudioName: NSObject, NSOpenSavePanelDelegate {
  func panel(_ sender: Any, validate url: URL) throws {
    var info = stat()
    guard lstat(url.path, &info) != 0, errno == ENOENT else { throw MovieDestination.Failure.exists }
  }
}

/// Preserve the original player's view mode, locked direction and saved
/// bookmarks. Only the displayed lens pair and audio clock are shared.
private struct StudioSurface: NSViewRepresentable {
  let camera: Player
  let direction: Direction

  func makeNSView(context: Context) -> Preview {
    let surface = Preview(frame: .zero, device: camera.gpu.device)
    surface.isPaused = true
    surface.enableSetNeedsDisplay = true
    surface.colorPixelFormat = .bgra8Unorm
    return surface
  }

  func updateNSView(_ surface: Preview, context: Context) {
    surface.camera = camera
    surface.direction = direction
    surface.needsDisplay = true
  }

  final class Preview: MTKView {
    weak var camera: Player?
    var direction = Direction()
    override func draw(_ dirtyRect: NSRect) {
      guard let camera, let pair = camera.image, let drawable = currentDrawable else { return }
      do {
        let command = try camera.gpu.encode(pair, direction: direction, target: drawable.texture,
                                            mode: .single, motion: camera.smoothing)
        command.present(drawable)
        command.commit()
      } catch { camera.notice = Notice(text: "Cannot render the selected view.") }
    }
  }
}
