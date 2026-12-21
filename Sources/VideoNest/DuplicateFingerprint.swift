// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// All times in seconds. To compare with the first file in a group, play
/// this file at referenceTime + offset. Similarity describes samples only.
struct DuplicateEvidence: Codable, Sendable {
    let similarity: Int
    let offset: Double
    let referenceStart: Double
    let overlap: Double
    let matchedFrames: Int
    let comparedFrames: Int
    let transform: String
    let audioSimilarity: Int?
    let partial: Bool

    var summary: String {
        var items = ["\(similarity)% visual similarity", "\(matchedFrames)/\(DuplicateText.count(comparedFrames, "frame"))"]
        if partial { items.append(String(format: "Partial overlap ≈ %.1f s", overlap)) }
        if offset != 0 { items.append(String(format: "Offset %+.2f s", offset)) }
        if transform != "Original" { items.append(transform) }
        if let audioSimilarity { items.append("\(audioSimilarity)% audio similarity") }
        return items.joined(separator: " · ")
    }
}

/// Session-only cache. No media or fingerprints are written to disk.
/// Files keep their original identity even when a path is reused.
actor DuplicateFingerprintCache {
    static let shared = DuplicateFingerprintCache()
    private var entries: [URL: (file: DuplicateFile, sample: DuplicateFingerprint, use: Int)] = [:]
    private var clock = 0
    private var generation = 0

    func clear() {
        entries.removeAll()
        generation += 1
    }

    func read(_ file: DuplicateFile) async throws -> DuplicateFingerprint {
        try Task.checkCancellation()
        guard file.unchanged else { throw CocoaError(.fileReadUnknown) }
        if let hit = entries[file.url], hit.file.unchanged {
            clock += 1
            entries[file.url]?.use = clock
            return hit.sample
        }
        let start = generation
        let sample = try await DuplicateFingerprint.read(file.url)
        try Task.checkCancellation()
        guard file.unchanged else { throw CocoaError(.fileReadUnknown) }
        guard generation == start else { return sample }
        clock += 1
        // Evict in batches so large scans don't search the full cache on every file.
        if entries.count >= 2048 {
            let threshold = clock - 1792
            entries = entries.filter { $0.value.use > threshold }
        }
        entries[file.url] = (file, sample, clock)
        return sample
    }
}

struct DuplicateFingerprint: Codable, Sendable {
    let duration: Double
    let step: Int
    let frames: [Frame]
    let audio: DuplicateFingerprintAudio?

    /// Use a common 1/8 s grid and powers of two. A short excerpt and a
    /// longer recording then share comparison points even at different rates.
    @concurrent static func read(_ url: URL) async throws -> Self {
        let asset = try SystemInspector.localAsset(url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, (1...31_536_000).contains(duration) else { throw CocoaError(.fileReadCorruptFile) }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 128, height: 128)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        var step = 1
        while duration * 8 > Double(step * 40) { step *= 2 }
        var frames: [Frame] = []
        for tick in stride(from: step, to: Int(ceil(duration * 8)), by: step) {
            try Task.checkCancellation()
            let time = CMTime(value: Int64(tick), timescale: 8)
            // Individual gaps or solid title cards needn't disqualify a movie.
            if let image = try? await generator.image(at: time).image, let frame = Frame(tick, image) {
                frames.append(frame)
            }
        }
        try Task.checkCancellation()
        guard frames.count >= 4, let first = frames.first,
              let second = frames.first(where: { first.distance(to: $0) >= 4 }),
              frames.contains(where: { first.distance(to: $0) >= 4 && second.distance(to: $0) >= 4 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let audio = try? await DuplicateFingerprintAudio.read(asset, duration: duration)
        try Task.checkCancellation()
        return Self(duration: duration, step: step, frames: frames, audio: audio)
    }

    struct Frame: Codable, Sendable {
        let tick: Int
        let pixels: [UInt8]
        let hash: UInt64

        init?(_ tick: Int, _ image: CGImage) {
            var gray = [UInt8](repeating: 0, count: 256)
            gray.withUnsafeMutableBytes { pixels in
                guard let context = CGContext(data: pixels.baseAddress, width: 16, height: 16, bitsPerComponent: 8,
                                              bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                else { return }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            }
            guard Int(gray.max()!) - Int(gray.min()!) > 45 else { return nil }
            self.init(tick, gray)
        }

        init(_ tick: Int, _ pixels: [UInt8]) {
            self.tick = tick
            self.pixels = pixels
            let mean = pixels.reduce(0) { $0 + Int($1) } / 64
            var bits: UInt64 = 0
            for y in stride(from: 0, to: 256, by: 32) {
                for i in stride(from: y, to: y + 16, by: 2) {
                    let top = Int(pixels[i]) + Int(pixels[i + 1])
                    let bottom = Int(pixels[i + 16]) + Int(pixels[i + 17])
                    bits = (bits << 1) | (top + bottom > mean ? 1 : 0)
                }
            }
            hash = bits
        }

        // The temporary index reads many candidates per orientation. Encoding
        // one blob per frame avoids 256 separate NSNumber objects per read.
        func encode(to encoder: Encoder) throws {
            var values = encoder.unkeyedContainer()
            try values.encode(tick)
            try values.encode(hash)
            try values.encode(Data(pixels))
        }

        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            tick = try values.decode(Int.self)
            hash = try values.decode(UInt64.self)
            let data = try values.decode(Data.self)
            guard data.count == 256 else { throw CocoaError(.fileReadCorruptFile) }
            pixels = Array(data)
        }

        func distance(to other: Frame) -> Double {
            var sum = 0
            for i in pixels.indices { sum += abs(Int(pixels[i]) - Int(other.pixels[i])) }
            return Double(sum) / 256
        }
    }
}
