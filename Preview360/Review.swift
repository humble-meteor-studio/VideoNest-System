// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import SwiftUI

enum Rating: String, Codable, CaseIterable {
  case keep, again, later

  var title: String {
    switch self {
    case .keep: "Keep"
    case .again: "Review Again"
    case .later: "Remove Later"
    }
  }

  var symbol: String {
    switch self {
    case .keep: "checkmark.circle.fill"
    case .again: "arrow.clockwise.circle.fill"
    case .later: "xmark.circle.fill"
    }
  }

  var color: Color {
    switch self {
    case .keep: .green
    case .again: .orange
    case .later: .pink
    }
  }
}

extension Take {
  fileprivate var reviewable: Bool {
    playable && issue == nil && fingerprint.utf8.count == 64 && fingerprint.allSatisfy(\.isHexDigit)
  }
  fileprivate var duration: String {
    guard count > 0 else { return "—" }
    let seconds = Int(Double(count) / frameRate)
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
}

// A rating belongs to the two master streams. Filenames, locations and camera data stay out of the store.
@MainActor final class Ratings: ObservableObject {
  @Published private var values: [String: Rating] = [:]
  private let file: URL?
  private var lastCount: (takes: [Take], rated: Int)?

  // Playback publishes every frame. Recount only when the queue or ratings change.
  func ratedCount(_ takes: [Take]) -> Int {
    if let lastCount, lastCount.takes == takes { return lastCount.rated }
    let count = takes.lazy.filter { self.rating($0) != nil }.count
    lastCount = (takes, count)
    return count
  }

  init() {
    #if PREVIEW_TEST
      file = nil
    #else
      file = URL.applicationSupportDirectory.appending(
        path: "app.humblemeteor.videonest.preview360/ratings-v1.json")
      values = (try? read()) ?? [:]
    #endif
  }

  init(directory: URL) {
    file = directory.appending(path: "ratings-v1.json")
    values = (try? read()) ?? [:]
  }

  private func read() throws -> [String: Rating] {
    guard let file else { return values }
    do {
      return try JSONDecoder().decode([String: Rating].self, from: Data(contentsOf: file))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
  }

  func rating(_ take: Take) -> Rating? {
    guard take.reviewable else { return nil }
    return values[take.fingerprint]
  }

  func set(_ rating: Rating?, for take: Take) throws {
    guard take.reviewable else {
      throw PreviewError("Check both lens files before rating this recording.")
    }
    do {
      // Re-read before saving. Never overwrite an unreadable store or publish an unsaved change.
      var updated = try read()
      updated[take.fingerprint] = rating
      if let file {
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
      }
      lastCount = nil
      values = updated
    } catch {
      throw PreviewError("Cannot save this rating. Check your local Application Support folder.")
    }
  }
}

// The preview cache is RAM-only. Decode just one small frame per visible row.
@MainActor enum ReviewThumbnails {
  private static let cache: NSCache<NSString, CGImage> = {
    let c = NSCache<NSString, CGImage>()
    c.countLimit = 96
    c.totalCostLimit = 12 * 1024 * 1024
    return c
  }()

  static func image(_ take: Take) async -> CGImage? {
    guard take.reviewable, let master = take.master else { return nil }
    let key = take.fingerprint as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let proxy = take.members.first { $0.lastPathComponent.hasPrefix("LRV_") }
    let asset = AVURLAsset(
      url: proxy ?? master, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    let generator = AVAssetImageGenerator(asset: asset)
    generator.maximumSize = CGSize(width: proxy == nil ? 160 : 320, height: 160)
    guard !Task.isCancelled, let (image, _) = try? await generator.image(at: .zero),
      !Task.isCancelled
    else { return nil }
    // Crop the center of the first lens instead of squeezing both fisheyes into one thumbnail.
    let side = CGFloat(image.height)
    let rect = CGRect(x: side * 0.13, y: side * 0.23, width: side * 0.74, height: side * 0.54)
    guard let crop = image.cropping(to: rect.integral) else { return nil }
    cache.setObject(crop, forKey: key, cost: image.bytesPerRow * image.height)
    return crop
  }
}

@MainActor private final class RowImage: ObservableObject {
  @Published var value: CGImage?
}

private struct RecordingRow: View {
  let take: Take
  let selected: Bool
  let rating: Rating?
  @StateObject private var thumbnail = RowImage()

  var body: some View {
    HStack(spacing: 10) {
      ZStack {
        if let thumbnail = thumbnail.value {
          Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
        } else {
          Color.white.opacity(0.07)
          Image(systemName: take.issue == nil ? "video" : "exclamationmark.triangle")
        }
      }
      .frame(width: 62, height: 45).clipShape(RoundedRectangle(cornerRadius: 8))
      .accessibilityHidden(true)
      .task(id: take.version) {
        thumbnail.value = nil
        let image = await ReviewThumbnails.image(take)
        if !Task.isCancelled { thumbnail.value = image }
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(verbatim: take.id).font(.system(size: 12, weight: .medium)).lineLimit(1)
          .truncationMode(.middle)
        HStack(spacing: 6) {
          Text("360°").fontWeight(.semibold)
          Text(take.duration).monospacedDigit()
          if take.issue != nil {
            Label("Check files", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          } else if let rating {
            Label(rating.title, systemImage: rating.symbol).foregroundStyle(rating.color)
          }
        }.font(.caption).lineLimit(1).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(8)
    .background(
      selected ? Color.accentColor.opacity(0.33) : .clear, in: RoundedRectangle(cornerRadius: 12)
    )
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private let trashHint =
  "Trash is unavailable here. Use Archive or mark the recording as Remove Later."

struct ReviewPanel: View {
  @ObservedObject var player: Player
  @ObservedObject var ratings: Ratings

  private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Image(systemName: symbol).frame(width: 24, height: 22).contentShape(Rectangle())
    }
    .buttonStyle(.plain).help(title).accessibilityLabel(title)
  }

  private func decision(
    _ symbol: String, _ title: String, color: Color = .primary, action: @escaping () -> Void
  ) -> some View {
    let shortcut = player.keys.label(title)
    let label = title == "Unreviewed" ? "Clear Rating" : title
    return Button(action: action) {
      VStack(spacing: 3) {
        Image(systemName: symbol).font(.title3).foregroundStyle(color)
        Text(shortcut.isEmpty ? "–" : shortcut).font(.caption2).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel(label)
    .help(shortcut.isEmpty ? label : "\(label) (\(shortcut))")
  }

  var body: some View {
    let current = player.current
    let blocked = player.busy || player.movie == nil || current?.reviewable != true
    let reviewed = ratings.ratedCount(player.takes)
    VStack(spacing: 8) {
      HStack {
        Text("Recordings").font(.headline)
        Text("\(player.takes.count)").monospacedDigit().foregroundStyle(.secondary)
        Spacer()
        if player.busy { ProgressView().controlSize(.small) }
        icon("folder", "Open recording or folder", player.choose).disabled(player.busy)
        icon("xmark", "Close sidebar") { player.sidebar = false }
      }.padding(.horizontal, 6)
      HStack {
        Toggle("Review Mode", isOn: $player.reviewing).toggleStyle(.switch).controlSize(.small)
          .disabled(player.busy)
        Spacer()
        Text("\(reviewed) rated").foregroundStyle(.secondary).font(.caption)
      }.padding(.horizontal, 6)
      if let checkpoint = player.resumePoint, !player.reviewing {
        HStack {
          Button {
            player.resumeReview()
          } label: {
            let sec = Int(Double(checkpoint.frame) / frameRate)
            Label(
              "Resume Review  ·  " + String(format: "%02d:%02d", sec / 60, sec % 60),
              systemImage: "clock.arrow.circlepath")
          }.help(checkpoint.take.id).disabled(player.busy)
          Spacer()
          icon("xmark.circle", "Forget review position", player.forgetPosition).disabled(
            player.busy)
        }.padding(.horizontal, 6)
      }
      Divider()
      ScrollViewReader { reader in
        ScrollView {
          LazyVStack(spacing: 3) {
            ForEach(player.takes) { take in
              Button {
                player.select(take)
              } label: {
                RecordingRow(
                  take: take, selected: current?.id == take.id, rating: ratings.rating(take))
              }
              .buttonStyle(.plain).disabled(player.busy).id(take.id)
              .help(take.issue ?? take.master?.lastPathComponent ?? take.id)
            }
          }
        }
        .overlay {
          if player.takes.isEmpty { Text("No recordings").foregroundStyle(.secondary) }
        }
        .onChange(of: current?.id, initial: true) { _, id in
          if let id { reader.scrollTo(id) }
        }
      }
      if player.reviewing {
        HStack(spacing: 3) {
          ForEach(Rating.allCases, id: \.rawValue) { rating in
            decision(rating.symbol, rating.title, color: rating.color) { player.rate(rating) }
              .disabled(blocked)
          }
          decision("forward.end", "Skip") { player.advance(1) }
            .disabled(player.busy || current == nil || player.takes.last?.id == current?.id)
          decision("circle", "Unreviewed") { player.rate(nil) }
            .disabled(blocked || current.flatMap(ratings.rating) == nil)
        }
      }
      Divider()
      HStack(spacing: 12) {
        icon("info.circle", "File Inspector") { player.inspecting = true }.disabled(current == nil)
        if player.reviewing {
          icon("arrow.uturn.left.circle", "Previous Rated Recording (⌘[)", player.previousRated)
            .disabled(player.busy || reviewed == 0)
          if player.tour != nil {
            icon("stop.fill", "Stop Samples", player.stopSamples)
          } else {
            Menu {
              SampleChoices(player: player)
            } label: {
              Image(systemName: "play.rectangle.on.rectangle").frame(width: 24, height: 22)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Play Samples").accessibilityLabel("Play Samples").disabled(
              player.movie == nil || player.busy)
          }
        }
        Spacer()
        icon("archivebox", "Archive recording  " + player.keys.label("Archive")) {
          player.requestMove(trash: false)
        }.disabled(blocked)
        icon(
          "trash",
          player.trashAvailable
            ? "Move recording to Trash  " + player.keys.label("Move to Trash") : trashHint
        ) {
          player.requestMove(trash: true)
        }.disabled(blocked || !player.trashAvailable)
        icon("arrow.uturn.backward", "Undo move  " + player.keys.label("Undo")) {
          player.undoMove()
        }.disabled(player.busy || !player.canUndo)
      }.padding(.horizontal, 6)
    }
    .padding(10).frame(width: 285)
    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
  }
}

struct TakeInspector: View {
  @ObservedObject var player: Player
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("File Inspector").font(.title2.bold())
      if let take = player.current {
        HStack {
          Text(verbatim: take.id).font(.headline).lineLimit(1).truncationMode(.middle)
          Spacer()
          Text("360° · \(take.duration)").foregroundStyle(.secondary)
        }
        if let issue = take.issue {
          Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(take.members, id: \.self) { url in
              VStack(alignment: .leading, spacing: 3) {
                Text(role(url)).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: url.lastPathComponent).textSelection(.enabled).lineLimit(2)
              }
            }
          }
        }
        .frame(height: min(180, CGFloat(take.members.count) * 46))
        if take.reviewable && take.members.count == 2 {
          Text("No optional preview file. Scrubbing uses the two original files.")
            .foregroundStyle(.secondary)
        }
        Text(
          take.reviewable
            ? (player.trashAvailable
              ? "Archive and Trash move all files together. Ratings only change your local review list."
              : "Archive moves all files together. " + trashHint)
            : "Ratings and file actions are unavailable for this recording."
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        Text("No recording selected.")
      }
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(24).frame(width: 460)
  }

  private func role(_ url: URL) -> String {
    let name = url.lastPathComponent
    guard
      let parts = name.wholeMatch(
        of: /(VID|LRV)_[0-9]{8}_[0-9]{6}_(00|10|11)_[0-9]+\.(?:insv|INSV)/)
    else { return "Unverified file" }
    if parts.1 == "LRV" && parts.2 == "11" { return "Preview · 11" }
    if parts.1 == "VID" && parts.2 != "11" { return "Lens · " + parts.2 }
    return "Unverified file"
  }
}

struct SampleChoices: View {
  @ObservedObject var player: Player
  var body: some View {
    Button("Guided Tour", systemImage: "location.north.circle") { player.playSamples(.guided) }
    Button("Slow Pan", systemImage: "arrow.triangle.2.circlepath") { player.playSamples(.pan) }
  }
}
