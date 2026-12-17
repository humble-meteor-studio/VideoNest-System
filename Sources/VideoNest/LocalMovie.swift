// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Synchronization
import UniformTypeIdentifiers

protocol MovieBytes: Sendable {
    var length: Int64 { get }
    func read(offset: Int64, count: Int) throws -> Data
    func stop()
}
extension MovieBytes {
    func stop() {}
}

/// Each item has its own synthetic URL and serial I/O queue. No socket,
/// file-backed decoded movie, or global resource loader is required.
final class LocalMovie: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    let asset: AVURLAsset
    private let input: any MovieBytes
    var repairSummary: RepairSummary? { (input as? AVCRecovery)?.summary }
    var decoderRoute: ContainerRoute? { (input as? DecoderPlayback)?.route }
    var usesCompatibilityDecoder: Bool { decoderRoute != nil }
    private let type: UTType
    private let url: URL
    private let source: URL
    private let stamp: CacheStamp
    private let queue = DispatchQueue(label: "VideoNest.movie.ranges", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let stopped = Mutex(false)

    init(input: any MovieBytes, source: URL, stamp: CacheStamp, mp4: Bool = false) throws {
        self.input = input
        self.source = source
        self.stamp = stamp
        type = mp4 ? .mpeg4Movie : .quickTimeMovie
        guard let address = URL(string: "videonest-local://media/\(UUID().uuidString).\(mp4 ? "mp4" : "mov")"),
              input.length > 0 else { throw PlaybackError.unsupported }
        url = address
        asset = AVURLAsset(url: address, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    func prioritizeSkip(to seconds: Double, forward: Bool) {
        (input as? DecoderPlayback)?.prepareSkip(to: seconds, forward: forward, queue: queue)
    }

    func warmSkips(from seconds: Double, interval: Double) {
        guard usesCompatibilityDecoder else { return }
        let scheduled = ContinuousClock.now
        // Let the player finish its immediate audio and picture reads first.
        queue.asyncAfter(deadline: .now() + .milliseconds(90)) { [weak self] in
            guard let self, .now - scheduled < .milliseconds(500),
                  !stopped.withLock({ $0 }), CacheStamp(source) == stamp else { return }
            (input as? DecoderPlayback)?.warmSkips(from: seconds, interval: interval, scheduled: scheduled)
        }
    }

    func close() {
        stopped.withLock { $0 = true }
        input.stop()
    }

    deinit { close() }

    // Only the serial delegate queue touches the request. Yield after each
    // slice so that a seek can cancel the old read before the next decode.
    private final class Pending: @unchecked Sendable {
        let request: AVAssetResourceLoadingRequest
        let end: Int64
        init(_ request: AVAssetResourceLoadingRequest, end: Int64) {
            self.request = request
            self.end = end
        }
    }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard request.request.url == url else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = type.identifier
            info.contentLength = input.length
            info.isByteRangeAccessSupported = true
            // All ranges are served locally. Network-style read-ahead would
            // continually displace the very frames the player needs.
            info.isEntireLengthAvailableOnDemand = true
        }
        guard let data = request.dataRequest else {
            request.finishLoading()
            return true
        }
        let start = data.requestedOffset
        guard start >= 0, start <= input.length, data.requestedLength >= 0 else {
            request.finishLoading(with: URLError(.badURL))
            return true
        }
        let count = data.requestsAllDataToEndOfResource ? input.length - start :
            min(input.length - start, Int64(data.requestedLength))
        respond(Pending(request, end: start + count))
        return true
    }

    private func respond(_ pending: Pending) {
        let request = pending.request
        guard !request.isCancelled, !request.isFinished, let data = request.dataRequest else { return }
        do {
            guard !stopped.withLock({ $0 }) else { throw CancellationError() }
            let start = data.currentOffset
            guard start >= 0, start <= pending.end, CacheStamp(source) == stamp else { throw PlaybackError.unavailable }
            if start < pending.end {
                let count = Int(min(512 * 1024, pending.end - start))
                let slice = try input.read(offset: start, count: count)
                guard slice.count == count else { throw PlaybackError.unavailable }
                guard !request.isCancelled, !request.isFinished else { return }
                guard !stopped.withLock({ $0 }) else { throw CancellationError() }
                data.respond(with: slice)
                if start + Int64(count) < pending.end {
                    queue.async { self.respond(pending) }
                    return
                }
            }
            request.finishLoading()
        } catch is DecoderWorker.Superseded {
            // The player may still be cancelling an old byte range. Yield to
            // the new target, then service only requests that are still live.
            queue.asyncAfter(deadline: .now() + .milliseconds(10)) { self.respond(pending) }
        } catch {
            if !request.isCancelled { request.finishLoading(with: error) }
        }
    }
}
