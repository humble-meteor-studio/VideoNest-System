// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin

/// A read-only count of known VideoNest files. Use shallow walks, do not
/// follow symbolic links or inspect media contents. Failed scans stay unknown.
struct SettingsStorage65: Sendable {
    let library: Int64?
    let proxies: Int64?
    let playback: Int64?
    let free: Int64?

    @concurrent static func measure() async throws -> Self {
        let regression = ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]
        let cache = regression.map { URL(fileURLWithPath:$0, isDirectory:true) } ??
            URL.cachesDirectory.appendingPathComponent(SystemStorage.folder, isDirectory:true)
        return try scan(cache:cache, temporary:FileManager.default.temporaryDirectory, isolated:regression != nil)
    }

    static func scan(cache: URL, temporary: URL, isolated: Bool = false) throws -> Self {
        let index = isolated ? cache : cache.appending(path:"Library")
        let manager = FileManager.default
        func info(_ url: URL) throws -> stat? {
            try Task.checkCancellation()
            var value = stat()
            guard lstat(url.path,&value) == 0 else {
                if errno == ENOENT { return nil }
                throw CocoaError(.fileReadNoPermission)
            }
            return value
        }
        func list(_ url: URL) throws -> [URL] {
            guard let item = try info(url) else { return [] }
            guard item.st_mode & S_IFMT == S_IFDIR, item.st_uid == geteuid() else {
                throw CocoaError(.fileReadNoPermission)
            }
            return try manager.contentsOfDirectory(at:url, includingPropertiesForKeys:[])
        }
        func bytes(_ url: URL) throws -> Int128 {
            guard let item = try info(url), item.st_mode & S_IFMT == S_IFREG,
                  item.st_uid == geteuid(), item.st_nlink == 1 else { return 0 }
            return Int128(item.st_size)
        }
        func requireDirectory(_ url: URL) throws {
            if let item = try info(url), item.st_mode & S_IFMT != S_IFDIR || item.st_uid != geteuid() {
                throw CocoaError(.fileReadNoPermission)
            }
        }
        func libraryBytes() throws -> Int64 {
            try requireDirectory(cache)
            try requireDirectory(index)
            var total = try bytes(index.appending(path:"Library-v1.plist"))
            for thumb in try list(index.appending(path:"Previews-v1")) where Int(thumb.lastPathComponent) != nil {
                total += try bytes(thumb)
            }
            return Int64(clamping:total)
        }
        func proxyBytes() throws -> Int64 {
            try requireDirectory(cache)
            var total: Int128 = 0
            for file in try list(cache.appending(path:"Preview Proxies"))
            where file.pathExtension == "mov" && UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil {
                total += try bytes(file)
            }
            return Int64(clamping:total)
        }
        func playbackBytes() throws -> Int64 {
            let prefix = "VideoNest-System-"
            let known: Set<String> = ["Playback.mov","Playback.mp4","Preview.mov","Preview.mp4"]
            var total: Int128 = 0
            for dir in try list(temporary) {
                try Task.checkCancellation()
                let name = dir.lastPathComponent
                guard name.hasPrefix(prefix), UUID(uuidString:String(name.dropFirst(prefix.count))) != nil else { continue }
                for file in try list(dir) where known.contains(file.lastPathComponent) { total += try bytes(file) }
            }
            return Int64(clamping:total)
        }
        let library = try? libraryBytes(), proxies = try? proxyBytes(), playback = try? playbackBytes()
        try Task.checkCancellation()
        let capacity = try? temporary.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return Self(library:library, proxies:proxies, playback:playback, free:capacity.map(Int64.init))
    }
}
