// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension ClipExport {
    enum Container: String, Codable, Sendable, CaseIterable {
        case automatic, mp4, mov

        var title: String { self == .automatic ? "Automatic" : rawValue.uppercased() }
    }

    enum Resolution: String, Codable, Sendable, CaseIterable {
        case source, uhd4K, hd1080, hd720, sd480

        var title: String {
            switch self {
            case .source: "Source"
            case .uhd4K: "Up to 4K UHD"
            case .hd1080: "Up to 1080p"
            case .hd720: "Up to 720p"
            case .sd480: "Up to 480p"
            }
        }

        /// Rotate the bounding box with portrait footage. Fit without
        /// stretching or enlarging, with even dimensions for chroma sampling.
        func fit(_ size: CGSize) -> CGSize {
            let box: (CGFloat, CGFloat)
            switch self {
            case .source: return size
            case .uhd4K: box = (3840, 2160)
            case .hd1080: box = (1920, 1080)
            case .hd720: box = (1280, 720)
            case .sd480: box = (854, 480)
            }
            let scale = min(1, box.0 / max(size.width, size.height), box.1 / min(size.width, size.height))
            return CGSize(width: (size.width * scale / 2).rounded() * 2,
                          height: (size.height * scale / 2).rounded() * 2)
        }
    }

    enum Quality: String, Codable, Sendable, CaseIterable {
        case high, balanced, compact
        var title: String { rawValue.capitalized }
    }

    struct Bitrate: Sendable {
        let video: Int
        let audio: Int
    }
}

extension ClipExport.Quality {
    /// Keep Apple's highest-quality preset for a single source. For multiple
    /// sources its renderer can stall crossing a change of video format.
    func bitrate(size: CGSize, fps: Double, multipleSources: Bool) -> ClipExport.Bitrate? {
        guard self != .high || multipleSources else { return nil }
        let pixels = size.width * size.height
        let rate = pixels * min(60, max(24, fps))
        switch self {
        case .high:
            return .init(video: Int(min(150_000_000, max(800_000, rate * 0.18))), audio: 192_000)
        case .balanced:
            return .init(video: Int(min(75_000_000, max(400_000, rate * 0.095))), audio: 128_000)
        case .compact:
            return .init(video: Int(min(75_000_000, max(200_000, rate * 0.045))), audio: 128_000)
        }
    }
}
