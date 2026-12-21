// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

extension NLECameraAngle {
    var key: UUID { lane ?? id }
    var rate: Int64 { 1_000_000 + (correction ?? 0) }
    var supported: Bool {
        let bound = 86_400 * NLETime.scale
        return (-bound...bound).contains(offset) && (-10_000...10_000).contains(correction ?? 0)
    }
    // Compute all clip edges from the original recording, never cumulatively from
    // preceding cuts. Keep the two clocks accurate to one project tick.
    func aligned(_ source: Int64) -> Int64 {
        Int64(clamping: (Int128(source) * Int128(rate) + 500_000) / 1_000_000 + Int128(offset))
    }
    func local(_ instant: Int64) -> Int64 {
        guard instant >= offset else { return -1 }
        return Int64(clamping: ((Int128(instant) - Int128(offset)) * 1_000_000 + Int128(rate/2)) / Int128(rate))
    }
    func matches(_ clip: NLEClip) -> Bool {
        abs(Int128(aligned(clip.sourceOut)) - Int128(aligned(clip.sourceIn)) - Int128(clip.duration)) <= (correction == nil ? 0 : 3)
    }
    static func valid(_ angles: [Self], lengths: [UUID:Int64]) -> Bool {
        let roots = angles.filter { $0.lane == nil }
        guard angles.count <= 64, (2...4).contains(roots.count),
              let first = angles.first, first.offset == 0, first.correction == nil, first.lane == nil,
              Set(angles.map(\.id)).count == angles.count, angles.allSatisfy(\.supported) else { return false }
        let targets = Set(roots.dropFirst().map(\.id))
        guard angles.allSatisfy({ $0.lane.map(targets.contains) ?? true }) else { return false }
        for group in Dictionary(grouping: angles, by: \.key).values where group.count > 1 {
            var limit = Int64.min
            for take in group.sorted(by: { $0.offset < $1.offset }) {
                guard let length = lengths[take.id], take.offset >= limit else { return false }
                limit = take.aligned(length)
            }
        }
        return true
    }
}

enum CameraSync79 {
    struct Stamp: Equatable, Sendable {
        let start: Int64
        let frame: Int64
        let dropFrame: Bool

        func difference(from reference: Self) -> Int64? {
            guard frame == reference.frame, dropFrame == reference.dropFrame else { return nil }
            let nominal = Int64((Double(NLETime.scale) / Double(frame)).rounded())
            guard (1...240).contains(nominal) else { return nil }
            let dropped = dropFrame ? (nominal / 30) * 2 * 1_296 : 0
            let day = (nominal * 86_400 - dropped) * frame
            var delta = start - reference.start
            if delta < -day/2 { delta += day }
            if delta > day/2 { delta -= day }
            return delta
        }
    }

    /// QuickTime tmcd/tc64 stores the frame counter, not a decimal HHMMSSFF.
    @concurrent static func stamp(_ source: NLESource) async throws -> Stamp? {
        let asset = NLEImport.restrictedAsset(source.url)
        guard let track = try await asset.loadTracks(withMediaType: .timecode).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { reader.cancelReading() }
        // A QuickTime edit list can begin with an empty edit-boundary buffer.
        while let buffer = try await provider.next() {
            try Task.checkCancellation()
            guard buffer.sampleCount > 0 else { continue }
            return buffer.withUnsafeSampleBuffer { sample -> Stamp? in
                guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
                let kind = CMFormatDescriptionGetMediaSubType(format)
                let count = kind == kCMTimeCodeFormatType_TimeCode32 ? 4 : kind == kCMTimeCodeFormatType_TimeCode64 ? 8 : 0
                guard count > 0, block.dataLength >= count else { return nil }
                var bytes = [UInt8](repeating: 0, count: count)
                guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: &bytes) == noErr else { return nil }
                let frames = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                let scale = CMTimeScale(NLETime.scale)
                let duration = CMTimeCodeFormatDescriptionGetFrameDuration(format).convertScale(scale, method: .default)
                let start = sample.presentationTimeStamp.convertScale(scale, method: .default)
                guard duration.isNumeric, start.isNumeric, (NLETime.scale/240...NLETime.scale).contains(duration.value),
                      (0...NLETime.scale*86_400).contains(start.value), frames < 240 * 86_400 else { return nil }
                let flags = CMTimeCodeFormatDescriptionGetTimeCodeFlags(format)
                return Stamp(start: Int64(frames)*duration.value - start.value, frame: duration.value,
                             dropFrame: flags & 1 == 1)
            }
        }
        return nil
    }

    /// Refine around a rough offset or timecode, including a restart late in a
    /// long shoot. Only trust drift when three independent matches are linear.
    static func refined(_ angle: NLECameraAngle, reference: NLESource, source: NLESource) async throws -> NLECameraAngle? {
        let a = max(angle.offset,0), b = max(-angle.offset,0)
        let duration = min(reference.duration-a, source.duration-b)
        guard duration > 0 else { return nil }
        let x = NLEClip(sourceID: reference.id, start: 0, sourceIn: a, sourceOut: a+duration)
        let y = NLEClip(sourceID: source.id, start: 0, sourceIn: b, sourceOut: b+duration)
        guard let estimate = try await SequenceSyncSignal.estimate(reference: x, original: reference, external: y, recording: source)
        else { return nil }
        return fit(angle, estimate: estimate, duration: duration, sourceStart: b)
    }

    static func fit(_ angle: NLECameraAngle, estimate: SequenceSyncSignal.Estimate, duration: Int64, sourceStart: Int64) -> NLECameraAngle? {
        var result = angle
        result.offset += estimate.offset
        if !estimate.offsets.isEmpty {
            let values = estimate.offsets.compactMap { $0 }
            let width = Int64(SequenceSyncSignal.seconds)*NLETime.scale
            let span = duration - width
            let tolerance = NLETime.scale/100
            guard values.count == 3, span > 0,
                  abs((values[0]+values[2])/2-values[1]) <= tolerance else { return nil }
            let delta = values[2]-values[0]
            if abs(delta) >= tolerance {
                let ppm = Int64((Double(delta)*1_000_000/Double(span)).rounded())
                guard abs(ppm) <= 10_000 else { return nil }
                result.correction = ppm
                result.offset -= Int64(Int128(sourceStart+width/2)*Int128(ppm)/1_000_000)
            } else { result.correction = nil }
        }
        return result.supported ? result : nil
    }
}
