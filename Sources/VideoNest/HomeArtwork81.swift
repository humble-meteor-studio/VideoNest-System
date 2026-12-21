// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Only immutable bundle assets enter this cache. User posters belong to HomeHistory.
@MainActor enum HomeArtwork {
    private static let cache: NSCache<NSString, NSImage> = {
        let images = NSCache<NSString, NSImage>()
        images.countLimit = 13
        images.totalCostLimit = 24 * 1024 * 1024
        return images
    }()

    static func image(_ name: String) -> NSImage? {
        if let image = cache.object(forKey: name as NSString) { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Home"),
              let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: name as NSString, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
}

struct HomeCinema81: View {
    let layout: HomeLayout
    let motionAllowed: Bool
    let height: CGFloat
    let perform: (HomeAction) -> Void
    @State private var advanced = false

    var body: some View {
        let compact = layout.small || height < 240
        let scale = layout.scale
        Button { perform(.files) } label: {
            EditSurfaceStyle.monitor
                .overlay {
                    if let image = HomeArtwork.image("watch") {
                        Image(nsImage: image).resizable().scaledToFill()
                            .scaleEffect(motionAllowed && advanced ? 1.055 : 1, anchor: UnitPoint(x: 0.8, y: 0.4))
                            .id(motionAllowed)
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.3),
                        .init(color: .black.opacity(0.64), location: 0.73),
                        .init(color: EditSurfaceStyle.monitor.opacity(0.98), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open Video")
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: compact ? 3 : 7 * scale) {
                if !compact {
                    HStack(spacing: 8) {
                        Image(systemName: "play")
                        Text("WATCH").tracking(2.4)
                    }
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .foregroundStyle(EditSurfaceStyle.overlayAccent)
                }
                Text("Play a video")
                    .font(.system(size: compact ? 19 : 34 * scale, weight: .bold))
                Text("Drag videos or a folder here.")
                    .font(.system(size: compact ? 12 : 16 * scale))
                    .foregroundStyle(.white.opacity(0.85))
                HomeLaunch82(studio: false, compact: compact, perform: perform)
                    .padding(.top, compact ? 3 : 9)
            }
            .foregroundStyle(.white)
            .padding(compact ? 12 : 30 * scale)
        }
        .contentShape(Rectangle())
        .task(id: motionAllowed) {
            guard motionAllowed else {
                advanced = false
                return
            }
            // A single slow push. Avoid any work when Finder opens a movie straight away.
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            withAnimation(.easeInOut(duration: 22)) { advanced = true }
        }
    }
}
