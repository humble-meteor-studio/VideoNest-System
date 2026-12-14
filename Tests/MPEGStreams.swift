// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main enum MPEGStreams {
    typealias Header = SystemInspector.Header

    static func main() {
        let start: [UInt8] = [0, 0, 1, 0xba]
        let pack1 = start + [0x21, 0, 1, 0, 1, 0xc3, 0x33, 0x67]
        let pack2 = start + [0x44, 0, 4, 0, 4, 1, 0x43, 0x43, 0x5b, 0xf8]
        let packet: [UInt8] = [0, 0, 1, 0xe0]
        for header in [pack1, pack2, Array(pack2.dropLast()) + [0xfa, 0xff, 0xff]] {
            let bytes = header + packet
            precondition(Header.identify(bytes) == .program)
            for n in 0..<bytes.count {
                precondition(Header.identify(Array(bytes.prefix(n))) == .other)
            }
            var broken = bytes
            broken[6] = 0
            precondition(Header.identify(broken) == .other)
            precondition(Header.identify(header + [0, 0, 1, 0xb3]) == .other)
        }
        let badStuffing = Array(pack2.dropLast()) + [0xf9, 0] + packet
        precondition(Header.identify(badStuffing) == .other)
        precondition(Header.program.override(for: "mpg") == nil)
        precondition(Header.program.override(for: "avi") == "video/mpeg")
        for stride in [188, 192] {
            for offset in [0, 4, 67, stride - 1] {
                var bytes = [UInt8](repeating: 0, count: 6 * 192)
                for i in 0..<5 {
                    bytes[offset + i * stride] = 0x47
                    bytes[offset + i * stride + 3] = 0x10
                }
                precondition(Header.identify(bytes) == .transport)
                bytes[offset + 4 * stride + 3] = 0
                precondition(Header.identify(bytes) == .other)
            }
        }
        for kind in [Header.program, Header.transport] {
            let metadataLimit: Int64 = 4 * 1024 * 1024
            precondition(SystemInspector.FileProbe(header: kind, size: metadataLimit).preciseMetadata)
            precondition(!SystemInspector.FileProbe(header: kind, size: metadataLimit + 1).preciseMetadata)
            let limit: Int64 = 64 * 1024 * 1024
            precondition(SystemInspector.FileProbe(header: kind, size: limit).preciseTiming)
            precondition(!SystemInspector.FileProbe(header: kind, size: limit + 1).preciseTiming)
            precondition(!SystemInspector.FileProbe(header: kind, size: 0).preciseTiming)
        }
        precondition(!SystemInspector.FileProbe(header: .mp4, size: 4096).preciseTiming)
        print("PASS MPEG pack checks, shifted TS/M2TS sync and bounded timing")
    }
}
