// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#if SWIFT_PACKAGE
import Nest360
#endif
import AVFoundation
import SwiftUI

// The preview cache is RAM-only. Decode just one small frame per visible row.
@MainActor enum ReviewThumbnails {
  private static let cache: NSCache<NSString, CGImage> = {
    let c = NSCache<NSString, CGImage>()
    c.countLimit = 96
    c.totalCostLimit = 12 * 1024 * 1024
    return c
  }()

  static func clear() { cache.removeAllObjects() }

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
