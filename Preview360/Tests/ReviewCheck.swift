// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main @MainActor struct ReviewCheck {
  static func main() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }

    func make(_ id: String, _ token: String, issue: String? = nil) -> Take {
      let pair = ["00", "10"].map { dir.appending(path: "VID_\(id)_\($0)_123.insv") }
      return Take(
        id: id, members: pair, master: pair.first, count: 150, issue: issue, playable: true,
        fingerprint: String(repeating: token, count: 64), version: "local")
    }
    let one = make("cameraNameA", "a")
    let renamed = make("differentName", "a")
    let replaced = make("cameraNameA", "b")
    let flagged = make("cameraNameA", "a", issue: "Still copying")
    let store = Ratings(directory: dir)
    precondition(store.rating(one) == nil)
    precondition(store.ratedCount([one, replaced]) == 0)
    try store.set(.keep, for: one)
    precondition(store.ratedCount([one, replaced]) == 1)
    precondition(store.rating(renamed) == .keep && store.rating(replaced) == nil)
    try store.set(.again, for: replaced)
    precondition(store.ratedCount([one, replaced]) == 2 && store.ratedCount([flagged]) == 0)
    let fresh = Ratings(directory: dir)
    precondition(fresh.rating(renamed) == .keep && fresh.rating(replaced) == .again)
    do {
      try fresh.set(.later, for: flagged)
      preconditionFailure()
    } catch is PreviewError {}
    precondition(fresh.rating(one) == .keep && fresh.rating(flagged) == nil)
    try fresh.set(.later, for: renamed)
    try fresh.set(nil, for: replaced)
    let file = dir.appending(path: "ratings-v1.json")
    let data = try Data(contentsOf: file)
    let saved = try JSONDecoder().decode([String: Rating].self, from: data)
    precondition(saved == [one.fingerprint: .later])
    let previous = Data("bad store".utf8)
    try previous.write(to: file)
    do {
      try fresh.set(nil, for: one)
      preconditionFailure()
    } catch is PreviewError {}
    let unchanged = try Data(contentsOf: file)
    precondition(unchanged == previous && fresh.rating(one) == .later)
    print(
      "PASS local ratings, rename, replacement, clear, flagged files, private storage, corrupt store"
    )
    guard CommandLine.arguments.count == 2 else { return }
    let takes = try await TakeScan.scan(
      URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
    precondition(takes.count == 4)
    for (i, take) in takes.enumerated() {
      guard let image = await ReviewThumbnails.image(take) else {
        throw PreviewError("Missing thumbnail")
      }
      let cached = await ReviewThumbnails.image(take)
      precondition(cached === image && image.width > 0 && image.height > 0)
      let noProxy = Take(
        id: take.id, members: Array(take.members.prefix(2)), master: take.master, count: take.count,
        issue: nil, playable: true, fingerprint: String(repeating: String(i), count: 64),
        version: "variant")
      let original = await ReviewThumbnails.image(noProxy)
      precondition(original != nil)
      print("PASS thumbnail", i + 1, "proxy, cache, master")
    }
  }
}
