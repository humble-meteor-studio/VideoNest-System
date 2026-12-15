// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import Foundation
import SwiftUI

extension ViewMode {
  var title: String {
    switch self {
    case .single: "360° View"
    case .dual: "Dual View"
    case .panorama: "Panorama"
    case .planet: "Little Planet"
    }
  }
}

struct ViewPose: Equatable, Codable {
  let mode: ViewMode
  let yaw: Double
  let pitch: Double
  let fov: Double

  init(_ direction: Direction, mode: ViewMode) {
    self.mode = mode
    yaw = direction.yaw
    pitch = direction.pitch
    fov = direction.fov
  }

  var direction: Direction { Direction(yaw: yaw, pitch: pitch, fov: fov) }
  var valid: Bool {
    (-360...360).contains(yaw) && (-90...90).contains(pitch) && (30...115).contains(fov)
      && ((mode == .single || mode == .dual) || pitch == 0)
  }
}

struct ViewBookmark: Identifiable, Codable, Equatable {
  let id: UUID
  let frame: Int
  let view: ViewPose
  var motionEnabled: Bool? = nil

  var title: String {
    let ms = Int(Double(frame) / frameRate * 1000)
    let heading = (Int(view.yaw.rounded()) + 360) % 360
    return String(
      format: "%02d:%02d.%03d  ·  %@  ·  %d° / %+.0f°  ·  %.0f°", ms / 60000,
      ms / 1000 % 60, ms % 1000, view.mode.title, heading, view.pitch, view.fov)
  }
}

// Each verified master pair owns its own small file. A folder rename or optional
// proxy replacement must not orphan the views. Keep camera paths out of storage.
@MainActor final class ViewStore {
  struct Entry: Codable, Equatable {
    var pose: ViewPose?
    var bookmarks = [ViewBookmark]()
  }

  private let directory: URL?
  private var memory = [String: Data]()
  private static let unavailable = PreviewError("Cannot access saved views for this recording.")
  private let imported: ((Take) throws -> Entry?)?
  init(directory: URL? = nil, imported: ((Take) throws -> Entry?)? = nil) {
    self.imported = imported
    self.directory = directory?.appending(path: "views-v1", directoryHint: .isDirectory)
  }

  private func read<T: Decodable>(_ key: String, fallback: T) throws -> T {
    let data: Data
    if let directory {
      do { data = try Data(contentsOf: directory.appending(path: key)) } catch let error
        as CocoaError where error.code == .fileReadNoSuchFile
      { return fallback }
    } else {
      guard let saved = memory[key] else { return fallback }
      data = saved
    }
    return try JSONDecoder().decode(T.self, from: data)
  }

  private func write<T: Encodable>(_ value: T, key: String) throws {
    let data = try JSONEncoder().encode(value)
    guard let directory else {
      memory[key] = data
      return
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(to: directory.appending(path: key), options: .atomic)
  }

  func remember() throws -> Bool { try read("remember.json", fallback: false) }
  func setRemember(_ enabled: Bool) throws {
    try write(enabled, key: "remember.json")
  }

  private func validate(_ entry: Entry, for take: Take) throws {
    guard entry.pose?.valid != false,
      Set(entry.bookmarks.map(\.id)).count == entry.bookmarks.count,
      entry.bookmarks.allSatisfy({ (0..<take.count).contains($0.frame) && $0.view.valid })
    else { throw Self.unavailable }
  }

  func load(_ take: Take, migrate: Bool = true) throws -> Entry {
    guard take.playable, take.issue == nil, let master = take.master,
      TakeScan.matchesVersion(take), take.members.contains(master), take.count > 0, take.fingerprint.utf8.count == 64,
      take.fingerprint.allSatisfy({ $0.isASCII && $0.isHexDigit })
    else { throw Self.unavailable }
    // An explicit local edit, including removal of the last bookmark, always wins.
    let key = take.fingerprint + ".json"
    if let directory, !FileManager.default.fileExists(atPath: directory.appending(path: key).path) {
      let fallback: Entry
      if let old = take.legacyFingerprint,
         FileManager.default.fileExists(atPath: directory.appending(path: old + ".json").path) {
        fallback = try read(old + ".json", fallback: Entry())
      } else {
        let importedEntry = try imported?(take) ?? Entry()
        try validate(importedEntry, for: take)
        return importedEntry
      }
      try validate(fallback, for: take)
      if migrate {
        guard TakeScan.matchesVersion(take) else { throw Self.unavailable }
        // Keep the old file untouched for previous builds. Never overwrite another editor.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(fallback).write(to: directory.appending(path: key), options: .withoutOverwriting)
      }
      return fallback
    }
    let entry = try read(key, fallback: Entry())
    try validate(entry, for: take)
    return entry
  }

  // Re-read before changing a field, so saving a view preserves bookmarks and
  // a damaged file never gets silently replaced.
  @discardableResult
  func update(_ take: Take, _ edit: (inout Entry) -> Void) throws -> Entry {
    let old = try load(take)
    var entry = old
    edit(&entry)
    if entry != old {
      try validate(entry, for: take)
      guard TakeScan.matchesVersion(take) else { throw Self.unavailable }
      try write(entry, key: take.fingerprint + ".json")
    }
    return entry
  }
}

#if !REVIEW_STORAGE_TEST
struct ViewChoices: View {
  @ObservedObject var player: Player
  var body: some View {
    Toggle(
      "Remember View",
      isOn: Binding(get: { player.rememberView }, set: { _ in player.toggleRememberView() })
    )
    .disabled(player.lockDirection)
    Toggle(
      "Lock Direction",
      isOn: Binding(get: { player.lockDirection }, set: { _ in player.toggleLockDirection() }))
    Menu("360° Bookmarks (\(player.bookmarks.count))") {
      Button("Add Bookmark", systemImage: "bookmark", action: player.addBookmark)
        .disabled(!player.canBookmark)
      if !player.bookmarks.isEmpty {
        Divider()
        ForEach(player.bookmarks) { mark in
          Button(mark.title) { player.jump(to: mark) }
        }
        Divider()
        Menu("Remove Bookmark") {
          ForEach(player.bookmarks) { mark in
            Button(mark.title, role: .destructive) { player.removeBookmark(mark) }
          }
        }
      }
    }
  }
}

#endif
