// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AppKit
import CoreText
import Darwin
import ImageIO
import Metal
import UniformTypeIdentifiers

enum PNGKind {
  case capture, sheet
}

@MainActor extension Player {
  var canExportPNG: Bool {
    !loading && !loadingMotion && notice == nil
      && window?.attachedSheet == nil && canvas?.scrubbing == false
      && image?.isProxy == false && index == position && current?.playable == true
      && current?.issue == nil && current?.master == movie?.masterURL
  }

  func copyFrame() {
    guard canExport, let visibleFrame,
      let shader = Bundle.main.url(forResource: "Sphere", withExtension: "metal")
    else { return }
    freeze(visibleFrame)
    let job = PNGExport.view(visibleFrame.image, visibleFrame.pose.direction, visibleFrame.pose.mode, visibleFrame.size)
    let motion = visibleFrame.motion
    let token = presentation
    let change = NSPasteboard.general.changeCount
    let work = Task.detached(priority: .userInitiated) {
      try await job.data(shader: shader, motion: motion)
    }
    Task { [weak self] in
      let result = await work.result
      guard let self, self.presentation == token, NSPasteboard.general.changeCount == change else { return }
      if case .success(let png) = result {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setData(png, forType: .png) { return }
      }
      self.notice = Notice(text: "Could not copy the current frame.")
    }
  }

  func exportPNG(_ kind: PNGKind) {
    guard canExport, let window, let visibleFrame, let current,
      let shader = Bundle.main.url(forResource: "Sphere", withExtension: "metal")
    else { return }
    // Snapshot when the command is invoked, before opening the sheet.
    freeze(visibleFrame)
    let motion = visibleFrame.motion
    let job: PNGExport =
      kind == .capture
      ? .view(visibleFrame.image, visibleFrame.pose.direction, visibleFrame.pose.mode, visibleFrame.size)
      : .sheet(current)
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.nameFieldStringValue =
      kind == .capture
      ? "VideoNest View \(index + 1).png" : "VideoNest 360 Contact Sheet.png"
    panel.message =
      kind == .capture
      ? "Save the current view without controls as a new PNG."
      : "Save four directions at up to five times as a new PNG."
    let validator = NewPNG()
    panel.delegate = validator
    panel.beginSheetModal(for: window) { [weak self, validator] response in
      _ = validator  // The panel delegate is weak.
      guard response == .OK, let url = panel.url, let self else { return }
      let progress = NSAlert()
      progress.messageText = kind == .capture ? "Saving view…" : "Creating contact sheet…"
      progress.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      let work = Task.detached(priority: .userInitiated) {
        try await job.write(to: url, shader: shader, motion: motion)
      }
      progress.beginSheetModal(for: window) { _ in work.cancel() }
      Task {
        let result = await work.result
        if progress.window.sheetParent === window { window.endSheet(progress.window) }
        if case .failure(let error) = result, !(error is CancellationError), self.notice == nil {
          self.notice = Notice(
            text: (error as? PreviewError)?.errorDescription
              ?? "Could not save this image. Choose a new name in a writable folder and try again.")
        }
      }
    }
  }
}

private final class NewPNG: NSObject, NSOpenSavePanelDelegate {
  func panel(_ sender: Any, validate url: URL) throws {
    try PNGExport.checkName(url)
  }
}

enum PNGExport: Sendable {
  case view(Surfaces, Direction, ViewMode, CGSize)
  case sheet(Take)

  private static let unavailable = PreviewError(
    "Cannot render this image. Try again with the original recording.")
  private static let collision = PreviewError("That name is already in use. Choose a new filename.")
  private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
  private static let format =
    CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue

  static func checkName(_ url: URL) throws {
    guard url.isFileURL, url.pathExtension.lowercased() == "png",
      TakeScan.candidateID(url.lastPathComponent) == nil
    else {
      throw PreviewError("Choose a PNG filename without a camera recording ID.")
    }
    var info = stat()
    if lstat(url.path, &info) == 0 { throw collision }
    if errno != ENOENT { throw PreviewError("Cannot access the destination folder.") }
  }

  func write(to url: URL, shader: URL, motion: MotionTrack? = nil) async throws {
    try Task.checkCancellation()
    try Self.checkName(url)
    let png = try await data(shader: shader, motion: motion)
    try Self.commit(png, to: url)
  }

  func data(shader: URL, motion: MotionTrack? = nil) async throws -> Data {
    try Task.checkCancellation()
    let gpu = try Renderer(shader: shader)
    let image: CGImage
    switch self {
    case .view(let source, let direction, let mode, let size):
      guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) >= 1
      else { throw Self.unavailable }
      let scale = min(1.0, 4096 / max(size.width, size.height))
      image = try Self.frame(
        gpu, source, direction, mode,
        Int((size.width * scale).rounded()), Int((size.height * scale).rounded()), motion)
    case .sheet(let take):
      image = try await Self.contactSheet(gpu, take, motion)
    }
    try Task.checkCancellation()
    // Encode only freshly rendered pixels. Never propagate the camera's attachments.
    let bytes = NSMutableData()
    guard
      let writer = CGImageDestinationCreateWithData(
        bytes, UTType.png.identifier as CFString, 1, nil)
    else { throw Self.unavailable }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw Self.unavailable }
    return try Self.pixelsOnly(bytes as Data)
  }

  // ImageIO synthesizes EXIF even for a brand new bitmap. Copy only whole
  // image and color chunks, preserving their CRCs and dropping other metadata.
  private static func pixelsOnly(_ png: Data) throws -> Data {
    let allowed: Set<String> = [
      "IHDR", "PLTE", "IDAT", "IEND", "sRGB", "iCCP", "gAMA", "cHRM", "cICP", "tRNS",
    ]
    var result = Data(png.prefix(8))
    var i = 8
    while i + 12 <= png.count {
      let length = png[i..<(i + 4)].reduce(0) { $0 * 256 + Int($1) }
      let end = i + length + 12
      guard end <= png.count else { throw unavailable }
      let kind = String(decoding: png[(i + 4)..<(i + 8)], as: UTF8.self)
      if allowed.contains(kind) { result.append(png[i..<end]) }
      if kind == "IEND" { return result }
      i = end
    }
    throw unavailable
  }

  // Publish only a complete image and refuse late collisions, including dangling links.
  static func commit(_ data: Data, to url: URL) throws {
    try Task.checkCancellation()
    let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
    let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw PreviewError("Cannot create a file in that folder.") }
    var published = false
    defer { if !published { try? FileManager.default.removeItem(at: temp) } }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.close()
    try Task.checkCancellation()
    guard renamex_np(temp.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
      if errno == EEXIST { throw collision }
      throw PreviewError("Could not save the image. Choose another folder and try again.")
    }
    published = true
  }

  private static func bitmap(_ w: Int, _ h: Int) throws -> CGContext {
    guard w > 0, h > 0,
      let ctx = CGContext(
        data: nil, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w * 4, space: rgb, bitmapInfo: format)
    else { throw unavailable }
    return ctx
  }

  private static func frame(
    _ gpu: Renderer, _ surfaces: Surfaces, _ view: Direction,
    _ mode: ViewMode, _ w: Int, _ h: Int, _ motion: MotionTrack?
  ) throws -> CGImage {
    try Task.checkCancellation()
    guard !surfaces.isProxy else { throw unavailable }
    let ctx = try bitmap(w, h)
    let desc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    desc.storageMode = .shared
    desc.usage = .renderTarget
    guard let target = gpu.device.makeTexture(descriptor: desc), let pixels = ctx.data
    else { throw unavailable }
    let command = try gpu.encode(
      surfaces, direction: view, target: target, mode: mode, motion: motion)
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { throw unavailable }
    target.getBytes(
      pixels, bytesPerRow: ctx.bytesPerRow, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    guard let image = ctx.makeImage() else { throw unavailable }
    return image
  }

  private static func contactSheet(_ gpu: Renderer, _ take: Take, _ motion: MotionTrack?)
    async throws -> CGImage
  {
    guard let master = take.master else { throw unavailable }
    try await TakeScan.revalidate(take)
    // Keep the player's decode cursor, step cache and displayed pair undisturbed.
    let movie = try await Movie(master)
    let clips = SamplePlan(count: movie.count, style: .guided).clips
    let ctx = try bitmap(2136, 96 + clips.count * 282)
    ctx.setFillColor(red: 0.045, green: 0.055, blue: 0.08, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
    func label(_ text: String, x: Int, y: Int, accent: Bool = false) {
      let color =
        accent ? CGColor(red: 0.4, green: 0.85, blue: 1, alpha: 1) : CGColor(gray: 0.95, alpha: 1)
      let styled = NSAttributedString(
        string: text,
        attributes: [
          NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
            "Menlo-Bold" as CFString, 18, nil),
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ])
      ctx.textPosition = CGPoint(x: x, y: y)
      CTLineDraw(CTLineCreateWithAttributedString(styled), ctx)
    }
    label("360°", x: 28, y: ctx.height - 46, accent: true)
    for (column, title) in ["Front   0°", "Right   90°", "Rear   180°", "Left   270°"].enumerated()
    {
      label(title, x: 156 + column * 492, y: ctx.height - 46)
    }
    for (row, clip) in clips.enumerated() {
      let y = ctx.height - 342 - row * 282
      let seconds = Int(pts(clip.start).seconds)
      label(
        String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60), x: 28,
        y: y + 139)
      label("F \(clip.start + 1)", x: 28, y: y + 107, accent: true)
      let pair = try await movie.frame(clip.start)
      try autoreleasepool {
        let source = try Surfaces(pair, movie.calibration, cache: gpu.cache)
        for column in 0..<4 {
          let tile = try frame(
            gpu, source, Direction(yaw: Double(column * 90)), .single, 480, 270, motion)
          ctx.draw(tile, in: CGRect(x: 156 + column * 492, y: y, width: 480, height: 270))
        }
      }
    }
    try await TakeScan.revalidate(take)
    guard let sheet = ctx.makeImage() else { throw unavailable }
    return sheet
  }
}
