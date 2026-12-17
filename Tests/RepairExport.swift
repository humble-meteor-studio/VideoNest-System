// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Accelerate
import CryptoKit

/// Compare the exported movie as opened directly by AVFoundation with VideoNest's
/// in-memory presentation. Decode without a window or speakers, retaining no PCM.
@main @MainActor
enum RepairExportChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func main() async {
        let args = CommandLine.arguments
        let fixtures = args[1] == "--fixtures"
        let folder = URL(fileURLWithPath: args[2], isDirectory: true).standardizedFileURL
        do {
            if args[1] != "--verify" {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            for (index, path) in args.dropFirst(3).enumerated() {
                let source = URL(fileURLWithPath: path).standardizedFileURL
                let before = try digest(source)
                let summary = try await RepairExport.analyze(source)
                let dest = folder.appendingPathComponent(summary.suggestedFilename)
                if fixtures && index == 0 { try await safety(summary, folder) }
                if args[1] != "--verify" { try await RepairExport.save(summary, to: dest) }
                guard CacheStamp(source) == summary.stamp, try digest(source) == before else {
                    throw Failure("Source changed")
                }
                print("PASS export", index + 1, "original unchanged, frames",
                      summary.recoveredFrames, "of", summary.originalFrames, "audio repair", summary.audioTimingRepaired)
                try await compare(summary, dest, fixture: fixtures ? source.lastPathComponent : nil)
            }
        } catch {
            if let failure = error as? Failure { print("FAIL", failure) }
            else { print("FAIL", (error as NSError).domain, (error as NSError).code, error.localizedDescription) }
            exit(1)
        }
    }

    static func digest(_ url: URL) throws -> SHA256.Digest {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize()
    }

    /// Destructive edge cases run only on disposable generated fixtures.
    static func safety(_ summary: RepairSummary, _ folder: URL) async throws {
        let fm = FileManager.default
        let existing = folder.appendingPathComponent("existing.mp4")
        let bytes = Data("Do not overwrite".utf8)
        try bytes.write(to: existing, options: .withoutOverwriting)
        let link = folder.appendingPathComponent("link.mp4")
        try fm.createSymbolicLink(at: link, withDestinationURL: summary.source)
        let stale = folder.appendingPathComponent("stale.mp4")
        try fm.copyItem(at: summary.source, to: stale)
        let prior = try await RepairExport.analyze(stale)
        try bytes.write(to: stale, options: .atomic)
        let contested = folder.appendingPathComponent("contested.mp4")
        do {
            try await RepairExport.save(prior, to: contested)
            throw Failure("Accepted an obsolete repair summary")
        } catch RepairExport.Failure.changed {}
        // A competing file may appear between the preflight and final move.
        do {
            try await RepairExport.save(summary, to: contested) { fraction in
                if fraction > 0 && fraction < 1 { try? bytes.write(to: contested, options: .withoutOverwriting) }
            }
            throw Failure("Replaced a concurrent destination")
        } catch RepairExport.Failure.exists {}
        guard try Data(contentsOf: contested) == bytes else { throw Failure("Damaged a competing file") }
        let cancelled = folder.appendingPathComponent("cancelled.mp4")
        let entries = ["contested.mp4", "existing.mp4", "link.mp4", "stale.mp4"]
        for url in [summary.source, existing, link] {
            do {
                try await RepairExport.save(summary, to: url)
            } catch RepairExport.Failure.exists { continue }
            throw Failure("Overwriting a file was allowed")
        }
        let task = Task {
            try await RepairExport.save(summary, to: cancelled) { progress in
                if progress > 0 && progress < 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            try await task.value
            throw Failure("Export completed after cancellation")
        } catch is CancellationError {}
        guard try Data(contentsOf: existing) == bytes,
              try fm.destinationOfSymbolicLink(atPath: link.path) == summary.source.path,
              try fm.contentsOfDirectory(atPath: folder.path).sorted() == entries else {
            throw Failure("Modified destination or leftover temporary files")
        }
        print("PASS no overwrite, stale source, concurrent creation, symlink, cancellation and staging cleanup")
    }

    static func compare(_ summary: RepairSummary, _ dest: URL, fixture: String?) async throws {
        let original = AVURLAsset(url: summary.source)
        guard let movie = try await AVCRecovery.open(original, stamp: summary.stamp) else {
            throw Failure("Expected a recoverable source")
        }
        defer { movie.close() }
        let output = AVURLAsset(url: dest, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await output.load(.tracks)
        let originalTracks = try await original.load(.tracks)
        guard try await output.load(.isPlayable),
              tracks.map(\.mediaType) == originalTracks.map(\.mediaType),
              let video = tracks.first(where: { $0.mediaType == .video }),
              let reference = try await movie.asset.loadTracks(withMediaType: .video).first,
              let cursor = reference.makeSampleCursorAtFirstSampleInDecodeOrder()
        else { throw Failure("Missing track or unplayable copy") }
        if fixture == "tagged.mp4" {
            let metadata = try await output.load(.commonMetadata)
            guard tracks.count == 4, tracks.filter({ $0.mediaType == .audio }).count == 2,
                  let title = metadata.first(where: { $0.commonKey == .commonKeyTitle }),
                  try await title.load(.stringValue) == "Recovery fixture" else {
                throw Failure("Expected title, both audio tracks and subtitles")
            }
        }
        if fixture == "interrupted.mp4" {
            guard summary.originalFrames == 225, summary.skippedFrames == 25,
                  summary.audioTimingRepaired else { throw Failure("Incorrect damage summary") }
        }

        let reader = try AVAssetReader(asset: output)
        let provider = reader.outputProvider(for: AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]))
        try reader.start()
        var count = 0
        while let sample = try await provider.next() {
            if count > 0 && cursor.stepInPresentationOrder(byCount: 1) != 1 { throw Failure("Unexpected extra frame") }
            guard sample.withUnsafeSampleBuffer({ $0.imageBuffer != nil }),
                  abs(sample.presentationTimeStamp.seconds - cursor.presentationTimeStamp.seconds) < 0.00001
            else { throw Failure("Decode or timestamp mismatch at frame " + String(count)) }
            count += 1
        }
        guard reader.status == .completed, count == summary.recoveredFrames, cursor.stepInPresentationOrder(byCount: 1) == 0
        else { throw Failure("Incomplete video") }
        print("PASS video", count, "decoded with matching timestamps")
        let audio = try await movie.asset.loadTracks(withMediaType: .audio)
        for (reference, copy) in zip(audio, tracks.filter({ $0.mediaType == .audio })) {
            try await compareAudio(movie.asset, reference, output, copy)
        }
    }

    /// The AAC decoder can dither silence differently even on the same input.
    /// Compare PCM at matching timestamps with a small noise tolerance rather
    /// than hashing PCM. Only a single pair of decoded buffers is held.
    static func compareAudio(_ source: AVAsset, _ a: AVAssetTrack, _ dest: AVAsset, _ b: AVAssetTrack) async throws {
        // Avoid introducing differences at the tail through 44.1↔48 kHz
        // resampling. Request double the core rate for implicit HE-AAC.
        guard let format = try await a.load(.formatDescriptions).first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              let rate = Int32(exactly: basic.mSampleRate), (8000...192000).contains(rate)
        else { throw Failure("Unknown audio clock") }
        let clock = rate < 32000 ? rate * 2 : rate
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 2, AVSampleRateKey: clock
        ]
        let reader = try AVAssetReader(asset: source), copy = try AVAssetReader(asset: dest)
        let left = reader.outputProvider(for: AVAssetReaderAudioMixOutput(audioTracks: [a], audioSettings: settings))
        let right = copy.outputProvider(for: AVAssetReaderAudioMixOutput(audioTracks: [b], audioSettings: settings))
        try reader.start()
        try copy.start()
        var samples = 0, peakError: Float = 0
        var l = [Float](), r = [Float]()
        var li = 0, ri = 0, lt: Int64 = 0, rt: Int64 = 0
        // AVFoundation can group the identical samples differently for a
        // resource loader and a file. Match by sample position, not buffer.
        while true {
            if li == l.count {
                guard let x = try await left.next() else { break }
                l = try x.withUnsafeSampleBuffer { try pcm($0) }
                lt = x.presentationTimeStamp.convertScale(clock, method: .default).value
                li = 0
            }
            if ri == r.count {
                guard let y = try await right.next() else { throw Failure("Short audio track at sample " + String(samples)) }
                r = try y.withUnsafeSampleBuffer { try pcm($0) }
                rt = y.presentationTimeStamp.convertScale(clock, method: .default).value
                ri = 0
            }
            guard lt + Int64(li / 2) == rt + Int64(ri / 2) else {
                throw Failure("Audio timeline mismatch at sample " + String(samples))
            }
            let size = min(l.count - li, r.count - ri)
            var sum: Float = 0
            l.withUnsafeBufferPointer { a in
                r.withUnsafeBufferPointer { b in
                    vDSP_distancesq(a.baseAddress! + li, 1, b.baseAddress! + ri, 1, &sum, vDSP_Length(size))
                }
            }
            let error = sqrt(sum / Float(size))
            guard error.isFinite else { throw Failure("Invalid PCM") }
            peakError = max(peakError, error)
            samples += size / 2
            li += size
            ri += size
        }
        guard ri == r.count, try await right.next() == nil,
              reader.status == .completed, copy.status == .completed, samples > 0 else {
            throw Failure("Incomplete audio")
        }
        print("PCM comparison", clock, "Hz", samples, "samples per channel, max buffer RMS error", peakError)
        guard peakError < 0.0001 else { throw Failure("Audio waveform mismatch") }
        print("PASS matching audio timeline and waveform")
    }

    static func pcm(_ buffer: CMSampleBuffer) throws -> [Float] {
        guard let block = buffer.dataBuffer, block.dataLength == buffer.numSamples * 8, block.dataLength > 0 else {
            throw Failure("No PCM data")
        }
        var pcm = [Float](repeating: 0, count: buffer.numSamples * 2)
        let status = pcm.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: block.dataLength, destination: $0.baseAddress!)
        }
        guard status == noErr else { throw Failure("Could not read PCM") }
        return pcm
    }
}
