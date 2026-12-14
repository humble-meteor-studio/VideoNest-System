// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Synchronization

/// Presents decoded pictures and PCM samples as a seekable movie.
/// LocalMovie serializes range requests. Closing cancels the active child.
final class DecoderPlayback: MovieBytes {
    enum Failure: LocalizedError {
        case missing, unsupported, limit, io
        var errorDescription: String? {
            switch self {
            case .missing: "The built-in decoder is missing. Reinstall VideoNest System."
            case .unsupported: "The built-in decoder does not support this combination of tracks or timing. Try a constant-frame-rate copy with stereo audio."
            case .limit: "This file exceeds the built-in decoder’s size, duration or resolution limits."
            case .io: "VideoNest could not decode this file. Check that the file is complete."
            }
        }
    }

    private struct Slot {
        var start: Int
        var data: Data
    }
    // A closed cache marks a permanently closed movie, including its header.
    private struct Cache {
        var closed = false
        var entries = [Slot]()
        var audio = [Slot]()
        var audioBytes = 0

        mutating func saveAudio(_ slot: Slot, budget: Int) {
            guard slot.data.count <= budget else { return }
            while audioBytes + slot.data.count > budget || audio.count >= 64 {
                audioBytes -= audio.removeFirst().data.count
            }
            audioBytes += slot.data.count
            audio.append(slot)
        }
    }
    private let slots = Mutex(Cache())
    private let worker: DecoderWorker
    var route: ContainerRoute { worker.route }
    private let movie: AVIMovieLayout
    var length: Int64 { movie.length }

    private init(worker: DecoderWorker, movie: AVIMovieLayout) {
        self.worker = worker
        self.movie = movie
    }

    @concurrent static func open(_ source: URL, stamp: CacheStamp, route: ContainerRoute) async throws -> DecoderPlayback {
        let worker = DecoderWorker(source: source, stamp: stamp, route: route)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let probe = try worker.probe()
            try Task.checkCancellation()
            return DecoderPlayback(worker: worker, movie: try AVIMovieLayout(probe: probe))
        } onCancel: { worker.stop() }
    }

    func prepareSkip(to seconds: Double, forward: Bool, queue: DispatchQueue) {
        guard let block = movie.block(atSeconds: seconds) else { return }
        worker.prioritize(block.startFrame, forward: forward)
        queue.async { [weak self] in
            guard let self, worker.takePriority(block.startFrame), worker.sourceUnchanged else { return }
            // Start the target block before AVFoundation queues its byte requests.
            // A newer seek can interrupt this work just like a regular read.
            if (try? read(offset: block.offset, count: 1)) != nil {
                worker.didPrepare(block.startFrame)
            }
        }
    }

    func warmSkips(from seconds: Double, interval: Double, scheduled: ContinuousClock.Instant) {
        let next = movie.block(atSeconds: seconds + interval)
        let previous = movie.block(atSeconds: seconds - interval)
        worker.warm(next: next?.startFrame, previous: previous?.startFrame, scheduled: scheduled)
    }

    func stop() {
        slots.withLock { $0 = Cache(closed: true) }
        worker.stop()
    }

    // LocalMovie serializes range reads. Never hold the cache lock while waiting
    // for the process so a navigation or close can discard resident slots at once.
    func read(offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, (0...16_777_216).contains(count), Int64(count) <= length - offset else { throw Failure.io }
        guard slots.withLock({ !$0.closed }) else { throw CancellationError() }
        var result = Data(capacity: count)
        var at = offset
        if at < movie.header.count {
            let head = movie.header[Int(at)..<min(movie.header.count, Int(at) + count)]
            result.append(head)
            at += Int64(head.count)
        }
        while result.count < count {
            guard let block = movie.block(at: at) else { throw Failure.io }
            // AVFoundation reads several seconds of audio before it asks for
            // the first picture. Never decode or evict pictures for these reads.
            let offset = Int(at - block.offset)
            let audioOnly = offset >= block.videoBytes
            let start = audioOnly ? offset - block.videoBytes : offset
            let size = audioOnly ? block.length - block.videoBytes : block.videoBytes
            let n = min(count - result.count, size - start)
            if !audioOnly { try worker.checkPriority(block) }
            var buffer = Data()
            let hit = try slots.withLock { slots -> Bool in
                guard !slots.closed else { throw CancellationError() }
                if audioOnly {
                    guard let slot = slots.audio.first(where: { $0.start == block.startFrame }) else { return false }
                    result.append(slot.data[start..<(start+n)])
                    return true
                }
                if let i = slots.entries.firstIndex(where: { $0.start == block.startFrame }) {
                    let slot = slots.entries.remove(at: i)
                    slots.entries.append(slot)
                    result.append(slot.data[start..<(start+n)])
                    return true
                }
                if slots.entries.count == movie.slotCount {
                    buffer = slots.entries.removeFirst().data
                } else {
                    buffer = Data(capacity: movie.maximumVideoBytes)
                }
                return false
            }
            if !hit {
                try worker.decode(block, into: &buffer, audioOnly: audioOnly)
                guard buffer.count == size else { throw Failure.io }
                try slots.withLock { slots in
                    guard !slots.closed else { throw CancellationError() }
                    let slot = Slot(start: block.startFrame, data: buffer)
                    if audioOnly { slots.saveAudio(slot, budget: movie.audioBudget) }
                    else { slots.entries.append(slot) }
                    result.append(buffer[start..<(start+n)])
                }
            }
            at += Int64(n)
        }
        return result
    }
}
