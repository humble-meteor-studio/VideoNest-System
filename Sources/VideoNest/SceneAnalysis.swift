// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Accelerate
import AVFoundation
import Combine

/// Advisory, bounded evidence only. No library watcher starts a scan, and no
/// image or audio data is written to the source directory.
struct SceneAnalysis: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case scene = "Scene", black = "Black picture", freeze = "Possible freeze"
        case quiet = "Silence", lead = "Possible intro", tail = "Possible ending"
    }

    struct Suggestion: Codable, Sendable, Identifiable {
        let id: UUID
        let kind: Kind
        let start: Double
        let end: Double
        let reason: String
    }

    private(set) var url: URL
    let stamp: [Int64]
    let duration: Double
    let hasAudio: Bool
    var suggestions: [Suggestion] = []
    var limited = false
    var current: Bool { NLEImport.identity(url) == stamp }

    struct Measurement: Sendable {
        let uptime: Double
        let peakBytes: Int64
        let freeBytes: Int?
        let internalVolume: Bool?
        let cacheBytes: Int

        @concurrent static func read(_ url: URL) async -> Self {
            var usage = rusage()
            _ = getrusage(RUSAGE_SELF, &usage)
            let storage = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeIsInternalKey])
            return Self(uptime: ProcessInfo.processInfo.systemUptime, peakBytes: Int64(usage.ru_maxrss),
                        freeBytes: storage?.volumeAvailableCapacity, internalVolume: storage?.volumeIsInternal,
                        cacheBytes: await Cache.shared.bytes)
        }
    }

    /// Cache payloads are charged by encoded size. File identity includes
    /// device, inode, length and nanosecond change time, checked again on use.
    private actor Cache {
        static let shared = Cache()
        private let limit = 16 << 20
        private var values: [URL: Data] = [:]
        private var queue: [URL] = []
        private(set) var bytes = 0

        private func remove(_ url: URL) {
            bytes -= values.removeValue(forKey: url)?.count ?? 0
            queue.removeAll { $0 == url }
        }
        func lookup(_ url: URL, stamp: [Int64]) -> SceneAnalysis? {
            guard let data = values[url] else { return nil }
            guard var result = try? JSONDecoder().decode(SceneAnalysis.self, from: data),
                  result.stamp == stamp, result.current else { remove(url); return nil }
            // JSON round-tripping can turn a relative file URL into its
            // absolute form. Preserve the exact key supplied by the library.
            result.url = url
            queue.removeAll { $0 == url }
            queue.append(url)
            return result
        }
        func store(_ result: SceneAnalysis) {
            guard let data = try? JSONEncoder().encode(result), data.count <= limit, result.current else { return }
            remove(result.url)
            while bytes + data.count > limit || queue.count >= 256 {
                guard let oldest = queue.first else { break }
                remove(oldest)
            }
            values[result.url] = data
            queue.append(result.url)
            bytes += data.count
        }
    }

    typealias Checkpoint = @MainActor @Sendable (Double) async throws -> Void

    @concurrent static func run(_ url: URL, checkpoint: @escaping Checkpoint) async throws
        -> (analysis: SceneAnalysis, reused: Bool) {
        try Task.checkCancellation()
        guard url.isFileURL, let stamp = NLEImport.identity(url) else { throw NLEImport.Failure.changed }
        try await checkpoint(0)
        if let result = await Cache.shared.lookup(url, stamp: stamp) {
            try await checkpoint(1)
            try Task.checkCancellation()
            guard result.current else { throw NLEImport.Failure.changed }
            return (result, true)
        }
        let asset = AVURLAsset(url: url)
        async let video = asset.loadTracks(withMediaType: .video)
        async let sound = asset.loadTracks(withMediaType: .audio)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, let picture = try await video.first else {
            throw NLEImport.Failure.invalidMedia
        }
        let audio = try await sound.first
        var result = SceneAnalysis(url: url, stamp: stamp, duration: duration, hasAudio: audio != nil)
        try await result.video(asset, picture, checkpoint)
        if let audio { try await result.audio(asset, audio, checkpoint) }
        result.edges()
        result.suggestions.sort { $0.start < $1.start }
        try await checkpoint(1)
        try Task.checkCancellation()
        guard result.current else { throw NLEImport.Failure.changed }
        await Cache.shared.store(result)
        return (result, false)
    }

    private mutating func add(_ kind: Kind, _ a: Double, _ b: Double, _ why: String) {
        guard a >= 0, a < min(duration, b) else { return }
        guard suggestions.count < 4096 else { limited = true; return }
        suggestions.append(.init(id: UUID(), kind: kind, start: a, end: min(duration, b), reason: why))
    }

    private mutating func edges() {
        let clues = suggestions.filter { [.black, .quiet, .freeze].contains($0.kind) }
        if let first = clues.filter({ $0.start <= 0.2 && $0.end < duration }).max(by: { $0.end < $1.end }) {
            add(.lead, 0, first.end, first.kind.rawValue + " at the beginning. Review before omitting it.")
        }
        if let last = clues.filter({ $0.end >= duration - 0.2 && $0.start > 0 }).min(by: { $0.start < $1.start }) {
            add(.tail, last.start, duration, last.kind.rawValue + " at the end. This may be intentional.")
        }
    }

    private struct Span {
        var start: Double?
        mutating func observe(_ match: Bool, at t: Double, minimum: Double) -> Double? {
            if match {
                if start == nil { start = t }
                return nil
            }
            defer { start = nil }
            guard let start, t - start >= minimum else { return nil }
            return start
        }
    }

    // Sample the centre of 32 × 18 grid cells. Colour differences prevent
    // equally bright but distinct shots from collapsing to the same luma.
    private static func grid(_ image: CVPixelBuffer) throws -> [UInt8] {
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else {
            throw NLEImport.Failure.invalidMedia
        }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { throw NLEImport.Failure.invalidMedia }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let stride = CVPixelBufferGetBytesPerRow(image)
        guard w > 0, h > 0, stride >= w*4 else { throw NLEImport.Failure.invalidMedia }
        var rgb = [UInt8]()
        rgb.reserveCapacity(32*18*3)
        for y in 0..<18 {
            let line = base.advanced(by: (2*y+1)*h/36*stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<32 {
                let i = (2*x+1)*w/64*4
                rgb.append(line[i]); rgb.append(line[i+1]); rgb.append(line[i+2])
            }
        }
        return rgb
    }

    @concurrent private mutating func video(_ asset: AVAsset, _ track: AVAssetTrack,
                                             _ checkpoint: Checkpoint) async throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw NLEImport.Failure.invalidMedia }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        var previous: [UInt8]?
        var last = 0.0, next = 0.0, cut = 0.0, reported = -1.0, reportedAt = 0.0
        var black = Span(), freeze = Span()
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            let t = sample.presentationTimeStamp.seconds
            guard t.isFinite, t >= 0, t < duration, t + 0.00001 >= next else { continue }
            let rgb = try sample.withUnsafeSampleBuffer { buffer in
                guard let image = buffer.imageBuffer else { throw NLEImport.Failure.invalidMedia }
                return try Self.grid(image)
            }
            let dark = rgb.lazy.filter { $0 <= 16 }.count * 100 >= rgb.count * 98
            if let a = black.observe(dark, at: t, minimum: 0.38) {
                add(.black, a, t, "At least 98% of sampled colour values were 16/255 or darker.")
            }
            if let previous {
                var total = 0
                for i in rgb.indices { total += abs(Int(rgb[i]) - Int(previous[i])) }
                let delta = Double(total) / Double(rgb.count)
                if delta >= 42, t - cut >= 0.2 {
                    add(.scene, cut, t, "Mean colour change at the next cut was \(Int(delta))/255.")
                    cut = t
                }
                if let a = freeze.observe(!dark && delta < 0.7, at: !dark && delta < 0.7 ? last : t, minimum: 1.2) {
                    add(.freeze, a, t, "Mean colour change below 0.7/255 for at least 1.2 s. A still shot is possible.")
                }
            }
            previous = rgb
            last = t
            next = (floor(t * 5 + 0.0001) + 1) / 5
            let progress = t / duration * (hasAudio ? 0.8 : 1)
            let now = ProcessInfo.processInfo.systemUptime
            if progress - reported >= 0.02 || now - reportedAt > 0.12 {
                try await checkpoint(progress)
                guard current else { throw NLEImport.Failure.changed }
                reported = progress
                reportedAt = now
            }
        }
        guard reader.status == .completed, previous != nil else { throw reader.error ?? NLEImport.Failure.invalidMedia }
        if let a = black.observe(false, at: duration, minimum: 0.38) {
            add(.black, a, duration, "At least 98% of sampled colour values were 16/255 or darker.")
        }
        if let a = freeze.observe(false, at: duration, minimum: 1.2) {
            add(.freeze, a, duration, "Less than 0.7/255 mean change. Check for an intentional still.")
        }
        if cut > 0 { add(.scene, cut, duration, "Last shot after a large colour change.") }
    }

    @concurrent private mutating func audio(_ asset: AVAsset, _ track: AVAssetTrack,
                                             _ checkpoint: Checkpoint) async throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw NLEImport.Failure.invalidMedia }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        var pcm = [Float]()
        var quiet = Span(), last = 0.0, posted = 0.0, wall = 0.0
        let why = "First audio track stayed below −50 dBFS for at least 0.5 s."
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            let t = sample.presentationTimeStamp.seconds
            guard t.isFinite, t >= -1, sample.sampleCount > 0, sample.sampleCount <= 1_048_576 else {
                throw NLEImport.Failure.invalidMedia
            }
            if abs(last - t) > 0.002, let a = quiet.observe(false, at: last, minimum: 0.5) {
                add(.quiet, a, last, why)
            }
            try sample.withUnsafeSampleBuffer { buffer in
                guard let block = buffer.dataBuffer, let format = buffer.formatDescription?.audioStreamBasicDescription,
                      format.mSampleRate == 48_000, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
                      (1...8).contains(format.mChannelsPerFrame) else { throw NLEImport.Failure.invalidMedia }
                let channels = Int(format.mChannelsPerFrame)
                let size = buffer.numSamples * channels
                guard block.dataLength == size * MemoryLayout<Float>.size else { throw NLEImport.Failure.invalidMedia }
                if pcm.count < size { pcm = [Float](repeating: 0, count: size) }
                let status = pcm.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: block.dataLength, destination: $0.baseAddress!)
                }
                guard status == noErr else { throw NLEImport.Failure.invalidMedia }
                try pcm.withUnsafeBufferPointer { data in
                    for frame in stride(from: 0, to: buffer.numSamples, by: 4800) {
                        let time = max(0, t + Double(frame) / 48_000)
                        let count = min(4800, buffer.numSamples - frame)
                        var peak: Float = 0
                        vDSP_maxmgv(data.baseAddress! + frame*channels, 1, &peak, vDSP_Length(count*channels))
                        guard peak.isFinite else { throw NLEImport.Failure.invalidMedia }
                        if let a = quiet.observe(peak < 0.00316227766, at: time, minimum: 0.5) {
                            add(.quiet, a, time, why)
                        }
                    }
                }
            }
            last = t + Double(sample.sampleCount) / 48_000
            let now = ProcessInfo.processInfo.systemUptime
            if last - posted >= duration * 0.06 || now - wall > 0.12 {
                try await checkpoint(0.8 + 0.2 * min(1, max(0, last/duration)))
                guard current else { throw NLEImport.Failure.changed }
                posted = last
                wall = now
            }
        }
        guard reader.status == .completed else { throw reader.error ?? NLEImport.Failure.invalidMedia }
        if let a = quiet.observe(false, at: last, minimum: 0.5) { add(.quiet, a, last, why) }
    }
}

/// This is the entire work queue. Creating the session is inert. Start is
/// invoked only by explicit Analyze actions, never by onAppear or indexing.
@MainActor final class SceneAnalysisSession: ObservableObject {
    @Published private(set) var current: URL?
    @Published private(set) var fraction = 0.0
    @Published private(set) var reports: [URL: SceneAnalysis] = [:]
    @Published private(set) var released = Set<URL>()
    @Published private(set) var errors: [URL: String] = [:]
    @Published private(set) var reused = 0
    @Published private(set) var paused = false
    @Published private(set) var running = false
    @Published private(set) var cancelled = false
    @Published private(set) var before: SceneAnalysis.Measurement?
    @Published private(set) var latest: SceneAnalysis.Measurement?
    private var queue: [URL] = []
    private var task: Task<Void, Never>?
    private let maxOpenSuggestions: Int
    private var preferred: URL?
    private var retained: [URL] = []
    private var count = 0

    init(maxOpenSuggestions: Int = 65_536) {
        self.maxOpenSuggestions = max(1, maxOpenSuggestions)
    }

    // Keep the inspected result available as other files finish. Releasing
    // older reports is independent of the cache and any saved collections.
    private func retain(_ result: SceneAnalysis) {
        retained.append(result.url)
        reports[result.url] = result
        count += result.suggestions.count
        while retained.count > 1, count > maxOpenSuggestions || retained.count > 256 {
            guard let index = retained.firstIndex(where: { $0 != preferred }) else { break }
            let url = retained.remove(at: index)
            count -= reports.removeValue(forKey: url)?.suggestions.count ?? 0
            released.insert(url)
        }
    }

    func prioritize(_ url: URL) {
        preferred = url
        if let index = queue.firstIndex(of: url) {
            queue.remove(at: index)
            queue.insert(url, at: 0)
        }
    }

    func pause(_ value: Bool) { paused = value }
    func cancel() { task?.cancel() }

    func start(_ urls: [URL]) {
        guard !running, !urls.isEmpty else { return }
        var seen = Set<URL>()
        queue = urls.filter { seen.insert($0).inserted }
        preferred = queue.first
        retained.removeAll()
        released.removeAll()
        count = 0
        fraction = 0
        paused = false
        cancelled = false
        reused = 0
        reports.removeAll()
        errors.removeAll()
        running = true
        task = Task { [self] in
            defer {
                running = false
                paused = false
                cancelled = Task.isCancelled
                current = nil
                queue.removeAll()
                task = nil
            }
            while !queue.isEmpty, !Task.isCancelled {
                let url = queue.removeFirst()
                current = url
                fraction = 0
                before = await SceneAnalysis.Measurement.read(url)
                latest = before
                do {
                    let result = try await SceneAnalysis.run(url) { [weak self] value in
                        guard let self else { throw CancellationError() }
                        while self.paused { try await Task.sleep(for: .milliseconds(50)) }
                        try Task.checkCancellation()
                        self.fraction = value
                        if ProcessInfo.processInfo.systemUptime - (self.latest?.uptime ?? 0) > 0.2 {
                            self.latest = await SceneAnalysis.Measurement.read(url)
                        }
                    }
                    try Task.checkCancellation()
                    guard result.analysis.current else { throw NLEImport.Failure.changed }
                    retain(result.analysis)
                    if result.reused { reused += 1 }
                } catch is CancellationError { return }
                catch { errors[url] = error.localizedDescription }
                latest = await SceneAnalysis.Measurement.read(url)
            }
        }
    }
}
