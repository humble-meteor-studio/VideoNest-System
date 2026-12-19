// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Prototype value model. Codable is for round-trip tests, not a document format.
enum NLETime {
    static let scale: Int64 = 35_280_000

    // Sample n is presented at n / rate. A half-open interval [a,b) uses
    // [ceil(a * rate / scale), ceil(b * rate / scale)) so joins share no sample.
    static func sampleIndex(atOrAfter time: Int64, rate: Int) -> Int64? {
        guard time >= 0, rate > 0 else { return nil }
        let value = Int128(time) * Int128(rate) + Int128(scale - 1)
        return Int64(exactly: value / Int128(scale))
    }

    static func sampleTime(at index: Int64, rate: Int) -> Int64? {
        guard index >= 0, rate > 0, scale % Int64(rate) == 0 else { return nil }
        return Int64(exactly: Int128(index) * Int128(scale / Int64(rate)))
    }
}

struct NLEBackground: Codable, Equatable, Sendable {
    var red = 0.0, green = 0.0, blue = 0.0
    var blur = false
}

struct NLETransform: Codable, Equatable, Sendable {
    var rotation = 0.0
    var flipX = false, flipY = false
    var left = 0.0, right = 0.0, top = 0.0, bottom = 0.0
    var fill = false
    var widthScale = 1.0, heightScale = 1.0
    var panel: String?

    var valid: Bool {
        [left, right, top, bottom].allSatisfy { (0...1).contains($0) } &&
        left + right < 1 && top + bottom < 1 &&
        [widthScale, heightScale].allSatisfy { $0.isFinite && $0 > 0 && $0 <= 100 } &&
        rotation.isFinite && (panel == nil || panel == "left" || panel == "right")
    }
}

struct NLESettings: Codable, Equatable, Sendable {
    // Preserve rational broadcast rates throughout import, the timeline and
    // delivery. Each frame occupies an integer number of NLETime ticks.
    static let rates: [(Int, Int)] = [
        (24_000, 1_001), (24, 1), (25, 1), (30_000, 1_001), (30, 1), (48, 1),
        (50, 1), (60_000, 1_001), (60, 1), (100, 1), (120_000, 1_001), (120, 1)
    ]

    static func matchedRate(_ fps: Double) -> (Int, Int)? {
        guard fps.isFinite, fps > 0 else { return nil }
        func distance(_ pair: (Int, Int)) -> Double {
            abs(fps - Double(pair.0) / Double(pair.1))
        }
        guard let nearest = rates.min(by: { distance($0) < distance($1) }),
              distance(nearest) < 0.015 else { return nil }
        return nearest
    }

    var width = 1920
    var height = 1080
    var fpsNumerator = 25
    var fpsDenominator = 1
    var colorSpace = "Rec.709"
    var bitDepth = 8
    var sampleRate = 48_000
    var channels = 2
    var background: NLEBackground?

    /// Rounded for display only. The project and export profile retain the exact rate.
    var frameRateLabel: String {
        guard fpsDenominator > 0 else { return "—" }
        let fps = Double(fpsNumerator) / Double(fpsDenominator)
        let number = fps.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(0...3)))
        return "\(number) fps"
    }

    var frameDuration: Int64? {
        guard fpsNumerator > 0, fpsDenominator > 0 else { return nil }
        let ticks = Int128(NLETime.scale) * Int128(fpsDenominator)
        guard ticks % Int128(fpsNumerator) == 0 else { return nil }
        return Int64(exactly: ticks / Int128(fpsNumerator))
    }
}

struct NLESource: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var url: URL
    var duration: Int64
    var presentationTimes: [Int64] = []
    var fingerprint: String? = nil
    var recoveredFrom: String? = nil
    var isStill: Bool? = nil
    var audioOnly: Bool? = nil
    var variants: [NLEVariant] = []
    var portablePath: [String]? = nil

    // Last presented picture at or before the requested source time.
    // Audio-only sources and time before the first picture have no picture.
    func presentationTime(at time: Int64) -> Int64? {
        guard time >= 0, time < duration else { return nil }
        var lo = 0, hi = presentationTimes.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if presentationTimes[mid] <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : presentationTimes[lo - 1]
    }
}

/// Optional per-sequence master bus. Nil keeps the original unprocessed PCM path.
struct NLEMastering: Codable, Equatable, Sendable {
    var bypass = false
    var lowCut = false
    var bassDB = 0.0, presenceDB = 0.0, airDB = 0.0
    var compressor = false
    var thresholdDB = -18.0, ratio = 3.0
    var attackMS = 10.0, releaseMS = 150.0
    var trimDB = 0.0
    var limiter = false
    var ceilingDB = -1.0

    var valid: Bool {
        [bassDB, presenceDB, airDB].allSatisfy { (-12...12).contains($0) } &&
        (-48...0).contains(thresholdDB) && (1...12).contains(ratio) &&
        (1...100).contains(attackMS) && (20...500).contains(releaseMS) &&
        (-24...24).contains(trimDB) && (-12...0).contains(ceilingDB)
    }
}

struct NLEAudioSettings: Codable, Equatable, Sendable {
    enum Role: String, Codable, CaseIterable, Sendable { case normal, music, voice }
    var role = Role.normal
    var pan = 0.0
    var fadeIn: Int64 = 0, fadeOut: Int64 = 0, offset: Int64 = 0
    var autoLevel = false
    var lowDB = 0.0, highDB = 0.0
    var noiseReduction = false, duck = false
    var duckDB = -12.0, noiseFloorDB = -44.0, targetDB = -18.0

    var valid: Bool {
        let day = NLETime.scale * 86400
        return (-1...1).contains(pan) && (0...day).contains(fadeIn) && (0...day).contains(fadeOut)
            && (-day...day).contains(offset) && (-12...12).contains(lowDB) && (-12...12).contains(highDB)
            && (-36...0).contains(duckDB) && (-80 ... -20).contains(noiseFloorDB)
            && (-36 ... -6).contains(targetDB)
    }
}

/// Original half-open selection from Review. Source identity is the clip's
/// sourceID and the verified NLESource fingerprint, never an embedded path.
/// Subsequent edits change the clip, not this record of the original decision.
struct ReviewRange: Codable, Equatable, Sendable {
    let id: UUID
    let first: Int
    let last: Int
    let start: Int64
    let startScale: Int32
    let end: Int64
    let endScale: Int32

    var valid: Bool {
        guard first >= 0, last >= first, last < 4_000_000, start >= 0, startScale > 0, endScale > 0 else { return false }
        let limit = Int128(endScale) * 100_000_000
        return Int128(end) < limit && Int128(start) * Int128(endScale) < Int128(end) * Int128(startScale)
    }
}

/// Piecewise-linear playback rate integrated in sequence time. The area is
/// normalized to one so that changing the shape never moves the source edges.
/// Original VNEDIT ramps remain numeric. A bend requires all four parameters;
/// old readers reject that value rather than silently changing the picture.
enum NLESpeedCurve: Equatable, Sendable, Codable, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    struct Bend: Equatable, Sendable, Codable {
        var first: Double
        var middle: Double
        var last: Double
        var position: Double
        var mean: Double { (middle + first * position + last * (1 - position)) / 2 }

        func level(at t: Double) -> Double {
            if t <= position { return first + (middle - first) * (t / position) }
            return middle + (last - middle) * ((t - position) / (1 - position))
        }
    }

    case linear(Double)
    case bend(Bend)

    init(floatLiteral value: Double) { self = .linear(value) }
    init(integerLiteral value: Int) { self = .linear(Double(value)) }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Double.self) { self = .linear(n) }
        else { self = .bend(try c.decode(Bend.self)) }
        guard valid else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid speed curve") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .linear(let n): try c.encode(n)
        case .bend(let b): try c.encode(b)
        }
    }

    var valid: Bool {
        switch self {
        case .linear(let n): return (-0.95...0.95).contains(n)
        case .bend(let b):
            return b.position > 0 && b.position < 1 &&
                [b.first, b.middle, b.last].allSatisfy { (0.05...1.95).contains($0) }
        }
    }

    func rate(at t: Double) -> Double {
        switch self {
        case .linear(let n): return 1 + n * (2 * t - 1)
        case .bend(let b): return b.level(at: t) / b.mean
        }
    }

    func progress(at t: Double) -> Double {
        switch self {
        case .linear(let n): return t * (1 + n * (t - 1))
        case .bend(let b):
            let y = b.level(at: t)
            if t <= b.position { return (b.first + y) * t / (2 * b.mean) }
            return 1 - (y + b.last) * (1 - t) / (2 * b.mean)
        }
    }

    // Restrict the rate to [a,b]. Rebase the vertex if it survives a trim.
    // Slices on either straight leg use the original one-number representation.
    func slice(_ a: Double, _ b: Double) -> Self {
        if a == 0 && b == 1 { return self }
        if case .bend(let shape) = self, a < shape.position && shape.position < b {
            let first = min(1.95, max(0.05, shape.level(at: a)))
            let last = min(1.95, max(0.05, shape.level(at: b)))
            return .bend(.init(first: first, middle: shape.middle, last: last,
                               position: (shape.position - a) / (b - a)))
        }
        let left = rate(at: a), right = rate(at: b)
        return .linear(min(0.95, max(-0.95, (right - left) / (right + left))))
    }
}

struct NLEClip: Codable, Equatable, Identifiable, Sendable {
    var reviewRange: ReviewRange?
    var id: UUID
    var sourceID: UUID
    var start: Int64
    var sourceIn: Int64
    var sourceOut: Int64
    var duration: Int64
    var linkID: UUID?
    // A linked split edit permits staggered picture/sound edges, while normal
    // links still require identical bounds. Older projects decode this as nil.
    var splitLink: Bool?
    var groupID: UUID?
    // Nested instances materialize native media edits for preview and export.
    // The group identifies this occurrence, the two IDs locate the master.
    var nestedSequence: UUID?
    var nestedTrack: UUID?
    var angleCut: Bool?
    var syncID: UUID?
    var syncOffset: Int64?
    var transform: NLETransform?
    var frozenAt: Int64?
    var adjustments: NLEAdjustments?
    var pictureEffects: [PictureEffect]?
    var chromaKey: PictureChromaKey?
    var masks: [PictureMask]?
    var hasSelectiveEffects: Bool { chromaKey != nil || masks != nil }
    var stabilization: PictureMotion?
    var ramp: NLESpeedCurve?
    var reverse: Bool?
    var preservePitch: Bool?
    var audio: NLEAudioSettings?
    var transition: NLETransition?
    var audioCrossfade: Int64?
    var keyframes: [NLEKeyframe]?
    var audioIndex: Int?
    var gain, opacity, scale, x, y: Double
    var name = ""

    init(id: UUID = UUID(), sourceID: UUID, start: Int64, sourceIn: Int64, sourceOut: Int64,
         duration: Int64? = nil, linkID: UUID? = nil, gain: Double = 1, opacity: Double = 1,
         scale: Double = 1, x: Double = 0, y: Double = 0) {
        self.id = id
        self.sourceID = sourceID
        self.start = start
        self.sourceIn = sourceIn
        self.sourceOut = sourceOut
        self.duration = duration ?? Int64(exactly: Int128(sourceOut) - Int128(sourceIn)) ?? 0
        self.linkID = linkID
        self.gain = gain
        self.opacity = opacity
        self.scale = scale
        self.x = x
        self.y = y
    }

    var end: Int64 { Int64(clamping: Int128(start) + Int128(duration)) }

    func localTime(at time: Int64) -> Int64? {
        guard start >= 0, start <= time, time < end else { return nil }
        return time - start
    }

    // Floor only once. The last in-range tick must never round up to Out.
    func sourceTime(at time: Int64) -> Int64? {
        guard let local = localTime(at: time), sourceIn >= 0, sourceIn < sourceOut else { return nil }
        let length = sourceOut - sourceIn
        let advance: Int64
        if let ramp, ramp != 0 {
            let t = Double(local) / Double(duration)
            let mapped = ramp.progress(at: t)
            advance = min(length - 1, max(0, Int64(exactly: (mapped * Double(length)).rounded(.down)) ?? length - 1))
        } else {
            advance = Int64(Int128(local) * Int128(length) / Int128(duration))
        }
        return reverse == true ? sourceOut - 1 - advance : sourceIn + advance
    }
}

struct NLETrack: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case video, audio }
    var id = UUID()
    var name: String
    var kind: Kind
    var clips: [NLEClip] = []
    var locked = false
    var syncLocked: Bool?
    var hidden: Bool?
    var muted: Bool?
    var solo: Bool?
    var gain: Double?
    var pan: Double?
}

struct NLEMark: Codable, Equatable, Identifiable, Sendable {
    enum Anchor: Codable, Equatable, Sendable {
        case sequence, clip(UUID), source(UUID)
    }
    var id = UUID()
    var anchor: Anchor
    var start: Int64
    var end: Int64
    var text: String
    var color = "yellow"
    var isTitle = false
    var subtitle: Bool?
    var title: NLETitle?
}

struct NLECameraAngle: Codable, Equatable, Sendable, Identifiable {
    let id: UUID // Original video source
    var offset: Int64 // Positive values start this camera later than the reference.
}

struct NLESequence: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var settings = NLESettings()
    var tracks: [NLETrack]
    var marks: [NLEMark] = []
    // Layers use fixed sequence times, independent of clip edits.
    var pictureLayers: [PictureLayer]?
    var hasPictureLayers: Bool { pictureLayers?.contains(where: { $0.enabled }) == true }
    var resumePosition: Int64?
    // New blank sequences only. nil preserves legacy and template behavior.
    // true matches automatically, false prompts on a different first format.
    var matchFirstVideo: Bool? = nil
    var cameraAngles: [NLECameraAngle]?
    var mastering: NLEMastering? = nil

    var duration: Int64 { tracks.lazy.flatMap(\.clips).map(\.end).max() ?? 0 }

    func marks(at time: Int64) -> [NLEMark] {
        marks.filter { mark in
            func contains(_ tick: Int64) -> Bool { tick >= mark.start && tick < mark.end }
            switch mark.anchor {
            case .sequence: return contains(time)
            case .clip(let id):
                return tracks.contains { track in track.clips.contains {
                    $0.id == id && $0.localTime(at: time).map(contains) == true
                } }
            case .source(let id):
                return tracks.contains { track in track.clips.contains {
                    $0.sourceID == id && $0.sourceTime(at: time).map(contains) == true
                } }
            }
        }
    }
}

struct NLEProject: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var sources: [NLESource]
    var sequences: [NLESequence]
    var activeSequenceID: UUID? = nil
    var playhead: Int64 = 0
    // Older projects retain automatic recovery and the global proxy preference.
    var autoSave: Bool? = nil
    var automaticBackup: Bool? = nil
    var autoProxies: Bool? = nil
    // Optional hints. Ordinary projects and older documents keep Studio defaults.
    var openingWorkspace: String? = nil
    var preferredDelivery: String? = nil

    enum Failure: Error, Equatable {
        case emptyProject, duplicateID(UUID), invalidSource(UUID), invalidSettings(UUID)
        case invalidClip(UUID), invalidMark(UUID), invalidLink(UUID), collision(UUID)
        case missingClip(UUID), locked(UUID), invalidEdit, inexactCut(UUID)
        case insufficientOutHandle(UUID)
    }

    var needsCreativeFormat: Bool {
        sequences.contains { sequence in
            sequence.tracks.contains { track in
                track.clips.contains { $0.hasSelectiveEffects || $0.transition?.kind.requiresV6 == true }
            }
        }
    }

    var hasMultiStageRamp: Bool {
        sequences.contains { sequence in sequence.tracks.contains { track in
            track.clips.contains { clip in
                if case .bend = clip.ramp { return true }
                return false
            }
        } }
    }

    // Structural validation is independent of file existence. Verify source
    // contents separately before reading media or fulfilling an export job.
    func validate() throws {
        var ids: Set<UUID> = [id]
        func reserve(_ id: UUID) throws {
            guard ids.insert(id).inserted else { throw Failure.duplicateID(id) }
        }
        guard !sequences.isEmpty else { throw Failure.emptyProject }
        var lengths: [UUID: Int64] = [:]
        for source in sources {
            try reserve(source.id)
            if let original = source.recoveredFrom {
                guard original.utf8.count == 64, original.allSatisfy({ $0.isASCII && $0.isHexDigit })
                else { throw Failure.invalidSource(source.id) }
            }
            guard source.duration > 0, source.url.isFileURL,
                  (source.presentationTimes.first ?? 0) >= 0,
                  (source.presentationTimes.last ?? 0) < source.duration,
                  zip(source.presentationTimes, source.presentationTimes.dropFirst()).allSatisfy({ $0 < $1 })
            else { throw Failure.invalidSource(source.id) }
            guard NLEVariant.valid(path: source.portablePath) else { throw Failure.invalidSource(source.id) }
            for variant in source.variants {
                try reserve(variant.id)
                guard variant.valid(for: source) else { throw Failure.invalidSource(source.id) }
            }
            lengths[source.id] = source.duration
        }
        for sequence in sequences {
            try reserve(sequence.id)
            if let cameras = sequence.cameraAngles {
                let bound = 86400 * NLETime.scale
                guard (2...4).contains(cameras.count), cameras.first?.offset == 0,
                      Set(cameras.map(\.id)).count == cameras.count,
                      cameras.allSatisfy({ (-bound...bound).contains($0.offset) })
                else { throw Failure.invalidSettings(sequence.id) }
            }
            let s = sequence.settings
            guard sequence.mastering?.valid != false else { throw Failure.invalidSettings(sequence.id) }
            if let bg = s.background, ![bg.red, bg.green, bg.blue].allSatisfy({ (0...1).contains($0) }) {
                throw Failure.invalidSettings(sequence.id)
            }
            guard s.width > 0, s.height > 0, s.frameDuration != nil,
                  !s.colorSpace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  [8, 10, 12, 16].contains(s.bitDepth), [44_100, 48_000].contains(s.sampleRate),
                  (1...8).contains(s.channels) else { throw Failure.invalidSettings(sequence.id) }
            if let layers = sequence.pictureLayers {
                guard layers.count <= 16, Set(layers.map(\.id)).count == layers.count,
                      layers.allSatisfy({ $0.start >= 0 && $0.start < $0.end && $0.effect.valid })
                else { throw Failure.invalidSettings(sequence.id) }
            }
            var clips: [UUID: Int64] = [:]
            var groups: [UUID: (start: Int64, duration: Int64, split: Bool, kinds: Set<NLETrack.Kind>)] = [:]
            for track in sequence.tracks {
                try reserve(track.id)
                if let gain = track.gain, !gain.isFinite || gain < 0 { throw Failure.invalidSettings(track.id) }
                if let pan = track.pan, !(-1...1).contains(pan) { throw Failure.invalidSettings(track.id) }
                // Array order is not a timing decision. A gap requires no placeholder.
                var previousEnd: Int64 = 0
                var previous: NLEClip?
                for clip in track.clips.sorted(by: { $0.start < $1.start }) {
                    guard clip.reviewRange?.valid != false else { throw Failure.invalidClip(clip.id) }
                    try reserve(clip.id)
                    guard let length = lengths[clip.sourceID], clip.sourceIn >= 0,
                          clip.frozenAt.map({ $0 >= 0 && $0 < length }) ?? true,
                          clip.transform?.valid != false, (clip.audioIndex ?? 0) >= 0,
                          clip.audio?.valid != false,
                          (clip.pictureEffects?.count ?? 0) <= 8,
                          clip.pictureEffects?.allSatisfy(\.valid) != false,
                          clip.validSelectiveEffects(kind: track.kind, duration: length),
                          clip.stabilization?.valid != false,
                          clip.adjustments?.valid != false, clip.ramp?.valid != false,
                          clip.sourceIn < clip.sourceOut, clip.sourceOut <= length,
                          clip.start >= 0, clip.duration > 0, clip.start <= Int64.max - clip.duration,
                          clip.gain.isFinite, clip.gain >= 0, (0...1).contains(clip.opacity),
                          clip.scale.isFinite, clip.scale > 0, clip.x.isFinite, clip.y.isFinite
                    else { throw Failure.invalidClip(clip.id) }
                    guard clip.start >= previousEnd else { throw Failure.collision(track.id) }
                    if clip.preservePitch == true {
                        guard track.kind == .audio, clip.reverse != true, (clip.ramp ?? 0) == 0,
                              (0.5...2).contains(Double(clip.sourceOut - clip.sourceIn) / Double(clip.duration))
                        else { throw NLESpeedIssue.pitch }
                    }
                    if let keys = clip.keyframes {
                        var seen = [NLEKeyframe.Property: Set<Int64>]()
                        for k in keys {
                            guard (0..<length).contains(k.source), k.property.bounds.contains(k.value),
                                  seen[k.property, default: []].insert(k.source).inserted else {
                                throw Failure.invalidClip(clip.id)
                            }
                        }
                    }
                    if let d = clip.transition?.duration ?? clip.audioCrossfade {
                        guard (track.kind == .video ? clip.audioCrossfade == nil : clip.transition == nil),
                              d > 0, d <= clip.duration, let previous, previous.end == clip.start,
                              let total = lengths[previous.sourceID],
                              clip.transition.map({ NLETitle.validColor($0.color) }) ?? true
                        else { throw NLETransition.Issue.invalidCut }
                        let extra = track.kind == .audio ? max(0, -Int128(previous.audio?.offset ?? 0)) : 0
                        if previous.frozenAt == nil && (previous.reverse == true || (previous.ramp ?? 0) != 0) {
                            throw NLESpeedIssue.tail
                        }
                        if track.kind == .audio && (previous.frozenAt != nil || clip.frozenAt != nil) {
                            throw NLETransition.Issue.invalidCut
                        }
                        if previous.frozenAt == nil &&
                            (Int128(d) + extra) * Int128(previous.sourceOut - previous.sourceIn) >
                            Int128(total - previous.sourceOut) * Int128(previous.duration) {
                            throw NLETransition.Issue.shortSource
                        }
                    }
                    previous = clip
                    previousEnd = clip.end
                    clips[clip.id] = clip.duration
                    if let link = clip.linkID {
                        if let group = groups[link] {
                            guard (clip.splitLink == true) == group.split,
                                  group.split ? (clip.start < group.start + group.duration && clip.end > group.start)
                                              : (clip.start == group.start && clip.duration == group.duration) else {
                                throw Failure.invalidLink(link)
                            }
                            groups[link]?.kinds.insert(track.kind)
                        } else {
                            try reserve(link)
                            groups[link] = (clip.start, clip.duration, clip.splitLink == true, [track.kind])
                        }
                    }
                }
            }
            for (id, group) in groups where group.kinds.count < 2 { throw Failure.invalidLink(id) }
            for mark in sequence.marks {
                try reserve(mark.id)
                guard mark.title?.valid != false, mark.title == nil || mark.text.utf8.count <= 32768
                else { throw Failure.invalidMark(mark.id) }
                let limit: Int64?
                switch mark.anchor {
                case .sequence: limit = Int64.max // A fixed mark outlives removal of the last clip.
                case .source(let id): limit = lengths[id]
                case .clip(let id): limit = clips[id]
                }
                guard let limit, mark.start >= 0, mark.start < mark.end, mark.end <= limit else {
                    throw Failure.invalidMark(mark.id)
                }
            }
        }
    }
}

/// Ranges are half-open in original source time. Only one-to-one spans are
/// represented. Missing spans are damage, never implicit time stretching.
struct NLEVariant: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case repaired, proxy, remux }
    struct Segment: Codable, Equatable, Sendable {
        var originalStart, originalEnd, copyStart: Int64
        var copyEnd: Int64 {
            Int64(clamping: Int128(copyStart) + Int128(originalEnd) - Int128(originalStart))
        }
    }

    var id = UUID()
    var kind: Kind
    var url: URL
    var originalFingerprint: String
    var fingerprint: String
    var duration: Int64
    var segments: [Segment]
    var portablePath: [String]? = nil

    func copyTime(at original: Int64) -> Int64? {
        guard let span = segments.first(where: { $0.originalStart <= original && original < $0.originalEnd })
        else { return nil }
        return span.copyStart + (original - span.originalStart)
    }

    func originalTime(at copy: Int64) -> Int64? {
        guard let span = segments.first(where: { $0.copyStart <= copy && copy < $0.copyEnd })
        else { return nil }
        return span.originalStart + (copy - span.copyStart)
    }

    static func valid(path: [String]?) -> Bool {
        guard let path else { return true }
        return !path.isEmpty && path.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.utf8.contains(0)
        }
    }

    func valid(for source: NLESource) -> Bool {
        guard originalFingerprint == source.fingerprint,
              [originalFingerprint, fingerprint].allSatisfy({ hash in
                  hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
              }),
              url.isFileURL, url.baseURL == nil, !url.hasDirectoryPath, !url.path.utf8.contains(0),
              url.query == nil, url.fragment == nil, url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              url.standardizedFileURL != source.url.standardizedFileURL,
              Self.valid(path: portablePath), duration > 0, !segments.isEmpty else { return false }
        var original: Int64 = 0, copy: Int64 = 0
        for segment in segments {
            guard segment.originalStart >= original, segment.originalStart < segment.originalEnd,
                  segment.originalEnd <= source.duration, segment.copyStart >= copy,
                  segment.copyStart <= duration - (segment.originalEnd - segment.originalStart)
            else { return false }
            original = segment.originalEnd
            copy = segment.copyEnd
        }
        return true
    }
}

extension NLESource {
    // Older v2 snapshots contain neither related media nor portable references.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        url = try c.decode(URL.self, forKey: .url)
        duration = try c.decode(Int64.self, forKey: .duration)
        presentationTimes = try c.decode([Int64].self, forKey: .presentationTimes)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        recoveredFrom = try c.decodeIfPresent(String.self, forKey: .recoveredFrom)
        isStill = try c.decodeIfPresent(Bool.self, forKey: .isStill)
        audioOnly = try c.decodeIfPresent(Bool.self, forKey: .audioOnly)
        variants = try c.decodeIfPresent([NLEVariant].self, forKey: .variants) ?? []
        portablePath = try c.decodeIfPresent([String].self, forKey: .portablePath)
    }
}

struct NLETransition: Codable, Equatable, Sendable {
    enum Issue: LocalizedError {
        case invalidCut, shortSource
        var errorDescription: String? {
            switch self {
            case .invalidCut: "Place two clips together on the same track. Use a transition no longer than the incoming clip."
            case .shortSource: "The outgoing source ends too early. Shorten the transition or trim the outgoing shot to leave extra media."
            }
        }
    }
    enum Kind: String, Codable, CaseIterable, Sendable {
        case dissolve, black, white, dip, slide, push, wipe, blur

        case iris, softSweep, diagonal, splitOpen, pushUp, zoomDissolve

        var requiresV6: Bool {
            switch self {
            case .dissolve, .black, .white, .dip, .slide, .push, .wipe, .blur: false
            case .iris, .softSweep, .diagonal, .splitOpen, .pushUp, .zoomDissolve: true
            }
        }
    }
    var kind: Kind
    var duration: Int64
    var color = "#000000"
}

struct NLETitle: Codable, Equatable, Sendable {
    static func validColor(_ hex: String) -> Bool {
        hex.utf8.count == 7 && hex.first == "#" && hex.dropFirst().allSatisfy(\.isHexDigit)
    }
    var valid: Bool {
        guard (0.01...10).contains(scale ?? 1), (0...1).contains(opacity ?? 1) else { return false }
        if let keys {
            guard keys.count <= 4096 else { return false }
            var seen = [Channel: Set<Int64>]()
            for key in keys {
                guard key.tick >= 0, key.channel.bounds.contains(key.value),
                      key.channel == .position ? abs(key.y) <= 32768 : key.y == 0,
                      seen[key.channel, default: []].insert(key.tick).inserted else { return false }
            }
        }
        return (6...512).contains(size) && abs(x) <= 32768 && abs(y) <= 32768 &&
        (0...12).contains(stroke) && (0...1).contains(backgroundOpacity) &&
        Self.validColor(color) && Self.validColor(background) && font.utf8.count <= 256 &&
        ["left","center","right"].contains(align) && ["none","rise","fade","roll"].contains(animation)
    }
    var font = "Helvetica-Bold"
    var size = 48.0, x = 0.0, y = 0.0
    var align = "center", color = "#FFFFFF", background = "#000000"
    var backgroundOpacity = 0.0
    var shadow = false
    var stroke = 0.0
    var animation = "none"
    // Older v2 documents omit these fields. Relative ticks keep the curves
    // with the text layer when its interval moves. Shortening hides later keys.
    var scale: Double?
    var opacity: Double?
    var keys: [Key]?

    enum Channel: String, Codable, Hashable, CaseIterable, Sendable {
        case position, scale, opacity
        var bounds: ClosedRange<Double> {
            switch self {
            case .position: -32768...32768
            case .scale: 0.01...10
            case .opacity: 0...1
            }
        }
    }

    struct Key: Codable, Equatable, Sendable {
        var channel: Channel
        var tick: Int64
        var value: Double
        var y = 0.0
        var smooth = false
    }

    func sample(_ channel: Channel, at tick: Int64) -> Key {
        var left: Key?, right: Key?
        for key in keys ?? [] where key.channel == channel {
            if key.tick <= tick {
                if left == nil || key.tick > left!.tick { left = key }
            } else if right == nil || key.tick < right!.tick { right = key }
        }
        if var a = left, let b = right {
            let u = Double(tick - a.tick) / Double(b.tick - a.tick)
            let f = a.smooth ? u * u * (3 - 2 * u) : u
            a.tick = tick
            a.value += f * (b.value - a.value)
            a.y += f * (b.y - a.y)
            return a
        }
        if var key = left ?? right { key.tick = tick; return key }
        switch channel {
        case .position: return Key(channel: channel, tick: tick, value: x, y: y)
        case .scale: return Key(channel: channel, tick: tick, value: scale ?? 1)
        case .opacity: return Key(channel: channel, tick: tick, value: opacity ?? 1)
        }
    }

    mutating func remove(_ channel: Channel, at tick: Int64) {
        keys?.removeAll { $0.channel == channel && $0.tick == tick }
        if keys?.isEmpty == true { keys = nil }
    }

    @discardableResult
    mutating func set(_ key: Key, explicit: Bool = false) -> Bool {
        guard key.tick >= 0, key.channel.bounds.contains(key.value),
              key.channel == .position ? abs(key.y) <= 32768 : key.y == 0 else { return false }
        if explicit || keys?.contains(where: { $0.channel == key.channel }) == true {
            if let i = keys?.firstIndex(where: { $0.channel == key.channel && $0.tick == key.tick }) {
                keys?[i] = key
            } else {
                guard (keys?.count ?? 0) < 4096 else { return false }
                if keys == nil { keys = [] }
                keys?.append(key)
            }
        } else {
            switch key.channel {
            case .position: x = key.value; y = key.y
            case .scale: scale = key.value
            case .opacity: opacity = key.value
            }
        }
        return true
    }

    @discardableResult
    mutating func move(_ channel: Channel, from: Int64, to: Int64) -> Bool {
        guard to >= 0, let index = keys?.firstIndex(where: { $0.channel == channel && $0.tick == from }),
              keys?.contains(where: { $0.channel == channel && $0.tick == to }) != true else { return false }
        keys?[index].tick = to
        return true
    }
}

// Anchor values in source ticks. Trimming hides keys, splitting shares the
// curve at the edit point and speed changes move keys along with the picture.
struct NLEKeyframe: Codable, Equatable, Sendable {
    enum Property: String, Codable, CaseIterable, Sendable {
        case x, y, scale, rotation, opacity, left, right, top, bottom, gain, effect
        var bounds: ClosedRange<Double> {
            switch self {
            case .x, .y: -32768...32768
            case .scale: 0.001...100
            case .rotation: -36000...36000
            case .left, .right, .top, .bottom: 0...0.999
            case .gain: 0...16
            case .opacity, .effect: 0...1
            }
        }
    }
    var property: Property
    var source: Int64
    var value: Double
    var smooth = false
}

extension NLEClip {
    func sequenceTime(for key: NLEKeyframe) -> Int64? {
        guard key.source >= sourceIn, key.source < sourceOut else { return nil }
        if reverse == true || (ramp ?? 0) != 0 {
            var low = start, high = end
            while low < high {
                let t = low + (high - low) / 2
                guard let mapped = sourceTime(at: t) else { return nil }
                if reverse == true ? mapped > key.source : mapped < key.source { low = t + 1 }
                else { high = t }
            }
            return min(low, end - 1)
        }
        let length = Int128(sourceOut - sourceIn)
        let relative = (Int128(key.source - sourceIn) * Int128(duration) + length - 1) / length
        return start + min(duration - 1, Int64(relative))
    }
    func animatedValue(_ property: NLEKeyframe.Property, at tick: Int64) -> Double? {
        guard let keyframes, let t = sourceTime(at: tick) else { return nil }
        var a: NLEKeyframe?, b: NLEKeyframe?
        for key in keyframes where key.property == property {
            if key.source <= t {
                if a == nil || key.source > a!.source { a = key }
            } else if b == nil || key.source < b!.source { b = key }
        }
        guard let a, let b else { return a?.value ?? b?.value }
        let u = Double(t - a.source) / Double(b.source - a.source)
        let fraction = a.smooth ? u * u * (3 - 2 * u) : u
        return a.value + fraction * (b.value - a.value)
    }

    func animated(at tick: Int64) -> NLEClip {
        guard let keyframes, !keyframes.isEmpty else { return self }
        var result = self
        var t = transform ?? NLETransform()
        for p in Set(keyframes.map(\.property)) {
            guard let value = animatedValue(p, at: tick) else { continue }
            switch p {
            case .x: result.x = value
            case .y: result.y = value
            case .scale: result.scale = value
            case .opacity: result.opacity = value
            case .rotation: t.rotation = value
            case .left: t.left = value
            case .right: t.right = value
            case .top: t.top = value
            case .bottom: t.bottom = value
            case .gain: result.gain = value
            case .effect: result.adjustments?.intensity = value
            }
        }
        t.right = min(t.right, max(0, 0.999 - t.left))
        t.bottom = min(t.bottom, max(0, 0.999 - t.top))
        result.transform = t
        return result
    }
}

struct NLEColorCube: Codable, Equatable, Sendable {
    var dimension: Int
    var rgba: Data?
    var name: String
    var digest: String
    var allowPortable = false
}

/// Screen RGB is in sRGB. Neutral samples do not carry a hue to key.
struct PictureChromaKey: Codable, Equatable, Sendable {
    var red = 0.0, green = 1.0, blue = 0.0
    var tolerance = 0.24, softness = 0.18, spill = 0.5
    var valid: Bool {
        [red, green, blue, tolerance, softness, spill].allSatisfy { (0...1).contains($0) } &&
        max(red, green, blue) - min(red, green, blue) >= 0.05
    }
}

/// Source-space geometry. Top-left origin, independent of resolution, crop,
/// track placement and stabilization. Key times use the same clock as trims.
struct PictureMask: Codable, Equatable, Identifiable, Sendable {
    enum Shape: String, Codable, CaseIterable, Sendable { case rectangle = "Rectangle", oval = "Oval" }
    enum Effect: String, Codable, CaseIterable, Sendable {
        case blur = "Blur", pixelate = "Pixelate", cover = "Blackout", mono = "Monochrome"
    }
    struct Box: Codable, Equatable, Sendable {
        var x = 0.5, y = 0.5, width = 0.24, height = 0.36
        var valid: Bool {
            (0...1).contains(x) && (0...1).contains(y) &&
            (0.01...1).contains(width) && (0.01...1).contains(height)
        }
    }
    struct Key: Codable, Equatable, Sendable {
        var source: Int64
        var box: Box
    }
    var id = UUID()
    var shape = Shape.oval
    var effect = Effect.blur
    var box = Box()
    var strength = 0.65
    var feather = 0.0
    var keys = [Key]()
    static let maximum = 8
    static let maximumKeys = 4096

    func valid(duration: Int64) -> Bool {
        guard box.valid, (0...1).contains(strength), (0...1).contains(feather),
              keys.count <= Self.maximumKeys else { return false }
        var previous: Int64 = -1
        for key in keys {
            guard key.source > previous, key.source < duration, key.box.valid else { return false }
            previous = key.source
        }
        return true
    }

    private func insertionIndex(_ source: Int64) -> Int {
        var low = 0, high = keys.count
        while low < high {
            let mid = low + (high - low) / 2
            if keys[mid].source < source { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func sample(at source: Int64) -> Box {
        guard let first = keys.first, let last = keys.last else { return box }
        if source <= first.source { return first.box }
        if source >= last.source { return last.box }
        let i = insertionIndex(source)
        let a = keys[i-1], b = keys[i]
        if source == b.source { return b.box }
        let t = Double(source - a.source) / Double(b.source - a.source)
        func mix(_ l: Double, _ r: Double) -> Double { l + (r - l) * t }
        return Box(x: mix(a.box.x,b.box.x), y: mix(a.box.y,b.box.y),
                   width: mix(a.box.width,b.box.width), height: mix(a.box.height,b.box.height))
    }

    mutating func setKey(_ value: Box, at source: Int64) {
        let i = insertionIndex(source)
        if i < keys.count, keys[i].source == source { keys[i].box = value }
        else { keys.insert(Key(source: source, box: value), at: i) }
    }

    mutating func removeKey(at source: Int64) {
        box = sample(at: source)
        keys.removeAll { $0.source == source }
    }
}

extension NLEClip {
    func validSelectiveEffects(kind: NLETrack.Kind, duration: Int64) -> Bool {
        guard hasSelectiveEffects else { return true }
        guard kind == .video, chromaKey?.valid != false else { return false }
        guard let masks else { return true }
        return (1...PictureMask.maximum).contains(masks.count) &&
            Set(masks.map(\.id)).count == masks.count && masks.allSatisfy { $0.valid(duration: duration) }
    }
}

struct PictureEffect: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case mono = "Monochrome", sepia = "Sepia", chrome = "Chrome", fade = "Fade"
        case vignette = "Vignette", glow = "Bloom", blur = "Soft Focus", mosaic = "Pixelate"
        case warm = "Warm", cool = "Cool", mist = "Mist"
    }
    var kind: Kind
    var intensity = 1.0
    var enabled = true
    var valid: Bool { (0...1).contains(intensity) }
}

struct PictureLayer: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var start, end: Int64
    var effect: PictureEffect
    var enabled: Bool { effect.enabled && effect.intensity > 0 }
}

struct PictureMotion: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Sendable {
        var time: Int64
        var x, y: Double
    }
    var samples: [Sample]
    var margin: Double
    var valid: Bool {
        guard (2...1800).contains(samples.count), (0...0.06).contains(margin) else { return false }
        var previous: Int64 = -1
        for s in samples {
            guard s.time > previous, abs(s.x) <= margin, abs(s.y) <= margin else { return false }
            previous = s.time
        }
        return true
    }
}

struct PictureWheel: Codable, Equatable, Sendable {
    var x = 0.0, y = 0.0
    var valid: Bool { x*x + y*y <= 1.00001 }
}

struct NLEAdjustments: Codable, Equatable, Sendable {
    var wheels: [PictureWheel]?
    var valid: Bool {
        if let wheels, wheels.count != 3 || !wheels.allSatisfy(\.valid) { return false }
        guard (-4...4).contains(exposure), (-1...1).contains(brightness), (0...2).contains(contrast),
              (2000...12000).contains(temperature), (-100...100).contains(tint), (0...2).contains(saturation),
              (-1...1).contains(highlights), (-1...1).contains(shadows), (-1...1).contains(blacks),
              (0...2).contains(sharpness), (0...1).contains(intensity),
              [red,green,blue].allSatisfy({ $0.count == 5 && $0.allSatisfy { (0...1).contains($0) } })
        else { return false }
        guard let cube else { return true }
        let n = cube.dimension
        return (2...33).contains(n) && cube.name.utf8.count <= 512 && cube.digest.utf8.count == 64 &&
            cube.digest.allSatisfy(\.isHexDigit) && (cube.rgba == nil || cube.rgba?.count == n*n*n*16)
    }
    var exposure = 0.0, brightness = 0.0, contrast = 1.0, temperature = 6500.0, tint = 0.0
    var saturation = 1.0, highlights = 0.0, shadows = 0.0, blacks = 0.0, sharpness = 0.0
    var intensity = 1.0
    var red = [0.0, 0.25, 0.5, 0.75, 1.0]
    var green = [0.0, 0.25, 0.5, 0.75, 1.0]
    var blue = [0.0, 0.25, 0.5, 0.75, 1.0]
    var cube: NLEColorCube?
}

enum NLESpeedIssue: LocalizedError {
    case pitch, tail, edge, splitLink, still
    var errorDescription: String? {
        switch self {
        case .splitLink: "This linked picture and sound have separate edits. Undo the split trim or unlink before changing timing."
        case .still: "Select moving media to apply a speed ramp."
        case .pitch: "Preserve Pitch requires constant forward speed between 50% and 200%."
        case .tail: "Remove the transition following a reversed or ramped clip before changing its speed."
        case .edge: "Restore normal timing before extending a reversed or ramped shot beyond its original edit."
        }
    }
}

extension NLEClip {
    /// Preserve source time when splitting either side of a ramp.
    func speedSlice(_ from: Int64, _ to: Int64) throws -> Self {
        guard start <= from, from < to, to <= end else { throw NLESpeedIssue.edge }
        let a = Double(from - start) / Double(duration), b = Double(to - start) / Double(duration)
        func boundary(_ t: Int64) throws -> Int64 {
            if t == end { return reverse == true ? sourceIn : sourceOut }
            guard let s = sourceTime(at: t) else { throw NLESpeedIssue.edge }
            return s + (reverse == true ? 1 : 0)
        }
        let first = try boundary(from), last = try boundary(to)
        guard first != last else { throw NLESpeedIssue.edge }
        var result = self
        result.sourceIn = min(first, last)
        result.sourceOut = max(first, last)
        result.start = from
        result.duration = to - from
        result.ramp = ramp?.slice(a, b)
        if from != start { result.transition = nil; result.audioCrossfade = nil }
        return result
    }
}

/// One index per validated revision. Tracks have non-overlapping half-open
/// ranges, but their storage order may differ from presentation order.
struct NLETrackIndex: Sendable {
    private let clips: [NLEClip]
    init(_ track: NLETrack) {
        clips = track.clips.sorted { $0.start < $1.start }
    }
    func ordinal(at start: Int64) -> Int { firstEnding(after: start) + 1 }
    private func firstEnding(after tick: Int64) -> Int {
        var low = 0, high = clips.count
        while low < high {
            let middle = (low + high) / 2
            if clips[middle].end <= tick { low = middle + 1 } else { high = middle }
        }
        return low
    }
    func clip(at tick: Int64) -> NLEClip? {
        let i = firstEnding(after: tick)
        return i < clips.count && clips[i].start <= tick ? clips[i] : nil
    }
    func visible(_ span: Range<Int64>) -> ArraySlice<NLEClip> {
        let start = firstEnding(after: span.lowerBound)
        guard !span.isEmpty else { return clips[start..<start] }
        var end = start, high = clips.count
        while end < high {
            let middle = (end + high) / 2
            if clips[middle].start < span.upperBound { end = middle + 1 } else { high = middle }
        }
        return clips[start..<end]
    }
}
