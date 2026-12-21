// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

enum StudioWave {
    enum Failure: LocalizedError {
        case format, length, missing, overflow, clipped
        var errorDescription: String? {
            switch self {
            case .format: "Choose a 16-, 24- or 32-bit WAV target for this mix."
            case .length: "The decoded WAV does not match the requested format or length."
            case .missing: "The selected source track or group no longer exists."
            case .overflow: "This mix exceeds the WAV size limit. Choose a shorter range."
            case .clipped: "The integer WAV would clip. Lower the level or choose 32-bit Float."
            }
        }
    }

    /// The WAV mask specifies ascending speaker bits. Reorder back/side
    /// speakers here only, preserving the project's 7.1 routing.
    static func write(_ project: NLEProject, sequence: NLESequence, ranges: [Range<Int64>],
                      target: AudioWaveTarget, to url: URL) async throws {
        let format = sequence.settings
        let n = format.channels, rate = format.sampleRate, bits = target.bits
        guard [16,24,32].contains(bits), (1...8).contains(n), !ranges.isEmpty else { throw Failure.format }
        guard AudioWaveTarget.targets(sequence).contains(where: {
            $0.track == target.track && $0.group == target.group && $0.direct == target.direct &&
            $0.isFXReturn == target.isFXReturn
        }) else { throw Failure.missing }
        let stride = bits/8*n
        var count: Int64 = 0
        for r in ranges {
            guard let a = NLETime.sampleIndex(atOrAfter: r.lowerBound, rate: rate),
                  let b = NLETime.sampleIndex(atOrAfter: r.upperBound, rate: rate),
                  b >= a, b-a <= (Int64(UInt32.max)-128)/Int64(stride)-count else { throw Failure.overflow }
            count += b-a
        }
        guard count > 0 else { throw Failure.length }
        let size = Int(count)*stride
        var head = Data()
        func string(_ s:String) { head.append(contentsOf:s.utf8) }
        func word(_ v:Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { head.append(contentsOf: $0) } }
        func dword(_ v:Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { head.append(contentsOf: $0) } }
        let surround = format.surround == true
        let extensible = n > 2
        let tag = bits == 32 ? 3 : 1
        let fact = bits == 32 ? 12 : 0
        string("RIFF"); dword(size + (size%2) + (extensible ? 60 : 36) + fact)
        string("WAVEfmt "); dword(extensible ? 40 : 16); word(extensible ? 0xFFFE : tag)
        word(n); dword(rate); dword(rate*stride); word(stride); word(bits)
        if extensible {
            word(22); word(bits); dword(surround ? (n == 8 ? 0x63F : 0x60F) : 0)
            dword(tag); word(0); word(16)
            head.append(contentsOf: [0x80,0,0,0xAA,0,0x38,0x9B,0x71])
        }
        if bits == 32 { string("fact"); dword(4); dword(Int(count)) }
        string("data"); dword(size)
        try head.write(to: url, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let order = surround && n == 8 ? [0,1,2,3,6,7,4,5] : Array(0..<n)
        let scale = Double(1 << (bits-1))
        for range in ranges {
            let mixer = try NLEAudioMixer(project: project, sequence: sequence, range: range, wave: target)
            while let pcm = try await mixer.nextSamples() {
                try Task.checkCancellation()
                var data = Data(capacity: pcm.count * (bits/8))
                for i in Swift.stride(from: 0, to: pcm.count, by: n) {
                    for channel in order {
                        let x = pcm[i+channel]
                        guard bits == 32 || abs(x) <= 1 else { throw Failure.clipped }
                        let raw = bits == 32 ? x.bitPattern : UInt32(bitPattern: Int32(min(scale-1, (Double(x)*scale).rounded())))
                        data.append(UInt8(truncatingIfNeeded: raw))
                        data.append(UInt8(truncatingIfNeeded: raw>>8))
                        if bits >= 24 { data.append(UInt8(truncatingIfNeeded: raw>>16)) }
                        if bits == 32 { data.append(UInt8(truncatingIfNeeded: raw>>24)) }
                    }
                }
                try handle.write(contentsOf: data)
            }
        }
        if size%2 != 0 { try handle.write(contentsOf: Data([0])) }
        try handle.synchronize()
        let file = try AVAudioFile(forReading: url)
        let desc = file.fileFormat.streamDescription.pointee
        guard desc.mChannelsPerFrame == n, desc.mSampleRate == Double(rate), desc.mBitsPerChannel == bits,
              ((desc.mFormatFlags & kAudioFormatFlagIsFloat) != 0) == (bits == 32), file.length == count else { throw Failure.length }
    }
}

extension NLESettings {
    var audioLayoutTag: AudioChannelLayoutTag {
        if surround == true {
            return channels == 6 ? kAudioChannelLayoutTag_MPEG_5_1_A : kAudioChannelLayoutTag_MPEG_7_1_C
        }
        return kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
    }
    var coreAudioLayout: Data? {
        guard channels > 2 else { return nil }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = audioLayoutTag
        return withUnsafeBytes(of: layout) { Data($0.prefix(12)) }
    }
}

extension AudioPeakMeter {
    @concurrent static func readFile(_ url: URL) async throws -> Double? {
        let asset = AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue])
        guard let track = try await asset.loadTracks(withMediaType:.audio).first else { throw StudioWave.Failure.format }
        let reader = try AVAssetReader(asset:asset)
        let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVLinearPCMBitDepthKey:32, AVLinearPCMIsFloatKey:true,
            AVLinearPCMIsNonInterleaved:false, AVLinearPCMIsBigEndianKey:false
        ])
        guard reader.canAdd(output) else { throw StudioWave.Failure.format }
        let provider = reader.outputProvider(for:output)
        try reader.start()
        defer { reader.cancelReading() }
        var meter = AudioPeakMeter()
        var read = false
        while let block = try await provider.next() {
            try Task.checkCancellation()
            try block.withUnsafeSampleBuffer { buffer in
                guard let raw = buffer.dataBuffer, let desc = buffer.formatDescription?.audioStreamBasicDescription,
                      desc.mFormatFlags & kAudioFormatFlagIsFloat != 0, desc.mBitsPerChannel == 32,
                      desc.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
                      desc.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
                      (1...8).contains(desc.mChannelsPerFrame), raw.dataLength <= 64*1024*1024 else { throw StudioWave.Failure.format }
                let n = Int(desc.mChannelsPerFrame)
                let bytes = raw.dataLength
                guard bytes % (4*n) == 0 else { throw StudioWave.Failure.format }
                if bytes == 0 { return }
                var samples = [Float](repeating:0,count:bytes/4)
                let status = samples.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(raw,atOffset:0,dataLength:bytes,destination:$0.baseAddress!)
                }
                guard status == noErr, samples.allSatisfy(\.isFinite) else { throw StudioWave.Failure.format }
                for i in stride(from:0,to:samples.count,by:n) {
                    var x = SIMD8<Double>.zero
                    for j in 0..<n { x[j] = Double(samples[i+j]) }
                    meter.add(x)
                }
                read = true
            }
        }
        guard reader.status == .completed, read else { throw StudioWave.Failure.length }
        for _ in 0..<12 { meter.add(.zero) }
        return meter.db
    }
}
