// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Read container presentation times only on explicit import into Edit.
/// Decode order is not display order, notably with B frames. Keep the edit
/// list mapping from the track segments rather than dividing by FPS.
enum NLEImport {
    enum Failure: LocalizedError {
        case invalidMedia, changed, capacity, proxy
        var errorDescription: String? {
            switch self {
            case .invalidMedia: "No usable video, still image or audio track was found."
            case .proxy: "Choose an unchanged proxy with matching duration and picture timestamps."
            case .changed: "The source changed while it was being imported."
            case .capacity: "This source exceeds the current Edit frame index limit."
            }
        }
    }

    @concurrent static func scan(_ url: URL, id: UUID = UUID()) async throws -> NLESource {
        guard url.isFileURL, let before = identity(url) else { throw Failure.invalidMedia }
        try Task.checkCancellation()
        func checked(_ duration: Int64, _ times: [Int64], still: Bool = false, audio: Bool = false) throws -> NLESource {
            let hash = try NLEMedia.fingerprint(url)
            guard identity(url) == before else { throw Failure.changed }
            return NLESource(id: id, url: url, duration: duration, presentationTimes: times,
                             fingerprint: hash, isStill: still ? true : nil, audioOnly: audio ? true : nil)
        }
        // Inspect the bytes, not the extension. A still has one indefinitely
        // reusable picture and a bounded edit range, not a 24-hour frame index.
        if let source = imageSource(url) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                  let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
                  width > 0, height > 0, width <= 64_000_000 / height,
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw Failure.invalidMedia }
            return try checked(86_400 * NLETime.scale, [0], still: true)
        }
        let asset = restrictedAsset(url)
        let scale = CMTimeScale(NLETime.scale)
        let duration = try await asset.load(.duration).convertScale(scale, method: .roundHalfAwayFromZero)
        guard duration.isNumeric, duration.value > 0 else { throw Failure.invalidMedia }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw Failure.invalidMedia }
            return try checked(duration.value, [], audio: true)
        }
        var pts: [Int64] = []
        try await readFrames(track, duration: duration) { mapped in
            guard pts.count < 4_000_000 else { throw Failure.capacity }
            pts.append(mapped.convertScale(scale, method: .roundHalfAwayFromZero).value)
        }
        guard !pts.isEmpty else { throw Failure.invalidMedia }
        pts.sort()
        guard zip(pts, pts.dropFirst()).allSatisfy({ $0 < $1 }) else { throw Failure.invalidMedia }
        return try checked(duration.value, pts)
    }

    /// Share the edit-list-aware PTS walk with Review. Only the interval
    /// inspector retains the source time base, not the normal playback path.
    static func readFrames(_ track: AVAssetTrack, duration: CMTime, append: (CMTime) throws -> Void) async throws {
        let segments = try await track.load(.segments)
        for segment in segments where !segment.isEmpty {
            let map = segment.timeMapping
            guard map.source.isValid, map.target.isValid,
                  let cursor = track.makeSampleCursor(presentationTimeStamp: map.source.start)
            else { throw Failure.invalidMedia }
            repeat {
                try Task.checkCancellation()
                let position = cursor.presentationTimeStamp
                guard position.isNumeric else { throw Failure.invalidMedia }
                if position >= map.source.end { break }
                let mapped = CMTimeMapTimeFromRangeToRange(max(position, map.source.start),
                                                        fromRange: map.source, toRange: map.target)
                let t = mapped.convertScale(CMTimeScale(NLETime.scale), method: .roundHalfAwayFromZero)
                guard t.isNumeric else { throw Failure.invalidMedia }
                if t.value >= 0, t.value < duration.value {
                    try append(mapped)
                }
            } while cursor.stepInPresentationOrder(byCount: 1) == 1
        }
    }

    static func restrictedAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
    }

    static func imageSource(_ url: URL) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
              CGImageSourceGetCount(source) > 0 else { return nil }
        return source
    }

    struct ColorInfo {
        var hdr = false, highDepth = false, alpha = false
        var nativeYUV = false
        var rec709 = false

        init(_ descriptions: [CMFormatDescription]) {
            rec709 = !descriptions.isEmpty
            for description in descriptions {
                func field(_ key: CFString) -> Any? {
                    CMFormatDescriptionGetExtension(description, extensionKey: key)
                }
                let transfer = field(kCMFormatDescriptionExtension_TransferFunction) as? String
                let primaries = field(kCMFormatDescriptionExtension_ColorPrimaries) as? String
                if transfer != kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String ||
                    primaries != kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String { rec709 = false }
                if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String ||
                    transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { hdr = true }
                if (field(kCMFormatDescriptionExtension_BitsPerComponent) as? Int ?? 0) > 8 { highDepth = true }
                if field(kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool == true { alpha = true }
                let codec = CMFormatDescriptionGetMediaSubType(description)
                if codec == kCMVideoCodecType_H264 || codec == kCMVideoCodecType_HEVC { nativeYUV = true }
                if [kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ,
                    kCMVideoCodecType_AppleProRes422LT, kCMVideoCodecType_AppleProRes422Proxy,
                    kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ].contains(codec) {
                    highDepth = true
                }
            }
        }
    }

    @concurrent static func warning(_ source: NLESource) async -> String? {
        await sourceInfo(source).warning
    }

    /// Keep orientation local to Studio and reuse the asset opened for its colour warning.
    @concurrent static func sourceInfo(_ source: NLESource) async -> (warning: String?, portrait: Bool) {
        guard source.audioOnly != true else { return (nil, false) }
        let hdrMessage = "HDR source. Choose Rec.2100 HLG for HDR delivery. Preview and stills use 8-bit SDR."
        let depthMessage = "Preview and H.264 are 8-bit SDR. Use ProRes or a 10-bit HEVC sequence for higher precision."
        if source.isStill == true, let source = imageSource(source.url),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            let orientation = properties?[kCGImagePropertyOrientation as String] as? Int ?? 1
            let portrait = (5...8).contains(orientation) ? image.width > image.height : image.height > image.width
            let hdr = image.colorSpace?.isHDR() == true || image.contentHeadroom > 1
            return (hdr ? hdrMessage : image.bitsPerComponent > 8 ? depthMessage : nil, portrait)
        }
        guard let track = try? await restrictedAsset(source.url).loadTracks(withMediaType: .video).first,
              let descriptions = try? await track.load(.formatDescriptions) else { return (nil, false) }
        let info = ColorInfo(descriptions)
        let warning = info.hdr ? hdrMessage : info.highDepth ? depthMessage : nil
        guard let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return (warning, false) }
        let picture = CGRect(origin: .zero, size: size).applying(transform)
        return (warning, picture.width > 0 && picture.height.isFinite && picture.height > picture.width)
    }

    @concurrent static func warning(for project: NLEProject, sequenceID: UUID) async -> String? {
        guard let sequence = project.sequences.first(where: { $0.id == sequenceID }) else { return nil }
        let ids = Set(sequence.tracks.filter { $0.kind == .video && $0.hidden != true }
            .flatMap(\.clips).map(\.sourceID))
        var warnings = Set<String>()
        for source in project.sources where ids.contains(source.id) {
            if Task.isCancelled { return nil }
            if let message = await warning(source) { warnings.insert(message) }
        }
        return warnings.isEmpty ? nil : warnings.sorted().joined(separator: " ")
    }

    @concurrent static func proxy(for source: NLESource) async throws -> NLESource {
        guard source.isStill != true, source.audioOnly != true,
              let variant = source.variants.last(where: { $0.kind == .proxy }),
              variant.valid(for: source), variant.duration == source.duration,
              variant.segments == [.init(originalStart: 0, originalEnd: source.duration, copyStart: 0)]
        else { throw Failure.proxy }
        let preview = try await scan(variant.url, id: source.id)
        guard preview.isStill != true, preview.audioOnly != true, preview.fingerprint == variant.fingerprint,
              preview.duration == source.duration, preview.presentationTimes == source.presentationTimes
        else { throw Failure.proxy }
        return preview
    }

    static func identity(_ url: URL) -> [Int64]? {
        var entry = stat()
        guard lstat(url.path, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG else { return nil }
        return [Int64(entry.st_dev), Int64(bitPattern: entry.st_ino), entry.st_size,
                Int64(entry.st_ctimespec.tv_sec), Int64(entry.st_ctimespec.tv_nsec)]
    }
}

/// Content identity survives renamed files and detached/remounted volumes.
/// A URL, size or timestamp alone never authorizes a replacement.
enum NLEMedia {
    static func fingerprint(_ url: URL) throws -> String {
        guard url.isFileURL, let stamp = NLEImport.identity(url) else { throw NLEImport.Failure.invalidMedia }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw NLEImport.Failure.invalidMedia }
        defer { close(fd) }
        var statBuffer = stat()
        guard fstat(fd, &statBuffer) == 0, statBuffer.st_mode & S_IFMT == S_IFREG,
              Int64(statBuffer.st_dev) == stamp[0], Int64(bitPattern: statBuffer.st_ino) == stamp[1]
        else { throw NLEImport.Failure.changed }
        var hasher = SHA256()
        var block = [UInt8](repeating: 0, count: 1 << 20)
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = block.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw NLEImport.Failure.invalidMedia }
            total += Int64(count)
            guard total <= stamp[2] else { throw NLEImport.Failure.changed }
            block.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
        }
        guard total == stamp[2], NLEImport.identity(url) == stamp else { throw NLEImport.Failure.changed }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @concurrent static func verify(_ source: NLESource) async throws {
        guard let expected = source.fingerprint, try fingerprint(source.url) == expected
        else { throw NLEImport.Failure.changed }
    }

    @concurrent static func relink(_ source: NLESource, to url: URL) async throws -> NLESource {
        var copy = source
        copy.url = url
        copy.portablePath = nil
        try await verify(copy)
        return copy
    }
}

/// Resolve exact originals within an explicitly chosen folder. A duplicate
/// basename in a different subfolder is never sufficient evidence of identity.
enum NLEFolderRelink {
    struct Result: Sendable {
        var replacements: [UUID: NLESource] = [:]
        var ambiguous = 0
        var inaccessible = 0
    }

    @concurrent static func scan(_ sources: [NLESource], under folder: URL) async throws -> Result {
        try Task.checkCancellation()
        // URL.resolvingSymlinksInPath can switch between /tmp and /private/tmp.
        // Compare physical POSIX paths instead of Foundation display paths.
        func physical(_ url: URL) -> String? {
            guard let pointer = realpath(url.path, nil) else { return nil }
            defer { free(pointer) }
            return String(validatingCString: pointer)
        }
        guard folder.isFileURL, let path = physical(folder) else { throw NLEImport.Failure.invalidMedia }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        guard root.isFileURL, try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        else { throw NLEImport.Failure.invalidMedia }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey]
        var remaining = [root]
        var result = Result()
        var candidates: [String: [URL]] = [:]
        let wanted = Set(sources.compactMap(\.fingerprint))
        let names = Set(sources.map { $0.url.lastPathComponent.lowercased() })
        // Avoid opening unrelated files. Renames can still be resolved individually.
        while let directory = remaining.popLast() {
            try Task.checkCancellation()
            guard physical(directory) == directory.path,
                  let entries = try? FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else {
                result.inaccessible += 1
                continue
            }
            for url in entries {
                try Task.checkCancellation()
                guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
                if info.isDirectory == true {
                    if info.isPackage != true { remaining.append(url) }
                    continue
                }
                guard info.isRegularFile == true, names.contains(url.lastPathComponent.lowercased()) else { continue }
                guard let digest = try? NLEMedia.fingerprint(url) else { result.inaccessible += 1; continue }
                if wanted.contains(digest) { candidates[digest, default: []].append(url) }
            }
        }
        for source in sources {
            try Task.checkCancellation()
            guard let digest = source.fingerprint else { continue }
            let paths = candidates[digest, default: []].filter {
                $0.lastPathComponent.lowercased() == source.url.lastPathComponent.lowercased()
            }
            if paths.count > 1 { result.ambiguous += 1 }
            guard paths.count == 1, let url = paths.first,
                  physical(url) == url.path else { continue }
            result.replacements[source.id] = try await NLEMedia.relink(source, to: url)
        }
        try Task.checkCancellation()
        return result
    }
}
