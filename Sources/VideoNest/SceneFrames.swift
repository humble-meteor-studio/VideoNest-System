// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// Zero-based presentation order. The inspector's inclusive Out is converted
/// to the next picture boundary, including the final frame at the end of media.
struct SceneFrames: Sendable {
    let times: [CMTime]
    let end: CMTime

    @concurrent static func read(_ url: URL) async throws -> Self {
        guard let stamp = NLEImport.identity(url) else { throw NLEImport.Failure.changed }
        let asset = NLEImport.restrictedAsset(url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NLEImport.Failure.invalidMedia
        }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero else { throw NLEImport.Failure.invalidMedia }
        var times = [CMTime]()
        try await NLEImport.readFrames(track, duration: duration.convertScale(CMTimeScale(NLETime.scale), method: .roundHalfAwayFromZero)) {
            guard times.count < 4_000_000 else { throw NLEImport.Failure.capacity }
            times.append($0)
        }
        times.sort()
        guard !times.isEmpty, zip(times, times.dropFirst()).allSatisfy({ $0 < $1 }),
              NLEImport.identity(url) == stamp else { throw NLEImport.Failure.changed }
        return SceneFrames(times: times, end: duration)
    }

    func range(first: Int, last: Int, id: UUID = UUID()) throws -> ReviewRange {
        guard times.indices.contains(first), times.indices.contains(last), first <= last else {
            throw SceneCollection.Failure.range
        }
        let a = times[first], b = last + 1 < times.count ? times[last + 1] : end
        let range = ReviewRange(id: id, first: first, last: last,
                                start: a.value, startScale: a.timescale, end: b.value, endScale: b.timescale)
        guard range.valid else { throw SceneCollection.Failure.range }
        return range
    }

    func index(at seconds: Double, before: Bool = false) -> Int {
        var lo = 0, hi = times.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let time = times[mid].seconds
            if time < seconds || (!before && time == seconds) { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }
}

extension ReviewRange {
    var inTime: CMTime { .init(value: start, timescale: startScale) }
    var outTime: CMTime { .init(value: end, timescale: endScale) }
    var exactTicks: Decimal {
        let scale = Decimal(NLETime.scale)
        return Decimal(end) * scale / Decimal(endScale) - Decimal(start) * scale / Decimal(startScale)
    }
}
