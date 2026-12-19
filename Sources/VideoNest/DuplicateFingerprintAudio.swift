// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Corroboration only. Compare the shape of the first track's short-term
/// autocorrelation, independent of gain. Never use sound alone to form a group.
struct DuplicateFingerprintAudio: Codable, Sendable {
    private let windows: [SIMD8<Int8>?]

    static func read(_ asset: AVURLAsset, duration: Double) async throws -> Self? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 8000, AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(pcm) else { return nil }
        let limit = min(duration, 32)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: limit, preferredTimescale: 8000))
        let buffers = reader.outputProvider(for: pcm)
        try reader.start()
        defer { reader.cancelReading() }
        var samples = [Int16](repeating: 0, count: Int(limit * 8000))
        var count = 0
        while let buffer = try await buffers.next() {
            try Task.checkCancellation()
            count += 1
            let start = buffer.presentationTimeStamp.seconds * 8000
            guard count <= 4096, start.isFinite, (-8000...256000).contains(start) else { return nil }
            let index = Int(start.rounded())
            let copied = buffer.withUnsafeSampleBuffer { sample in
                guard let data = sample.dataBuffer, let description = sample.formatDescription,
                      let format = description.audioStreamBasicDescription,
                      format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
                      format.mSampleRate == 8000, format.mBytesPerFrame == 2, format.mChannelsPerFrame == 1
                else { return false }
                let end = min(samples.count, index + min(sample.numSamples, samples.count))
                let begin = max(index, 0)
                guard begin < end else { return true }
                return samples.withUnsafeMutableBytes { bytes in
                    CMBlockBufferCopyDataBytes(data, atOffset: (begin - index) * 2, dataLength: (end - begin) * 2,
                                               destination: bytes.baseAddress! + begin * 2) == noErr
                }
            }
            if !copied { return nil }
        }
        guard reader.status == .completed else { return nil }
        var windows: [SIMD8<Int8>?] = []
        for start in stride(from: 0, through: samples.count - 1000, by: 1000) {
            try Task.checkCancellation()
            var energy: Int64 = 0
            var products = SIMD8<Int64>.zero
            for i in stride(from: start + 32, to: start + 1000, by: 4) {
                let value = Int64(samples[i])
                energy += value * value
                for (j, lag) in [1, 2, 3, 5, 8, 13, 21, 32].enumerated() {
                    products[j] += value * Int64(samples[i - lag])
                }
            }
            if energy < 242 * 64 * 64 { windows.append(nil); continue }
            windows.append(SIMD8<Int8>(clamping: (products &* 100) / energy))
        }
        return Self(windows: windows)
    }

    func similarity(to other: Self, offset: Int, from start: Int, through end: Int) -> Int? {
        var count = 0, error = 0
        for i in windows.indices where i >= start && i <= end {
            let j = i + offset
            guard other.windows.indices.contains(j), let a = windows[i], let b = other.windows[j] else { continue }
            count += 1
            for k in 0..<8 { error += abs(Int(a[k]) - Int(b[k])) }
        }
        return count >= 4 ? max(0, 100 - error / (8 * count)) : nil
    }
}
