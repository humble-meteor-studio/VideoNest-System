// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

/// A fresh stat rather than URL resource values, which can retain an earlier lookup.
struct CacheStamp: Codable, Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    let size: off_t
    private let seconds: Int
    private let nanoseconds: Int

    var modified: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9) }

    init?(_ url: URL) {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return fstatat(AT_FDCWD, path, &info, 0) == 0
        }) else { return nil }
        self.init(info)
    }

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}
