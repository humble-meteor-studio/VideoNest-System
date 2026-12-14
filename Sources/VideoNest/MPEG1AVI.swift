// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A narrow AVI layout for macOS's mp1v and .mp2 decoders. No elementary
/// stream bytes are changed. Reject picture reordering and split frames.
enum MPEG1AVI {
    private static let pictureStart = Data([0, 0, 1, 0])
    private static let extensionStart = Data([0, 0, 1, 0xB5])
    private static let layerII = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0]

    private static let layerIII = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]

    /// Each seek point must carry a fresh sequence header and an I-picture.
    /// We accept the standard 12-byte header with no custom quantiser tables
    /// and an optional 8-byte GOP header, or a bare P-picture.
    static func picture(_ data: Data, width: Int, height: Int) throws -> Bool {
        let start = data.startIndex
        let key = data.starts(with: [0, 0, 1, 0xB3])
        var offset = start
        if key {
            guard data.count >= 12,
                  (Int(data[start + 4]) << 4 | Int(data[start + 5] >> 4)) == width,
                  (Int(data[start + 5] & 15) << 8 | Int(data[start + 6])) == height,
                  (1...8).contains(data[start + 7] & 15),
                  data[start + 10] & 0x20 != 0, data[start + 11] & 3 == 0 else {
                throw AVIContainer.Failure.unsupported
            }
            offset += 12
            if data[offset...].starts(with: [0, 0, 1, 0xB8]) { offset += 8 }
        }
        guard data.endIndex - offset >= 12,
              data[offset...].starts(with: pictureStart),
              (data[offset + 5] >> 3) & 7 == (key ? 1 : 2),
              data.range(of: pictureStart, in: (offset + 4)..<data.endIndex) == nil,
              data.range(of: extensionStart) == nil else {
            throw AVIContainer.Failure.unsupported
        }
        return key
    }

    /// AVI can interleave an MP3 frame across chunks. ASF requires complete
    /// frames. Both MPEG-1 layers carry 1152 PCM samples per channel.
    enum Layer: String { case mp2 = ".mp2", mp3 = ".mp3" }

    static func audioFrameLength(_ data: Data, at i: Int, channels: Int, rate: Int, layer: Layer) throws -> Int {
        guard i >= data.startIndex, data.endIndex - i >= 4, data[i] == 255,
              data[i + 1] & 0xFE == (layer == .mp2 ? 0xFC : 0xFA),
              rate > 0, [44100, 48000, 32000, 0][Int(data[i + 2] >> 2 & 3)] == rate,
              channels == (data[i + 3] >> 6 == 3 ? 1 : 2) else { throw AVIContainer.Failure.unsupported }
        let rates = layer == .mp2 ? layerII : layerIII
        let kbps = rates[Int(data[i + 2] >> 4)]
        guard kbps != 0 else { throw AVIContainer.Failure.unsupported }
        return 144000 * kbps / rate + Int(data[i + 2] >> 1 & 1)
    }

    static func audioFrame(_ data: Data, channels: Int, rate: Int, layer: Layer = .mp2) throws {
        guard try audioFrameLength(data, at: data.startIndex, channels: channels, rate: rate, layer: layer) == data.count
        else { throw AVIContainer.Failure.unsupported }
    }
}
