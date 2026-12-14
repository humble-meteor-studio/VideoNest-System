// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Read only the selected local file. The index and player share a small in-memory cache.
actor SystemInspector {
    private static let shared = SystemInspector()
    private var recent: [(url: URL, stamp: CacheStamp, info: MediaInfo)] = []

    // File extensions describe the queue, not necessarily the bytes inside it.
    // Probe on the caller's background executor and let AVFoundation validate tracks.
    enum Header: Sendable {
        case transport, program, quickTime, mp4, other

        static func identify(_ data: [UInt8]) -> Self {
            if isProgramStream(data) { return .program }
            // A capture can start in the middle of a packet. Search at most
            // one packet and require five complete, consistently spaced packets.
            for stride in [188, 192] where data.count >= stride * 5 {
                let last = min(stride - 1, data.count - 4 * stride - 188)
                for start in 0...last where data[start] == 0x47 {
                    if (0..<5).allSatisfy({ i in
                        let pos = start + i * stride
                        return data[pos] == 0x47 && data[pos + 3] & 0x30 != 0
                    }) { return .transport }
                }
            }
            guard data.count >= 16, data[4..<8].elementsEqual("ftyp".utf8) else { return .other }
            let length = data.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length >= 16, length % 4 == 0 else { return .other }
            switch String(decoding: data[8..<12], as: UTF8.self) {
            case "qt  ": return .quickTime
            case "isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "M4V ", "avc1": return .mp4
            default: return .other
            }
        }

        // An MPEG program stream starts with a pack followed by a system
        // header or PES packet. Check clock marker bits and stuffing before
        // overriding a misleading extension. Bare video starts differently.
        private static func isProgramStream(_ data: [UInt8]) -> Bool {
            guard data.count >= 16, data.starts(with: [0, 0, 1, 0xba]) else { return false }
            let next: Int
            if data[4] & 0xf1 == 0x21 { // MPEG-1 pack
                guard data[6] & 1 == 1, data[8] & 1 == 1,
                      data[9] & 0x80 != 0, data[11] & 1 == 1 else { return false }
                next = 12
            } else { // MPEG-2 pack
                guard data[4] & 0xc4 == 0x44, data[6] & 4 == 4, data[8] & 4 == 4,
                      data[9] & 1 == 1, data[12] & 3 == 3, data[13] & 0xf8 == 0xf8 else { return false }
                next = 14 + Int(data[13] & 7)
                guard data.count >= next + 4, data[14..<next].allSatisfy({ $0 == 0xff }) else { return false }
            }
            return data[next...].starts(with: [0, 0, 1]) && data[next + 3] >= 0xbb
        }

        static func read(_ url: URL) throws -> Self {
            try probeFile(url).header
        }

        static func probeFile(_ url: URL) throws -> FileProbe {
            guard url.isFileURL, !url.path.utf8.contains(0),
                  url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else {
                throw URLError(.unsupportedURL)
            }
            let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            var bytes = [UInt8](repeating: 0, count: 6 * 192)
            let count = pread(fd, &bytes, bytes.count, 0)
            guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
            bytes.removeLast(bytes.count - count)
            return FileProbe(header: identify(bytes), size: st.st_size)
        }

        func override(for ext: String) -> String? {
            switch self {
            case .transport: return ["ts", "m2ts", "mts"].contains(ext) ? nil : "video/mp2t"
            case .program: return ["mpg", "mpeg", "vob"].contains(ext) ? nil : "video/mpeg"
            case .quickTime: return ["mov", "qt"].contains(ext) ? nil : "video/quicktime"
            case .mp4: return ["mp4", "m4v", "m4a", "mov", "3gp", "3g2"].contains(ext) ? nil : "video/mp4"
            case .other:
                if ext == "f4v" { return "video/mp4" }
                if ext == "mpegts" { return "video/mp2t" }
                return nil
            }
        }
    }

    static func localAsset(_ url: URL) throws -> AVURLAsset {
        try asset(url, header: Header.read(url))
    }

    struct FileProbe: Sendable {
        let header: Header
        let size: Int64

        // The default MPEG duration can lose several frames at the end.
        // Precise indexing may read the entire file. Bound this work and
        // never request it for thumbnails or duplicate searches.
        var preciseTiming: Bool {
            (header == .transport || header == .program) && size > 0 && size <= 64 * 1024 * 1024
        }

        // Archive scans can inspect thousands of files in succession.
        var preciseMetadata: Bool { preciseTiming && size <= 4 * 1024 * 1024 }
    }

    @concurrent static func playbackHeader(_ url: URL) async throws -> FileProbe {
        try Task.checkCancellation()
        return try Header.probeFile(url)
    }

    static func asset(_ url: URL, header: Header, precise: Bool = false) -> AVURLAsset {
        var options: [String: Any] = [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ]
        if precise { options[AVURLAssetPreferPreciseDurationAndTimingKey] = true }
        options[AVURLAssetOverrideMIMETypeKey] = header.override(for: url.pathExtension.lowercased())
        return AVURLAsset(url: url, options: options)
    }

    static func inspect(_ url: URL, refresh: Bool = false) async throws -> MediaInfo {
        try await shared.read(url, refresh: refresh)
    }

    private func read(_ url: URL, refresh: Bool) async throws -> MediaInfo {
        try Task.checkCancellation()
        guard let stamp = CacheStamp(url) else { throw CocoaError(.fileReadNoSuchFile) }
        if !refresh, let hit = recent.last(where: { $0.url == url && $0.stamp == stamp }) {
            return hit.info
        }
        let file = try Header.probeFile(url)
        let asset = Self.asset(url, header: file.header, precise: file.preciseMetadata)
        let info: MediaInfo
        do {
            info = try await Self.probe(asset, stamp: stamp)
        } catch {
            try Task.checkCancellation()
            guard file.preciseMetadata else { throw error }
            info = try await Self.probe(Self.asset(url, header: file.header), stamp: stamp)
        }
        try Task.checkCancellation()
        guard CacheStamp(url) == stamp else { throw CocoaError(.fileReadUnknown) }
        recent.removeAll { $0.url == url }
        if info.streams.count <= 64 {
            if recent.count == 32 { recent.removeFirst() }
            recent.append((url, stamp, info))
        }
        return info
    }

    static func probe(_ asset: AVURLAsset, stamp: CacheStamp) async throws -> MediaInfo {
        let tracks = try await asset.load(.tracks)
        var streams: [MediaInfo.Track] = []
        for (index, track) in tracks.enumerated() {
            try Task.checkCancellation()
            if let stream = await Self.describe(track, index: index) { streams.append(stream) }
        }
        guard !streams.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let seconds = try? await asset.load(.duration).seconds
        let duration = seconds.flatMap { $0.isFinite && $0 > 0 ? String($0) : nil }
        // AVFoundation does not reliably identify the container. Let the UI label the extension.
        return MediaInfo(streams: streams, format: .init(format_long_name: nil, duration: duration, size: String(stamp.size)))
    }

    private static func describe(_ track: AVAssetTrack, index: Int) async -> MediaInfo.Track? {
        let type: String
        switch track.mediaType {
        case .audio: type = "audio"
        case .video: type = "video"
        case .subtitle, .closedCaption, .text: type = "subtitle"
        default: return nil
        }
        let format = try? await track.load(.formatDescriptions).first
        let language = try? await track.load(.extendedLanguageTag, .languageCode)
        var tags: [String: String] = [:]
        tags["language"] = language?.0 ?? language?.1
        if let title = try? await track.load(.commonMetadata).first(where: { $0.commonKey == .commonKeyTitle }),
           let value = try? await title.load(.stringValue) {
            tags["title"] = String(value.prefix(512))
        }
        var width: Int?, height: Int?, rotation: Int?, frameRate: String?
        if track.mediaType == .video {
            if let format {
                let dimensions = CMVideoFormatDescriptionGetDimensions(format)
                if dimensions.width > 0, dimensions.height > 0 {
                    width = Int(dimensions.width)
                    height = Int(dimensions.height)
                }
            }
            if let transform = try? await track.load(.preferredTransform) {
                rotation = Int(exactly: (atan2(transform.b, transform.a) * 180 / .pi).rounded())
            }
            if let rate = try? await track.load(.nominalFrameRate), rate.isFinite, rate > 0 {
                frameRate = "\(rate)/1"
            }
        }
        var channels: Int?, sampleRate: String?, depth: String?
        if track.mediaType == .audio, let format, let audio = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
            channels = Int(audio.mChannelsPerFrame)
            sampleRate = Int(exactly: audio.mSampleRate.rounded()).map(String.init)
            if audio.mBitsPerChannel > 0 { depth = String(audio.mBitsPerChannel) }
        }
        func field(_ key: CFString) -> Any? {
            format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) }
        }
        if let bits = field(kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber { depth = bits.stringValue }
        var transfer = field(kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { transfer = "smpte2084" }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { transfer = "arib-std-b67" }
        return MediaInfo.Track(
            side_data_list: rotation.map { [.init(rotation: $0)] }, index: index, codec_type: type,
            codec_name: format.map(codec), codec_long_name: field(kCMFormatDescriptionExtension_FormatName) as? String,
            profile: nil, pix_fmt: nil, bits_per_raw_sample: depth, color_transfer: transfer,
            color_primaries: field(kCMFormatDescriptionExtension_ColorPrimaries) as? String,
            color_space: field(kCMFormatDescriptionExtension_YCbCrMatrix) as? String,
            width: width, height: height, avg_frame_rate: frameRate, r_frame_rate: nil,
            channels: channels, channel_layout: nil, sample_rate: sampleRate, tags: tags, disposition: nil
        )
    }

    // Preserve the codec names used by saved smart filters.
    private static func codec(_ format: CMFormatDescription) -> String {
        var value = CMFormatDescriptionGetMediaSubType(format).bigEndian
        let code = withUnsafeBytes(of: &value) { String(decoding: $0, as: UTF8.self) }
            .trimmingCharacters(in: .whitespaces).lowercased()
        switch code {
        case "avc1", "avc3": return "h264"
        case "hvc1", "hev1": return "hevc"
        case "av01": return "av1"
        case "vp09": return "vp9"
        case "mp4v": return "mpeg4"
        case "mp2v": return "mpeg2video"
        case "mp1v": return "mpeg1video"
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x": return "prores"
        case "aac", "aach", "aacp", "aacl", "aace", "mp4a": return "aac"
        case "ac-3": return "ac3"
        case "ec-3": return "eac3"
        case ".mp2": return "mp2"
        case ".mp3": return "mp3"
        case "tx3g": return "mov_text"
        case "wvtt": return "webvtt"
        default: return code
        }
    }

    static func thumbnail(_ url: URL) async throws -> CGImage {
        try Task.checkCancellation()
        let asset = try localAsset(url)
        let duration = (try? await asset.load(.duration))?.seconds ?? 0
        let time = duration.isFinite ? min(5, max(0, duration / 10)) : 0
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 192, height: 108)
        return try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }
}
