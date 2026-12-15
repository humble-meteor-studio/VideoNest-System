// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CryptoKit
import Darwin
import Foundation

struct DuplicateFile: Identifiable, Sendable {
    let url: URL
    let size: Int64
    let allocated: Int64
    let modified: Date
    let linked: Bool
    private let stamp: CacheStamp
    private let changed: timespec
    var id: URL { url }

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, let stamp = CacheStamp(url) else { return nil }
        self.url = url
        self.stamp = stamp
        size = info.st_size
        allocated = min(size, info.st_blocks * 512)
        linked = info.st_nlink > 1
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        changed = info.st_ctimespec
    }

    var unchanged: Bool {
        guard let fresh = DuplicateFile(url) else { return false }
        return stamp == fresh.stamp && changed.tv_sec == fresh.changed.tv_sec && changed.tv_nsec == fresh.changed.tv_nsec
    }

    private func reader() throws -> FileHandle {
        guard unchanged else { throw CocoaError(.fileReadUnknown) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func digest(sampleOnly: Bool) throws -> Data {
        let handle = try reader()
        defer { try? handle.close() }
        var hash = SHA256()
        if sampleOnly {
            let count = min(Int(size), 16384)
            hash.update(data: try handle.read(upToCount: count) ?? Data())
            if size > count {
                try handle.seek(toOffset: UInt64(size) - UInt64(count))
                hash.update(data: try handle.read(upToCount: count) ?? Data())
            }
        } else {
            var bytes = 0
            while let chunk = try handle.read(upToCount: 524288), !chunk.isEmpty {
                try Task.checkCancellation()
                bytes += chunk.count
                hash.update(data: chunk)
            }
            guard bytes == size else { throw CocoaError(.fileReadUnknown) }
        }
        guard unchanged else { throw CocoaError(.fileReadUnknown) }
        return Data(hash.finalize())
    }

    func matches(_ other: DuplicateFile) throws -> Bool {
        guard size == other.size else { return false }
        let a = try reader()
        defer { try? a.close() }
        let b = try other.reader()
        defer { try? b.close() }
        var remaining = Int(size)
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try a.read(upToCount: min(remaining, 524288)), !chunk.isEmpty,
                  chunk == (try b.read(upToCount: chunk.count)) else { return false }
            remaining -= chunk.count
        }
        return unchanged && other.unchanged
    }
}

struct DuplicateGroup: Identifiable, Sendable {
    let files: [DuplicateFile]
    var id: URL { files[0].url }

    // Hard links may survive outside the scanned list. APFS clones and snapshots
    // can share allocation, so even this estimate isn't guaranteed free space.
    var possibleSavings: Int64 {
        let candidates = files.filter { !$0.linked }.map(\.allocated)
        return candidates.reduce(0, +) - (candidates.max() ?? 0)
    }
}

struct DuplicateScan: Sendable {
    var verified: [DuplicateGroup] = []
    var suggestions: [DuplicateGroup] = []
    var skipped = 0
    var unavailableSamples = 0

    static func scan(_ urls: [URL], visual: Bool = false,
                     progress: @Sendable (String) async -> Void = { _ in }) async throws -> Self {
        var result = Self()
        var files: [DuplicateFile] = []
        var seen = Set<URL>()
        for url in urls where !MediaQueue.isCamera(url) && !MediaQueue.isAudio(url) && seen.insert(url.standardizedFileURL).inserted {
            try Task.checkCancellation()
            if let file = DuplicateFile(url) { files.append(file) } else { result.skipped += 1 }
        }
        var buckets = Dictionary(grouping: files, by: \.size).values.filter { $0.count > 1 }
        for sample in [true, false] {
            var next: [[DuplicateFile]] = []
            let total = buckets.reduce(0) { $0 + $1.count }
            var completed = 0
            for bucket in buckets {
                var byHash: [Data: [DuplicateFile]] = [:]
                for file in bucket {
                    try Task.checkCancellation()
                    completed += 1
                    if completed == 1 || completed % (sample ? 100 : 10) == 0 {
                        await progress("\(sample ? "Sampling" : "Hashing") \(completed) of \(total)…")
                    }
                    do { byHash[try file.digest(sampleOnly: sample), default: []].append(file) }
                    catch { try Task.checkCancellation(); result.skipped += 1 }
                }
                next.append(contentsOf: byHash.values.filter { $0.count > 1 })
            }
            buckets = next
        }
        await progress("Comparing files byte by byte…")
        for bucket in buckets {
            try Task.checkCancellation()
            let reference = bucket[0]
            var matches = [reference]
            for file in bucket.dropFirst() {
                do {
                    if try reference.matches(file) { matches.append(file) }
                    else { result.skipped += 1 }
                } catch { try Task.checkCancellation(); result.skipped += 1 }
            }
            guard matches.count > 1, matches.allSatisfy(\.unchanged) else { continue }
            result.verified.append(DuplicateGroup(files: matches))
        }
        result.verified.sort { $0.possibleSavings > $1.possibleSavings }
        guard visual else { return result }
        // Each exact set contributes only one candidate to the visual pass.
        let redundant = Set(result.verified.flatMap { $0.files.dropFirst().map(\.url) })
        var bins: [Int: [FrameSample]] = [:]
        for (i, file) in files.enumerated() where !redundant.contains(file.url) {
            try Task.checkCancellation()
            await progress("Checking visual similarity · \(i + 1) of \(files.count)…")
            do {
                let sample = try await FrameSample(file)
                // Bound work for large libraries with thousands of equal-length clips.
                let key = Int(sample.duration)
                var found = false
                for bin in (key - 1)...(key + 1) {
                    if let j = bins[bin]?.suffix(128).firstIndex(where: { $0.similar(to: sample) }) {
                        bins[bin]?[j].files.append(file)
                        found = true
                        break
                    }
                }
                if !found { bins[key, default: []].append(sample) }
            } catch { try Task.checkCancellation(); result.unavailableSamples += 1 }
        }
        result.suggestions = bins.values.flatMap { $0 }.compactMap { sample in
            guard sample.files.count > 1 else { return nil }
            let current = sample.files.filter(\.unchanged)
            return current.count > 1 ? DuplicateGroup(files: current) : nil
        }
        return result
    }
}

// Conservative suggestions only, limited to AVFoundation-readable media.
// Reject static or almost-blank frames to avoid matching unrelated titles.
private struct FrameSample {
    var files: [DuplicateFile]
    let duration: Double
    let pixels: [[UInt8]]

    init(_ file: DuplicateFile) async throws {
        let asset = try SystemInspector.localAsset(file.url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, (1...31_536_000).contains(duration) else { throw CocoaError(.fileReadCorruptFile) }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 128, height: 128)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        var samples: [[UInt8]] = []
        for fraction in [0.2, 0.5, 0.8] {
            try Task.checkCancellation()
            let image = try await generator.image(at: CMTime(seconds: fraction * duration, preferredTimescale: 600)).image
            var gray = [UInt8](repeating: 0, count: 16 * 16)
            try gray.withUnsafeMutableBytes { pixels in
                guard let c = CGContext(data: pixels.baseAddress, width: 16, height: 16, bitsPerComponent: 8,
                                        bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                c.interpolationQuality = .high
                c.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            }
            guard Int(gray.max()!) - Int(gray.min()!) > 45 else { throw CocoaError(.fileReadCorruptFile) }
            samples.append(gray)
        }
        guard Self.difference(samples[0], samples[2]) > 12, file.unchanged else { throw CocoaError(.fileReadCorruptFile) }
        self.duration = duration
        files = [file]
        pixels = samples
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).reduce(0) { sum, pair in sum + abs(Int(pair.0) - Int(pair.1)) } / a.count
    }

    func similar(to other: Self) -> Bool {
        abs(duration - other.duration) < 0.75
            && zip(pixels, other.pixels).allSatisfy { Self.difference($0, $1) < 9 }
    }
}
