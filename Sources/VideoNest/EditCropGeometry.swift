// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// All crop coordinates are fractions of the upright source picture. The
/// exporter's additional quarter turns and reflection happen after cropping.
struct EditCropGeometry {
    enum Preset: String, CaseIterable {
        case free = "Free", wide = "16:9", tall = "9:16", square = "1:1", classic = "4:3"

        var ratio: Double? {
            switch self {
            case .free: nil
            case .wide: 16.0 / 9
            case .tall: 9.0 / 16
            case .square: 1
            case .classic: 4.0 / 3
            }
        }
    }

    enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, move
        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }
    }

    let size: CGSize
    let preset: Preset
    private var ratio: Double? { preset.ratio.map { $0 * size.height / size.width } }
    private var minimum: CGSize { .init(width: min(1, 16 / size.width), height: min(1, 16 / size.height)) }
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// A preset starts with the largest fitting box, as close as possible
    /// to the user's previous center. An impossible preset stays unavailable.
    func fit(_ box: CGRect) -> CGRect? {
        guard let ratio else { return box }
        let width = min(1, ratio)
        let height = min(1, 1 / ratio)
        guard width >= minimum.width, height >= minimum.height else { return nil }
        return CGRect(x: max(0, min(1 - width, box.midX - width / 2)),
                      y: max(0, min(1 - height, box.midY - height / 2)),
                      width: width, height: height)
    }

    func drag(_ handle: Handle, original box: CGRect, delta: CGSize) -> CGRect {
        guard delta.width.isFinite, delta.height.isFinite else { return box }
        if handle == .move {
            return CGRect(x: max(0, min(1 - box.width, box.minX + delta.width)),
                          y: max(0, min(1 - box.height, box.minY + delta.height)),
                          width: box.width, height: box.height)
        }
        let x = handle.left ? box.maxX : box.minX
        let y = handle.top ? box.maxY : box.minY
        let maxWidth = handle.left ? x : 1 - x
        let maxHeight = handle.top ? y : 1 - y
        var w = box.width + (handle.left ? -delta.width : delta.width)
        var h = box.height + (handle.top ? -delta.height : delta.height)
        if let ratio {
            let lower = max(minimum.width, minimum.height * ratio)
            let upper = min(maxWidth, maxHeight * ratio)
            guard lower <= upper else { return box }
            let requested = abs(delta.width) >= abs(delta.height * ratio) ? w : h * ratio
            w = min(upper, max(lower, requested))
            h = min(maxHeight, w / ratio)
        } else {
            w = min(maxWidth, max(minimum.width, w))
            h = min(maxHeight, max(minimum.height, h))
        }
        return CGRect(x: handle.left ? x - w : x, y: handle.top ? y - h : y, width: w, height: h)
    }

    /// Fit the unmodified picture inside the available space. Letterbox
    /// bars do not count toward the dimensions used by pointer gestures.
    func viewport(in area: CGSize) -> CGSize {
        let scale = min(area.width / size.width, area.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
