// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine
import Darwin

private let nanos = 1_000_000_000.0

private extension RandomAccessCollection where Index == Int {
    func lastPosition(beforeOrAt time: Int64, timestamp: (Element) -> Int64) -> Int {
        var lo = startIndex, hi = endIndex
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if timestamp(self[mid]) <= time { lo = mid + 1 } else { hi = mid }
        }
        return Swift.max(startIndex, lo - 1)
    }
}

/// All reads use one descriptor, including after a rename. Nothing writes media bytes.
private struct HEVCSource: Sendable {
    let file: FileHandle
    let stamp: CacheStamp
    let index: HEVCIndex
    let keys: [Int]

    @concurrent static func read(_ url: URL, stamp: CacheStamp, videoOnly: Bool) async throws -> Self {
        try Task.checkCancellation()
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PlaybackError.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, CacheStamp(info) == stamp else { throw PlaybackError.unavailable }
        let index = try HEVCIndex.read(input: fd, videoOnly: videoOnly)
        let keys = index.video.indices.filter { index.video[$0].key }
        guard keys.first == 0, index.duration > 0 else { throw SystemRemux.UnsupportedTrack.hevc }
        return Self(file: file, stamp: stamp, index: index, keys: keys)
    }

    func bytes(_ packet: HEVCIndex.Packet) throws -> Data {
        try Task.checkCancellation()
        let fd = file.fileDescriptor
        var info = stat()
        guard packet.size > 0, packet.size <= 32 * 1024 * 1024,
              fstat(fd, &info) == 0, CacheStamp(info) == stamp else { throw PlaybackError.unavailable }
        var data = Data(count: packet.size)
        let count = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(packet.offset)) }
        guard count == packet.size else { throw PlaybackError.unavailable }
        return data
    }

    func time(_ position: Int) -> Int64 { index.video[index.presentationOrder[position]].pts }
    func position(_ seconds: Double) -> Int {
        index.presentationOrder.lastPosition(beforeOrAt: Int64((seconds * nanos).rounded())) { index.video[$0].pts }
    }
}

// VideoToolbox owns the storage. The buffer is immutable after the decode callback.
private struct Picture: @unchecked Sendable {
    let pixels: CVPixelBuffer
    let pts: Int64
}

/// Serialize VT work off the UI thread. Decode in file order, deliver in PTS order.
private actor HEVCFrames {
    let source: HEVCSource
    private var decoder: HEVCDecoder?
    private var cursor = 0
    private var entryPTS: Int64 = 0
    private var pending = [Int64: Picture]()
    private var recent = [Picture]()

    init(_ source: HEVCSource) { self.source = source }

    func picture(at position: Int) throws -> Picture {
        try Task.checkCancellation()
        let index = source.index
        let target = source.time(position)
        if let hit = recent.first(where: { $0.pts == target }) { return hit }
        let key = source.keys[source.keys.lastPosition(beforeOrAt: target) { index.video[$0].pts }]
        if pending[target] == nil && (decoder == nil || index.presentationOrder[position] < cursor || key > cursor) {
            decoder = nil
            pending.removeAll()
            cursor = key
            entryPTS = index.video[key].pts
            decoder = try HEVCDecoder(configuration: index.configuration, width: index.width, height: index.height)
        }
        pending = pending.filter { $0.key >= target }
        while pending[target] == nil {
            try Task.checkCancellation()
            guard let decoder, cursor < index.video.count, pending.count < 17 else {
                throw SystemRemux.UnsupportedTrack.hevc
            }
            let packet = index.video[cursor]
            // Leading pictures after a CRA can require references before the random access point.
            if packet.pts < entryPTS { cursor += 1; continue }
            let pixels = try decoder.decode(source.bytes(packet), pts: packet.pts)
            cursor += 1
            let frame = Picture(pixels: pixels, pts: packet.pts)
            if packet.pts >= target {
                let buffered = pending.values.reduce(0) { $0 + CVPixelBufferGetDataSize($1.pixels) }
                guard buffered + CVPixelBufferGetDataSize(pixels) <= 256 << 20 else {
                    throw SystemRemux.UnsupportedTrack.hevc
                }
                pending[packet.pts] = frame
            } else {
                remember(frame)
            }
        }
        guard let picture = pending.removeValue(forKey: target) else { throw SystemRemux.UnsupportedTrack.hevc }
        remember(picture)
        return picture
    }

    private func remember(_ frame: Picture) {
        let recentLimit = min(12, max(1, (48 << 20) / max(1, CVPixelBufferGetDataSize(frame.pixels))))
        recent.append(frame)
        if recent.count > recentLimit { recent.removeFirst(recent.count - recentLimit) }
    }
}

/// One AAC renderer, with the original packet timestamps on the video clock.
private struct HEVCAudio {
    let renderer: AVSampleBufferAudioRenderer
    let receiver: AVSampleBufferAudioRenderer.Receiver
    let format: CMAudioFormatDescription

    init(_ index: HEVCIndex, clock: AVSampleBufferRenderSynchronizer) throws {
        var description = AudioStreamBasicDescription(mSampleRate: Double(index.sampleRate),
            mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 2, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(index.channels),
            mBitsPerChannel: 0, mReserved: 0)
        var result: CMAudioFormatDescription?
        let status = index.audioConfig.withUnsafeBytes { bytes in
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                magicCookieSize: bytes.count, magicCookie: bytes.baseAddress, extensions: nil,
                formatDescriptionOut: &result)
        }
        guard status == noErr, let result else { throw SystemRemux.UnsupportedTrack.audio("AAC") }
        format = result
        renderer = AVSampleBufferAudioRenderer()
        receiver = clock.sampleBufferReceiver(adding: renderer)
    }

    func sample(_ data: Data, pts: Int64) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        let block = try CMBlockBuffer(length: data.count)
        let status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: $0.count)
        }
        var packet = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                  mDataByteSize: UInt32(data.count))
        var sample: CMSampleBuffer?
        guard status == noErr, CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil,
            dataBuffer: block, formatDescription: format, sampleCount: 1,
            presentationTimeStamp: CMTime(value: pts, timescale: 1_000_000_000),
            packetDescriptions: &packet, sampleBufferOut: &sample) == noErr,
              let sample else { throw SystemRemux.UnsupportedTrack.audio("AAC") }
        return CMReadySampleBuffer(unsafeBuffer: sample)
    }
}

@MainActor
final class HEVCPlayback: ObservableObject {
    private let source: HEVCSource
    private let frames: HEVCFrames
    private let clock = AVSampleBufferRenderSynchronizer()
    private let audio: HEVCAudio?
    private let delay: Int64
    private var previewPosition: Int?
    private var videoTask: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var position = 0
    private var stopped = false
    private var requestedTime: Double?
    private(set) var audioEnqueuedFrom: Double?
    private(set) var audioEnqueuedThrough: Double?
    private(set) var pictureTime: Double?
    @Published private(set) var image: CVPixelBuffer?
    @Published private(set) var isPlaying = false
    var onFailure: ((Error) -> Void)?
    var onFrame: (() -> Void)?
    var currentTime: Double { requestedTime ?? min(duration, max(0, clock.currentTime().seconds)) }
    var duration: Double { Double(source.index.duration) / nanos }
    var audioTime: Double? { audio == nil ? nil : clock.currentTime().seconds }
    @Published var orientation = CGAffineTransform.identity
    @Published var zoom: CGFloat = 1 {
        didSet { if zoom == 1 { pan = .zero } }
    }
    @Published var pan = CGPoint.zero
    var hasAudio: Bool { audio != nil }
    var muted: Bool {
        get { audio?.renderer.isMuted ?? true }
        set { objectWillChange.send(); audio?.renderer.isMuted = newValue }
    }
    var volume: Float {
        get { audio?.renderer.volume ?? 0 }
        set { objectWillChange.send(); audio?.renderer.volume = newValue }
    }

    static func prepare(_ url: URL, stamp: CacheStamp, videoOnly: Bool, delayMS: Int = 0) async throws -> HEVCPlayback {
        let source = try await HEVCSource.read(url, stamp: stamp, videoOnly: videoOnly)
        let frames = HEVCFrames(source)
        let first = try await frames.picture(at: 0)
        try Task.checkCancellation()
        return try HEVCPlayback(source, frames: frames, first: first, delayMS: delayMS)
    }

    private init(_ source: HEVCSource, frames: HEVCFrames, first: Picture, delayMS: Int) throws {
        self.source = source
        self.frames = frames
        delay = Int64(delayMS) * 1_000_000
        audio = source.index.audio.isEmpty ? nil : try HEVCAudio(source.index, clock: clock)
        clock.delaysRateChangeUntilHasSufficientMediaData = false
        clock.setRate(0, time: .zero)
        display(first, at: 0)
    }

    func toggle() {
        guard !stopped else { return }
        if isPlaying {
            isPlaying = false
            let time = currentTime
            if requestedTime == nil {
                freeze(at: time)
                if source.position(time) != position { seek(to: time) }
            }
        } else {
            isPlaying = true
            if currentTime >= duration { seek(to: 0) }
            else if requestedTime == nil { run(from: currentTime) }
        }
    }

    // Keep the clock and audio stopped until release. Reuse the current
    // decoder and finish one picture before chasing the latest position.
    func previewSeek(to seconds: Double) {
        guard !stopped, seconds.isFinite else { return }
        let target = min(duration, max(0, seconds))
        let next = source.position(target)
        if previewPosition == nil { freeze(at: target) }
        requestedTime = target
        previewPosition = next
        guard videoTask == nil else { return }
        videoTask = Task { [weak self, frames] in
            do {
                while let position = self?.previewPosition {
                    let frame = try await frames.picture(at: position)
                    guard !Task.isCancelled, let self else { return }
                    self.display(frame, at: position)
                    if position == self.previewPosition {
                        self.videoTask = nil
                        return
                    }
                }
            } catch { if !Task.isCancelled { self?.fail(error) } }
        }
    }

    func seek(to seconds: Double) {
        guard !stopped, seconds.isFinite else { return }
        let target = min(duration, max(0, seconds))
        freeze(at: target)
        requestedTime = target
        position = source.position(target)
        videoTask = Task { [weak self, frames, position] in
            do {
                let frame = try await frames.picture(at: position)
                guard !Task.isCancelled, let self else { return }
                self.display(frame, at: position)
                self.requestedTime = nil
                if target >= self.duration { self.isPlaying = false }
                if self.isPlaying { self.run(from: target) }
            } catch { if !Task.isCancelled { self?.fail(error) } }
        }
    }

    func canStep(_ direction: Int) -> Bool {
        !stopped && !isPlaying && (direction == 1 || direction == -1)
            && source.index.video.indices.contains(position + direction)
    }

    func step(_ direction: Int) {
        guard canStep(direction) else { return }
        seek(to: Double(source.time(position + direction)) / nanos)
    }

    func close() {
        stopped = true
        freeze(at: 0)
        isPlaying = false
        onFailure = nil
        onFrame = nil
        image = nil
    }

    private func freeze(at time: Double) {
        previewPosition = nil
        videoTask?.cancel()
        audioTask?.cancel()
        videoTask = nil
        audioTask = nil
        clock.setRate(0, time: CMTime(seconds: time, preferredTimescale: 1_000_000_000))
        audio?.receiver.flush()
        audioEnqueuedFrom = nil
        audioEnqueuedThrough = nil
    }

    private func display(_ picture: Picture, at position: Int) {
        self.position = position
        pictureTime = Double(picture.pts) / nanos
        image = picture.pixels
        onFrame?()
    }

    private func fail(_ error: Error) {
        freeze(at: currentTime)
        isPlaying = false
        onFailure?(error)
    }

    private func run(from start: Double) {
        if let audio {
            let index = source.index
            let first = index.audio.lastPosition(beforeOrAt: Int64(start * nanos) - delay) { $0.pts }
            audioTask = Task { [weak self, source, delay] in
                do {
                    // Fill the renderer before releasing the clock after a seek. Keep the
                    // same time origin even if the sound starts later than the picture.
                    var accepted = 0
                    for packet in index.audio[first...] {
                        try Task.checkCancellation()
                        let pts = packet.pts + delay
                        if pts < 0 { continue }
                        let data = try await Self.readAudio(source, packet)
                        try Task.checkCancellation()
                        let sample = try audio.sample(data, pts: pts)
                        let result = accepted < 4 ? audio.receiver.enqueueImmediately(sample)
                                                  : try await audio.receiver.enqueue(sample)
                        try Task.checkCancellation()
                        switch result {
                        case .enqueued, .enqueuedWithSuggestedFlush:
                            if accepted == 0 { self?.audioEnqueuedFrom = Double(pts) / nanos }
                            self?.audioEnqueuedThrough = Double(pts) / nanos + 1024 / Double(index.sampleRate)
                            accepted += 1
                            if accepted == 4 { self?.startClock(at: start) }
                        default: throw SystemRemux.UnsupportedTrack.audio("AAC")
                        }
                    }
                    if accepted < 4 { self?.startClock(at: start) }
                } catch { if !Task.isCancelled { self?.fail(error) } }
            }
        } else {
            startClock(at: start)
        }
    }

    private struct StalledClock: LocalizedError {
        var errorDescription: String? { "The playback clock stopped. Try reopening the video." }
    }

    // The synchronizer may remain at the seek origin while the output
    // device primes. A sleep measured on the host clock alone can present
    // multiple frames before media time starts advancing.
    private static func waitForPresentation(_ pts: Double, clock: AVSampleBufferRenderSynchronizer) async throws {
        var lead = pts - clock.currentTime().seconds
        guard lead.isFinite else { throw AVError(.invalidSourceMedia) }
        guard lead > 0 else { return }
        let deadline = ContinuousClock.now + .seconds(lead + 5)
        repeat {
            try await Task.sleep(for: .seconds(lead), tolerance: .microseconds(250))
            try Task.checkCancellation()
            lead = pts - clock.currentTime().seconds
            guard lead.isFinite else { throw AVError(.invalidSourceMedia) }
            if lead > 0 && ContinuousClock.now >= deadline { throw StalledClock() }
        } while lead > 0
    }

    private func startClock(at start: Double) {
        clock.setRate(1, time: CMTime(seconds: start, preferredTimescale: 1_000_000_000))
        videoTask = Task { [weak self, frames, source, position, clock, duration] in
            do {
                var next = position + 1
                while next < source.index.video.count {
                    try Task.checkCancellation()
                    let frame = try await frames.picture(at: next)
                    try await Self.waitForPresentation(Double(frame.pts) / nanos, clock: clock)
                    try Task.checkCancellation()
                    // A slow read or a busy main thread can leave us behind the audio.
                    // Keep the decoder's references, but never render a backlog at high speed.
                    let now = clock.currentTime().seconds
                    if next + 1 < source.index.video.count, Double(source.time(next + 1)) / nanos <= now {
                        next = max(next + 1, source.position(now))
                        continue
                    }
                    self?.display(frame, at: next)
                    next += 1
                }
                try await Self.waitForPresentation(duration, clock: clock)
                try Task.checkCancellation()
                self?.freeze(at: duration)
                self?.isPlaying = false
            } catch { if !Task.isCancelled { self?.fail(error) } }
        }
    }

    @concurrent private static func readAudio(_ source: HEVCSource, _ packet: HEVCIndex.Packet) async throws -> Data {
        try source.bytes(packet)
    }
}
