// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main @MainActor struct ReviewCheck {
  static func main() async throws {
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
