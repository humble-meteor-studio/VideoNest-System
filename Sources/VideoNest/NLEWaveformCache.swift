// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Accelerate
import AVFoundation

/// Peak envelopes belong to the source track, not a particular edit or zoom.
/// Only visible columns are projected into sequence time. These disposable
/// values live in memory, never alongside the user's media or project.
actor NLEWaveformCache {
    static let shared = NLEWaveformCache()

    struct Progress: Sendable {
        let fraction: Double
        let estimatedBytes: Int
    }
    typealias Observer = @MainActor @Sendable (Progress) -> Void

    enum Failure: LocalizedError {
        case invalid, changed, track, decode
        var errorDescription: String? {
            switch self {
            case .invalid: "The waveform range is invalid."
            case .changed: "The audio source is unavailable or has changed."
            case .track: "The selected audio track is unavailable."
            case .decode: "The audio waveform could not be decoded."
            }
        }
    }

    private struct Key: Hashable, Sendable {
        let id: UUID
        let url: URL
        let duration: Int64
        let track: Int
        let fingerprint: String?
        let revision: [Int64]

        init(_ source: NLESource, _ track: Int) throws {
            id = source.id
            url = source.url
            duration = source.duration
            fingerprint = source.fingerprint
            self.track = track
            revision = try Self.version(url)
        }

        static func version(_ url: URL) throws -> [Int64] {
            var s = stat()
            guard url.isFileURL, lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw Failure.changed }
            return [Int64(s.st_dev), Int64(bitPattern: s.st_ino), s.st_size,
                    Int64(s.st_ctimespec.tv_sec), Int64(s.st_ctimespec.tv_nsec)]
        }
    }

    private struct Envelope: Sendable {
        let bins: [Float]
        let step: Int64
        var bytes: Int { bins.count * MemoryLayout<Float>.size }

        func project(_ clip: NLEClip, _ visible: Range<Int64>, _ columns: Int) -> [Float] {
            let span = Int128(visible.upperBound - visible.lowerBound)
            let audio = clip.audio ?? NLEAudioSettings()
            guard audio.offset > -clip.duration, audio.offset < clip.duration else {
                return [Float](repeating: 0, count: columns)
            }
            let start = clip.start + max(0, audio.offset)
            let stop = clip.end + min(0, audio.offset)
            let fadeIn = min(stop - start, audio.fadeIn)
            let fadeOut = min(stop - start, audio.fadeOut)
            func boundary(_ i: Int) -> Int64 {
                visible.lowerBound + Int64(Int128(i) * span / Int128(columns))
            }
            return bins.withUnsafeBufferPointer { data in
                var peaks = [Float](repeating: 0, count: columns)
                for i in peaks.indices {
                    let a = boundary(i)
                    let b = max(a + 1, boundary(i + 1))
                    let lower = max(start, a), upper = min(b, stop)
                    guard lower < upper, let left = clip.sourceTime(at: lower - audio.offset),
                          let right = clip.sourceTime(at: upper - audio.offset - 1) else { continue }
                    let from = Int(left / step), to = Int(right / step)
                    guard from <= to, to < data.count else { continue }
                    var peak: Float = 0
                    vDSP_maxv(data.baseAddress! + from, 1, &peak, vDSP_Length(to - from + 1))
                    var envelope: Float = 1
                    if fadeIn > 0 { envelope = min(envelope, Float(upper - start)/Float(fadeIn)) }
                    if fadeOut > 0 { envelope = min(envelope, Float(stop - lower)/Float(fadeOut)) }
                    let middle = lower + (upper - lower) / 2
                    if let duration = clip.audioCrossfade, duration > 0 {
                        envelope *= min(1, Float(middle - clip.start) / Float(duration))
                    }
                    let animated = clip.keyframes?.isEmpty == false ? clip.animatedValue(.gain, at: middle) : nil
                    peaks[i] = min(1, peak * Float(animated ?? clip.gain) * envelope)
                }
                return peaks
            }
        }
    }

    private struct Waiter {
        let progress: Observer
        let continuation: CheckedContinuation<Envelope, Error>
    }

    private struct Job {
        var active: Bool
        var waiters: [UUID: Waiter]
    }

    private let budget: Int
    private var cache: [Key: Envelope] = [:]
    private var recency: [Key] = []
    private var jobs: [Key: Job] = [:]
    private var queue: [Key] = []
    private var running: (key: Key, task: Task<Void, Never>)?
    private(set) var cachedBytes = 0
    private(set) var scans = 0

    init(byteLimit: Int = 64 << 20) {
        budget = max(4, byteLimit)
    }

    /// The caller can cancel its view task without cancelling another view's
    /// request for the same track. One decoder is active at a time.
    func peaks(for source: NLESource, clip: NLEClip, visible: Range<Int64>, columns: Int,
               trackIndex requested: Int? = nil, active: Bool = true, progress: @escaping Observer = { _ in }) async throws -> [Float] {
        try Task.checkCancellation()
        let trackIndex = requested ?? clip.audioIndex ?? 0
        guard visible.lowerBound >= 0, !visible.isEmpty, (1...65_536).contains(columns),
              source.id == clip.sourceID, clip.start >= 0, clip.duration > 0, clip.start <= Int64.max - clip.duration,
              clip.sourceIn >= 0, clip.sourceOut <= source.duration, clip.sourceOut > clip.sourceIn,
              clip.gain >= 0, Float(clip.gain).isFinite, trackIndex >= 0 else { throw Failure.invalid }
        guard clip.frozenAt == nil, clip.reverse != true, visible.overlaps(clip.start..<clip.end) else {
            return [Float](repeating: 0, count: columns)
        }
        let key = try Key(source, trackIndex)
        let envelope: Envelope
        if let stored = cache[key] {
            recency.removeAll { $0 == key }
            recency.append(key)
            envelope = stored
        } else {
            let token = UUID()
            envelope = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if jobs[key] == nil {
                        jobs[key] = Job(active: active, waiters: [:])
                        queue.append(key)
                    }
                    if active { jobs[key]?.active = true }
                    jobs[key]?.waiters[token] = Waiter(progress: progress, continuation: continuation)
                    startNext()
                }
            } onCancel: {
                Task { await self.cancel(key, token: token) }
            }
        }
        try Task.checkCancellation()
        await progress(Progress(fraction: 1, estimatedBytes: envelope.bytes))
        try Task.checkCancellation()
        return envelope.project(clip, visible, columns)
    }

    /// Drop unused envelopes and stop any associated work. Nothing on disk is
    /// removed. A new inode or metadata change invalidates a reused filename.
    func retain(sources: [NLESource]) {
        let ids = Set(sources.map(\.id))
        for key in recency where !ids.contains(key.id) { evict(key) }
        for (key, job) in jobs where !ids.contains(key.id) {
            for token in job.waiters.keys { cancel(key, token: token) }
        }
    }

    private func evict(_ key: Key) {
        cachedBytes -= cache.removeValue(forKey: key)?.bytes ?? 0
        recency.removeAll { $0 == key }
    }

    private func cancel(_ key: Key, token: UUID) {
        guard let waiter = jobs[key]?.waiters.removeValue(forKey: token) else { return }
        waiter.continuation.resume(throwing: CancellationError())
        if jobs[key]?.waiters.isEmpty == true {
            jobs[key] = nil
            queue.removeAll { $0 == key }
            if running?.key == key { running?.task.cancel() }
        }
    }

    private func startNext() {
        guard running == nil, !queue.isEmpty else { return }
        let key = queue.remove(at: queue.firstIndex { jobs[$0]?.active == true } ?? 0)
        // 1 ms bins at 48 kHz. Widen them for long assets to stay below
        // 16 MiB per track, and reserve room before allocating the new bins.
        var stride = 48
        let total = NLETime.sampleIndex(atOrAfter: key.duration, rate: 48_000)!
        let capacity = min(16 << 20, budget) / MemoryLayout<Float>.size
        while (total - 1) / Int64(stride) >= capacity { stride *= 2 }
        let count = Int((total - 1) / Int64(stride)) + 1
        let bytes = count * MemoryLayout<Float>.size
        while cachedBytes + bytes > budget, let oldest = recency.first { evict(oldest) }
        scans += 1
        let task = Task(priority: .utility) {
            do {
                let envelope = try await Self.decode(key, count: count, stride: stride) { fraction in
                    await self.report(key, Progress(fraction: fraction, estimatedBytes: bytes))
                }
                try Task.checkCancellation()
                cache[key] = envelope
                recency.append(key)
                cachedBytes += envelope.bytes
                if let job = jobs.removeValue(forKey: key) {
                    for waiter in job.waiters.values { waiter.continuation.resume(returning: envelope) }
                }
            } catch {
                // A new request can have arrived after the last waiter
                // cancelled this decode. Its queue entry belongs to a new job.
                if !Task.isCancelled, let job = jobs.removeValue(forKey: key) {
                    for waiter in job.waiters.values { waiter.continuation.resume(throwing: error) }
                }
            }
            running = nil
            startNext()
        }
        running = (key, task)
    }

    private func report(_ key: Key, _ value: Progress) async {
        guard !Task.isCancelled, let job = jobs[key] else { return }
        for observer in job.waiters.values { await observer.progress(value) }
    }

    @concurrent private static func decode(_ key: Key, count: Int, stride: Int,
        progress: @Sendable (Double) async -> Void) async throws -> Envelope {
        await progress(0)
        try Task.checkCancellation()
        let asset = AVURLAsset(url: key.url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.indices.contains(key.track) else { throw Failure.track }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tracks[key.track], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw Failure.decode }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        var bins = [Float](repeating: 0, count: count)
        var pcm = [Float]()
        var reported = 0.0
        var read = false
        while let buffer = try await provider.next() {
            try Task.checkCancellation()
            guard buffer.sampleCount > 0 else { continue }
            let pts = buffer.presentationTimeStamp.convertScale(48_000, method: .default)
            guard pts.isNumeric, buffer.sampleCount <= 1_048_576,
                  pts.value >= -Int64(buffer.sampleCount), pts.value < Int64(count * stride) else {
                throw Failure.decode
            }
            let start = Int(pts.value)
            try buffer.withUnsafeSampleBuffer { sample in
                guard let block = sample.dataBuffer, let format = sample.formatDescription?.audioStreamBasicDescription,
                      format.mSampleRate == 48_000, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
                      (1...8).contains(format.mChannelsPerFrame) else { throw Failure.decode }
                let channels = Int(format.mChannelsPerFrame)
                let size = sample.numSamples * channels
                guard block.dataLength == size * MemoryLayout<Float>.size else { throw Failure.decode }
                if pcm.count < size { pcm = [Float](repeating: 0, count: size) }
                let result = pcm.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: block.dataLength, destination: $0.baseAddress!)
                }
                guard result == noErr else { throw Failure.decode }
                try pcm.withUnsafeBufferPointer { data in
                    var frame = max(0, -start)
                    while frame < sample.numSamples {
                        let bin = (start + frame) / stride
                        if bin >= count { break }
                        let end = min(sample.numSamples, (bin + 1) * stride - start)
                        var peak: Float = 0
                        vDSP_maxmgv(data.baseAddress! + frame * channels, 1, &peak, vDSP_Length((end - frame) * channels))
                        guard peak.isFinite else { throw Failure.decode }
                        bins[bin] = max(bins[bin], peak)
                        frame = end
                        read = true
                    }
                }
            }
            let fraction = Double(start + buffer.sampleCount) / Double(count * stride)
            if fraction >= reported + 0.01 && fraction < 1 { await progress(fraction); reported = fraction }
        }
        guard reader.status == .completed, read else { throw reader.error ?? Failure.decode }
        guard try Key.version(key.url) == key.revision else { throw Failure.changed }
        return Envelope(bins: bins, step: NLETime.scale / 48_000 * Int64(stride))
    }
}
