// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import IOKit
import IOKit.storage

enum DuplicateDrive {
    /// An opaque key for this scan only. A volume or an APFS container
    /// ("whole" synthesized media) isn't necessarily the physical device.
    nonisolated static func key(for url: URL) -> String? {
        var mount = statfs()
        guard url.isFileURL, statfs(url.path, &mount) == 0,
              mount.f_flags & UInt32(MNT_LOCAL) != 0 else { return nil }
        let source = withUnsafeBytes(of: mount.f_mntfromname) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        guard source.hasPrefix("/dev/disk") else { return nil }
        let name = String(source.dropFirst("/dev/".count))
        guard let query = IOBSDNameMatching(kIOMainPortDefault, 0, name) else { return nil }
        let media = IOServiceGetMatchingService(kIOMainPortDefault, query)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        guard IOObjectConformsTo(media, kIOMediaClass) != 0 else { return nil }
        return drive(media, depth: 0)
    }

    private nonisolated static func drive(_ node: io_registry_entry_t, depth: Int) -> String? {
        guard depth < 24 else { return nil }
        if IOObjectConformsTo(node, kIOBlockStorageDeviceClass) != 0 {
            let properties = IORegistryEntryCreateCFProperty(
                node, kIOPropertyProtocolCharacteristicsKey as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any]
            guard let bus = properties?[kIOPropertyPhysicalInterconnectTypeKey] as? String,
                  [kIOPropertyPhysicalInterconnectTypeAppleFabric, kIOPropertyPhysicalInterconnectTypePCIExpress,
                   kIOPropertyPhysicalInterconnectTypePCI, kIOPropertyPhysicalInterconnectTypeUSB,
                   kIOPropertyPhysicalInterconnectTypeSerialATA, kIOPropertyPhysicalInterconnectTypeATA,
                   kIOPropertyPhysicalInterconnectTypeFireWire, kIOPropertyPhysicalInterconnectTypeSecureDigital]
                    .contains(bus) else { return nil }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(node, &id) == KERN_SUCCESS, id != 0 else { return nil }
            return "drive-\(id)"
        }

        // Follow only unambiguous single-parent paths. A missing provider,
        // a multi-store volume or a registry change requires volume fallback.
        var parents: io_iterator_t = 0
        guard IORegistryEntryGetParentIterator(node, kIOServicePlane, &parents) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parents) }
        let parent = IOIteratorNext(parents)
        guard parent != 0 else { return nil }
        defer { IOObjectRelease(parent) }
        let other = IOIteratorNext(parents)
        if other != 0 {
            IOObjectRelease(other)
            return nil
        }
        guard IOIteratorIsValid(parents) != 0 else { return nil }
        return drive(parent, depth: depth + 1)
    }
}
