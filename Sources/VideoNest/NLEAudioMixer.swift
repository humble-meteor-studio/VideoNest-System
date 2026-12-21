// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Single-consumer, forward-only render of a frozen sequence. A sample is
/// included iff its sequence timestamp is in [In, Out). Both ends therefore
/// round up to the sample grid, even for an excerpt. Output PTS starts at 0.
/// Only audio tracks contribute, so linked video never doubles the sound.
actor NLEAudioMixer {
    enum Failure: Error {
        case format, range, source(UUID), decode, buffer, concurrentRead
    }

    enum SpeedFailure: LocalizedError {
        case pitch, short, crossfade
        var errorDescription: String? {
            switch self {
            case .pitch: "Preserve Pitch requires constant forward speed between 0.5× and 2×."
            case .short: "The audible range is too short to preserve pitch. Increase its length or disable Preserve Pitch."
            case .crossfade: "Use a constant forward outgoing speed and a forward incoming clip for an audio crossfade."
            }
        }
    }

    enum CrossfadeFailure: LocalizedError {
        case gap(String), length(String), material(String), frozen(String)

        var errorDescription: String? {
            switch self {
            case .gap(let name): "Place the previous clip directly against this clip on “\(name)” before adding an audio crossfade."
            case .length(let name): "Choose an audio crossfade within the incoming clip on “\(name)”."
            case .material(let name): "The outgoing clip on “\(name)” needs more original audio after its Out point. Shorten the crossfade or trim the source earlier."
            case .frozen(let name): "Unfreeze both audio clips on “\(name)” before crossfading."
            }
        }
    }

    /// The incoming clip owns the fade. A transient extension supplies real
    /// post-Out audio on the outgoing occurrence without retiming its body.
    private struct Tail {
        let duration: Int64
        let sourceEnd: Int64
    }

    static func validateCrossfades(project: NLEProject, sequence: NLESequence) throws {
        var sources = [UUID: NLESource]()
        for source in project.sources { sources[source.id] = source }
        _ = try tails(sequence, sources: sources)
    }

    private static func tails(_ sequence: NLESequence, sources: [UUID: NLESource]) throws -> [UUID: Tail] {
        var result = [UUID: Tail]()
        for track in sequence.tracks where track.kind == .audio && track.clips.contains(where: { $0.audioCrossfade != nil }) {
            let ordered = track.clips.sorted { $0.start < $1.start }
            for (index, incoming) in ordered.enumerated() {
                guard let duration = incoming.audioCrossfade, duration != 0 else { continue }
                guard duration > 0, duration <= incoming.duration,
                      incoming.start >= 0, incoming.start <= Int64.max - duration else {
                    throw CrossfadeFailure.length(track.name)
                }
                guard index > 0, ordered[index - 1].end == incoming.start else { throw CrossfadeFailure.gap(track.name) }
                let outgoing = ordered[index - 1]
                guard outgoing.reverse != true, incoming.reverse != true, (outgoing.ramp ?? 0) == 0 else {
                    throw SpeedFailure.crossfade
                }
                guard outgoing.frozenAt == nil, incoming.frozenAt == nil else { throw CrossfadeFailure.frozen(track.name) }
                guard let source = sources[outgoing.sourceID], outgoing.duration > 0, outgoing.sourceIn >= 0,
                      outgoing.sourceOut > outgoing.sourceIn, outgoing.sourceOut <= source.duration else {
                    throw CrossfadeFailure.material(track.name)
                }
                let advance = max(0, -Int128(outgoing.audio?.offset ?? 0))
                let span = Int128(outgoing.sourceOut - outgoing.sourceIn)
                let needed = (Int128(duration) + advance) * span
                let extra = (needed + Int128(outgoing.duration - 1)) / Int128(outgoing.duration)
                guard extra <= Int128(source.duration - outgoing.sourceOut) else {
                    throw CrossfadeFailure.material(track.name)
                }
                result[outgoing.id] = Tail(duration: duration, sourceEnd: outgoing.sourceOut + Int64(extra))
            }
        }
        return result
    }

    /// A block-sized, immutable snapshot. The offline writer uses the settings
    /// frozen at construction. Only editor preview accepts live replacements.
    struct Faders: Sendable {
        struct Strip: Sendable {
            var level: Double
            var pan: Double
            let muted: Bool
            let solo: Bool
        }
        var strips = [UUID: Strip]()
        private let solo: Bool
        init(_ sequence: NLESequence) {
            solo = sequence.tracks.contains { $0.kind == .audio && $0.solo == true }
            for track in sequence.tracks where track.kind == .audio {
                strips[track.id] = Strip(level: track.gain ?? 1, pan: track.pan ?? 0,
                                         muted: track.muted == true, solo: track.solo == true)
            }
        }

        func gain(for id: UUID, clip: Double, balance: SIMD2<Float>, stereo: Bool) -> SIMD2<Float> {
            guard let strip = strips[id], !strip.muted, !solo || strip.solo else { return .zero }
            let pan = stereo ? strip.pan : 0
            return SIMD2(Float(min(1, 1 - pan)), Float(min(1, 1 + pan))) * balance * Float(strip.level * clip)
        }
    }

    private struct Region {
        let trackID: UUID
        let group: AudioGroup?
        let decay: Int64
        let clip: NLEClip
        let url: URL
        let frames: Range<Int64>
        let audio: NLEAudioSettings
        let clipBalance: SIMD2<Float>
        let animated: Bool
        let tail: Tail?
        let fadeIn: Int64
        let fadeOut: Int64
        let duckAmount: Float

        var preserve: Bool {
            clip.preservePitch == true && clip.duration != clip.sourceOut - clip.sourceIn
        }

        var effects: Bool {
            audio.autoLevel || audio.noiseReduction || audio.lowDB != 0 || audio.highDB != 0
        }

        func sourceTime(at tick: Int64) -> Int64? {
            if tail == nil { return clip.sourceTime(at: tick - audio.offset) }
            let local = Int128(tick) - Int128(clip.start) - Int128(audio.offset)
            guard local >= 0 else { return nil }
            if local < clip.duration { return clip.sourceTime(at: clip.start + Int64(local)) }
            guard let tail else { return nil }
            let extra = (local - Int128(clip.duration)) * Int128(clip.sourceOut - clip.sourceIn) / Int128(clip.duration)
            guard extra < Int128(tail.sourceEnd - clip.sourceOut) else { return nil }
            return clip.sourceOut + Int64(extra)
        }

        func envelope(at frame: Int64, tick: Int64) -> Float {
            var envelope: Float = 1
            if fadeIn > 0 { envelope = min(envelope, Float(frame - frames.lowerBound)/Float(fadeIn)) }
            if fadeOut > 0 { envelope = min(envelope, Float(frames.upperBound - frame - 1)/Float(fadeOut)) }
            if let duration = clip.audioCrossfade, duration > 0, tick < clip.start + duration {
                envelope *= Float(tick - clip.start) / Float(duration)
            }
            if let tail, tick >= clip.end {
                envelope *= max(0, 1 - Float(tick - clip.end) / Float(tail.duration))
            }
            if animated {
                let t = min(clip.end - 1, tick)
                envelope *= Float(clip.animatedValue(.gain, at: t) ?? clip.gain)
            }
            return envelope
        }
    }

    private let ducking: Bool
    private var master: MasterProcessor?

    private let step: Int64
    private let multiplier: Int64
    private let wave: AudioWaveTarget?
    private let groups: [AudioGroup: GroupMix]
    private let groupFX: [AudioGroup: SoundRack]
    private let sharedFX: (config: SharedAudioReturn, rack: SoundRack)?
    private let surround: Bool
    private func tick(_ frame: Int64) -> Int64 { frame * step / multiplier }
    private let rate: Int32
    private let channels: Int
    private let format: CMAudioFormatDescription
    private let regions: [Region]
    private let origin: Int64
    private var cursor: Int64
    private let limit: Int64
    private var inputs: [UUID: Input] = [:]
    private var reading = false
    /// Absolute, unclipped per-channel maxima for the last returned block.
    private(set) var peaks = [Float]()
    private(set) var groupPeaks = [AudioGroup: Float]()
    var reductionDB: Double { master?.reduction ?? 0 }

    private(set) var trackChannelPeaks: [UUID: [Float]] = [:]
    var trackPeaks: [UUID: Float] { trackChannelPeaks.mapValues { $0.max() ?? 0 } }
    private let live: Bool
    private var faders: Faders

    init(project: NLEProject, sequence: NLESequence, range: Range<Int64>? = nil, live: Bool = false,
         previewOffline: Set<UUID> = [], wave: AudioWaveTarget? = nil) throws {
        guard live || previewOffline.isEmpty else { throw Failure.format }
        self.live = live
        faders = Faders(sequence)
        let settings = sequence.settings
        self.wave = wave
        surround = settings.surround == true
        let routing = sequence.audioGroups ?? [:]
        guard sequence.audioReturn?.valid != false else { throw Failure.format }
        if wave?.isFXReturn == true {
            guard sequence.audioReturn?.enabled == true, wave?.track == nil,
                  wave?.group == nil, wave?.direct == false else { throw Failure.format }
        }
        if let fx = sequence.audioReturn, fx.enabled, wave?.isMaster != false || wave?.isFXReturn == true {
            let wet = SoundFX(kind:fx.kind,wet:1,amount:fx.amount)
            sharedFX = (fx,SoundRack(StudioSound(fx:[wet]),rate:settings.sampleRate))
        } else { sharedFX = nil }
        groups = routing
        groupFX = routing.filter { !$0.value.fx.isEmpty }.mapValues {
            SoundRack(StudioSound(fx: $0.fx), rate: settings.sampleRate)
        }
        guard sequence.mastering?.valid != false, routing.values.allSatisfy(\.valid),
              [44_100, 48_000, 96_000].contains(settings.sampleRate), (1...8).contains(settings.channels)
        else { throw Failure.format }
        let end = sequence.duration
        guard end > 0 else { throw Failure.range }
        let ticks = range ?? 0..<end
        guard ticks.lowerBound >= 0, !ticks.isEmpty, ticks.upperBound <= end else { throw Failure.range }
        let factor: Int64 = settings.sampleRate == 96000 ? 2 : 1
        multiplier = factor
        let interval = NLETime.scale * factor / Int64(settings.sampleRate)
        func ceilSample(_ tick: Int64) -> Int64 { NLETime.sampleIndex(atOrAfter: tick, rate: settings.sampleRate) ?? 0 }
        let first = ceilSample(ticks.lowerBound), last = ceilSample(ticks.upperBound)
        var sources: [UUID: NLESource] = [:]
        for source in project.sources {
            guard sources.updateValue(source, forKey: source.id) == nil else { throw Failure.source(source.id) }
        }
        func balance(_ pan: Double) -> SIMD2<Float> {
            guard settings.channels >= 2 else { return SIMD2(1, 1) }
            return SIMD2(Float(min(1, 1 - pan)), Float(min(1, 1 + pan)))
        }
        let tails = try Self.tails(sequence, sources: sources)
        var history: Int64 = 0
        var plan: [Region] = []
        var ids = Set<UUID>()
        let solo = sequence.tracks.contains { $0.kind == .audio && $0.solo == true }
        for track in sequence.tracks where track.kind == .audio {
            // Mute wins over solo. Locked tracks keep playing at their saved
            // level. Older projects have no track fader and default to unity.
            guard live || (track.muted != true && (!solo || track.solo == true)) else { continue }
            let level = track.gain ?? 1
            let pan = track.pan ?? 0
            guard level >= 0, Float(level).isFinite, (-1...1).contains(pan) else { throw Failure.format }
            for clip in track.clips where clip.frozenAt == nil {
                if previewOffline.contains(clip.sourceID) { continue }
                if clip.preservePitch == true {
                    let span = Int128(clip.sourceOut) - Int128(clip.sourceIn)
                    guard clip.reverse != true, (clip.ramp ?? 0) == 0, span * 2 >= clip.duration,
                          span <= Int128(clip.duration) * 2 else { throw SpeedFailure.pitch }
                }
                if clip.reverse == true { continue }
                let animated = clip.keyframes?.isEmpty == false
                let gain = Float((animated ? 1 : clip.gain) * level)
                guard ids.insert(clip.id).inserted, let source = sources[clip.sourceID], source.url.isFileURL,
                      clip.start >= 0, clip.duration > 0, clip.sourceIn >= 0, clip.sourceIn < clip.sourceOut,
                      clip.sourceOut <= source.duration, (clip.audioIndex ?? 0) >= 0,
                      clip.gain >= 0, gain.isFinite else {
                    throw Failure.source(clip.sourceID)
                }
                let audio = clip.audio ?? NLEAudioSettings()
                guard audio.valid else { throw Failure.format }
                // A delay shifts the sound inside its original occurrence. A
                // negative delay drops the head and opens a silent tail.
                guard audio.offset > -clip.duration, audio.offset < clip.duration else { continue }
                let start = ceilSample(clip.start + max(0, audio.offset))
                let tail = tails[clip.id]
                let stop = ceilSample(clip.end + (tail?.duration ?? min(0, audio.offset)))
                let historyTicks = sequence.audioLookback(for: clip, bus: track.audioBus)
                let lookback = ceilSample(historyTicks)
                // Apply the same half-open tick boundary as SourceMap before
                // rounding up to samples (especially at 96 kHz).
                guard clip.end + (tail?.duration ?? 0) > ticks.lowerBound - historyTicks,
                      start < stop, start < last, stop > first - lookback, live || gain > 0 else { continue }
                history = max(history, lookback)
                // Do not truncate serial delays at the old two-second limit.
                // Keep the existing minimum for filters in the rack.
                let decay = audio.studio?.fx.isEmpty == false
                    ? max(Int64(settings.sampleRate * 2), ceilSample(audio.studio?.effectTailTicks ?? 0)) : 0
                let duck = audio.role == .music && audio.duck ? 1 - Float(pow(10, audio.duckDB / 20)) : 0
                plan.append(Region(trackID: track.id, group: track.audioBus, decay: decay, clip: clip, url: source.url, frames: start..<stop, audio: audio,
                                   clipBalance: balance(audio.pan), animated: animated, tail: tail,
                                   fadeIn: min(stop - start, ceilSample(audio.fadeIn)),
                                   fadeOut: min(stop - start, ceilSample(audio.fadeOut)), duckAmount: duck))
            }
        }
        let hasDuck = plan.contains { $0.duckAmount > 0 } && plan.contains { $0.audio.role == .voice }
        ducking = hasDuck
        // Process audible dialogue first, independent of track ordering.
        regions = hasDuck ? plan.filter { $0.audio.role == .voice } + plan.filter { $0.audio.role != .voice } : plan
        origin = first
        // Warm up state only for occurrences intersecting the requested
        // range. Never open an unrelated source during an excerpt export.
        let processing = sequence.mastering.flatMap { $0.bypass ? nil : $0 }
        master = wave?.isMaster == false ? nil : processing.map { MasterProcessor($0, rate: settings.sampleRate) }
        let warm = hasDuck || processing != nil || plan.contains(where: { $0.effects })
        let lookback = plan.contains(where: { $0.preserve }) ? 2 : warm ? 1 : 0
        cursor = max(0, first - max(history, Int64(settings.sampleRate * lookback)))
        for rack in groupFX.values { rack.alignModulation(at: cursor) }
        limit = last
        rate = Int32(settings.sampleRate)
        channels = settings.channels
        step = interval
        let hz = Double(settings.sampleRate)
        if settings.channels > 2 && !live {
            guard let layout = AVAudioChannelLayout(layoutTag: settings.audioLayoutTag) else { throw Failure.format }
            let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hz,
                                         interleaved: true, channelLayout: layout)
            format = pcm.formatDescription
        } else {
            guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hz,
                                          channels: AVAudioChannelCount(min(2,settings.channels)), interleaved: true)
            else { throw Failure.format }
            format = pcm.formatDescription
        }
    }

    /// Interleaved float PCM, preserving headroom for subsequent processing.
    func nextSamples(liveMix: Faders? = nil) async throws -> [Float]? {
        guard !reading else { throw Failure.concurrentRead }
        guard origin < limit, cursor < limit else { return nil }
        reading = true
        defer { reading = false }
        do {
            let previous = faders
            if live, let liveMix { faders = liveMix }
            while cursor < origin { _ = try await render(until: min(origin, cursor + 2048)) }
            let result = try await render(until: min(cursor + (live ? 512 : 2048), limit),
                                          previous: live && cursor > origin ? previous : nil)
            var measured = [Float](repeating: 0, count: channels)
            for i in result.indices {
                let channel = i % channels
                measured[channel] = max(measured[channel], abs(result[i]))
            }
            peaks = measured
            return result
        } catch {
            inputs.removeAll()
            cursor = limit
            throw error
        }
    }

    private func render(until stop: Int64, previous: Faders? = nil) async throws -> [Float] {
        try Task.checkCancellation()
        var mix = [Float](repeating: 0, count: Int(stop - cursor) * channels)
        var voice = [Float](repeating: 0, count: ducking ? Int(stop - cursor) : 0)
        // Keep a per-track sum for meters so overlapping crossfade tails
        // are measured as heard. No metering allocations in offline exports.
        var stems = [UUID: [Float]]()
        var buses = [AudioGroup: [Float]]()
        let groupSolo = groups.values.contains(where: \.solo)
        for region in regions where region.frames.lowerBound < stop && region.frames.upperBound + region.decay > cursor {
            let clip = region.clip
            let bus = region.group
            let send = wave.map {
                $0.isMaster || $0.isFXReturn || ($0.direct && bus == nil) || ($0.group != nil && $0.group == bus) || $0.track == region.trackID
            } ?? true
            let group = bus.flatMap { groups[$0] }
            let enabled = group?.mute != true && (!groupSolo || group?.solo == true)
            var routed = [Float]()
            let level = region.animated ? 1 : clip.gain
            let target = faders.gain(for: region.trackID, clip: level, balance: region.clipBalance, stereo: channels >= 2)
            let initial = previous.map {
                $0.gain(for: region.trackID, clip: level, balance: region.clipBalance, stereo: channels >= 2)
            } ?? target
            // Keep an already playing decoder and its DSP history warm during
            // mute / solo. Avoid opening a muted source until first needed.
            let audible = initial != .zero || target != .zero
            if !audible && inputs[clip.id] == nil { continue }
            if let bus { routed = buses.removeValue(forKey: bus) ?? [Float](repeating: 0, count: mix.count) }
            let metering = live && audible
            var stem = metering ? stems.removeValue(forKey: region.trackID) ?? [Float](repeating: 0, count: mix.count) : []
            let first = max(cursor, region.frames.lowerBound), last = min(stop, region.frames.upperBound + region.decay)
            let dialogue = ducking && region.audio.role == .voice
            if inputs[clip.id] == nil {
                guard let time = region.sourceTime(at: tick(first)) else { throw Failure.range }
                let asset = AVURLAsset(url: region.url, options: [
                    AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
                    AVURLAssetPreferPreciseDurationAndTimingKey: true
                ])
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                let index = clip.audioIndex ?? 0
                guard tracks.indices.contains(index) else { throw Failure.source(clip.sourceID) }
                if let tail = region.tail {
                    // A movie's duration may outlive its chosen audio stream.
                    let span = try await tracks[index].load(.timeRange)
                    let scale = CMTimeScale(NLETime.scale)
                    guard span.start.isNumeric, span.end.isNumeric,
                          span.start <= CMTime(value: clip.sourceOut, timescale: scale),
                          span.end >= CMTime(value: tail.sourceEnd, timescale: scale) else {
                        throw CrossfadeFailure.material(region.url.lastPathComponent)
                    }
                }
                // Give compressed decoders and the sample-rate converter
                // preroll. Whole seconds align both 44.1 and 48 kHz grids.
                // Discard preroll by PTS, never by buffer count.
                let start = max(0, time / NLETime.scale - 1) * Int64(rate)
                let raw = try await tracks[index].load(.formatDescriptions).first?.audioStreamBasicDescription
                let sourceChannels = Int(raw?.mChannelsPerFrame ?? 0)
                let studio = region.audio.studio ?? StudioSound()
                let mapped = studio.mapping != .automatic
                let preserveChannels = mapped || channels > 2
                let count = preserveChannels ? sourceChannels : channels
                guard (1...8).contains(count), !region.preserve || count <= 2,
                      !mapped || (studio.routes.count == count && studio.routes.allSatisfy { ($0.destination ?? 0) < channels }),
                      mapped || count <= channels else { throw Failure.format }
                let input = try Input(asset: asset, track: tracks[index], start: start,
                                      rate: rate, channels: count)
                if !studio.bypass && region.audio.studio != nil {
                    input.rack = SoundRack(studio, rate: Int(rate))
                    input.rack?.alignModulation(at: first - region.frames.lowerBound)
                    if let insert = studio.insert, !insert.bypass {
                        input.insert = try StudioInsert(insert, rate: Int(rate), channels: count)
                    }
                }
                if mapped {
                    let anySolo = studio.routes.contains(where: \.solo)
                    for (index, route) in studio.routes.enumerated() {
                        var vector = SoundFrame.zero
                        let g = route.mute || (anySolo && !route.solo) ? 0 : Float(pow(10,route.gainDB/20))
                        if g == 0 { input.inputMask[index] = 0 }
                        if let angle = route.azimuth {
                            guard surround, let weights = route.surroundWeights(angle, channels: channels) else { throw Failure.format }
                            vector = weights * g
                        } else if let ch = route.destination { vector[ch] = g }
                        else if channels == 1 { vector[0] = g }
                        else {
                            vector[0] = g * Float(min(1,1-route.pan))
                            vector[1] = g * Float(min(1,1+route.pan))
                        }
                        input.routes.append(vector)
                    }
                }
                if region.effects || dialogue {
                    input.processor = Processor(region.audio, rate: rate)
                    for _ in 1..<max(1,(channels+1)/2) { input.processor?.others.append(Processor(region.audio, rate: rate)) }
                }
                if region.preserve {
                    guard let lower = region.sourceTime(at: tick(region.frames.lowerBound)) else { throw Failure.range }
                    let upper = region.tail?.sourceEnd ?? clip.sourceOut
                    input.pitch = try Pitch(rate: rate, first: (lower * multiplier + step - 1) / step, last: (upper * multiplier + step - 1) / step)
                }
                inputs[clip.id] = input
            }
            guard let input = inputs[clip.id] else { throw Failure.decode }
            let finalFrame = ((region.tail?.sourceEnd ?? clip.sourceOut) * multiplier - 1) / step
            // Pitch-preserved grains and ordinary interpolation use the
            // same source clock. Never read beyond the exclusive Out.
            let rides = region.audio.studio?.rides ?? []
            let blend = rides.first(where: { $0.control == .blend })
            var decoded = [SoundFrame]()
            decoded.reserveCapacity(Int(last-first))
            for frame in first..<last {
                var raw = SoundFrame.zero
                let frameTick = tick(frame)
                if frame >= region.frames.upperBound {
                    // Advance the delay lines with silence after the cut.
                } else if let pitch = input.pitch {
                    let local = frame - region.frames.lowerBound
                    let hop = local / pitch.hop
                    if pitch.current != hop {
                        let head = region.frames.lowerBound + hop * pitch.hop
                        guard let t = region.sourceTime(at: tick(head)) else { throw Failure.range }
                        let window = pitch.window(around: t * multiplier / step)
                        pitch.discard(before: window.lowerBound)
                        while pitch.next < window.upperBound {
                            while !input.finished && input.end <= pitch.next {
                                try Task.checkCancellation()
                                try input.consume(try await input.provider.next())
                            }
                            let a = input.value(pitch.next, 0)
                            let b = input.channels == 1 ? a : input.value(pitch.next, 1)
                            pitch.append(SIMD2(a, b))
                        }
                        pitch.synthesize(hop, desired: t * multiplier / step)
                    }
                    let pair = pitch.output[Int(local % pitch.hop)]
                    raw[0] = pair.x; raw[1] = pair.y
                } else {
                    guard let sourceTick = region.sourceTime(at: frameTick) else { throw Failure.range }
                    let subTick = sourceTick * multiplier + (frame * step % multiplier)
                    let left = min(finalFrame, subTick / step), fraction = Float(subTick % step) / Float(step)
                    let right = fraction == 0 ? left : min(left + 1, finalFrame)
                    while !input.finished && input.end <= right {
                        try Task.checkCancellation()
                        try input.consume(try await input.provider.next())
                    }
                    for c in 0..<input.channels {
                        let a = input.value(left, c), b = input.value(right, c)
                        raw[c] = a + (b-a)*fraction
                    }
                }
                // Mute/Solo must silence the input before cross-channel
                // processing (Stereo Width and external Audio Units).
                if !input.routes.isEmpty { raw *= input.inputMask }
                if let rack = input.rack {
                    let wet = rack.process(raw)
                    raw = blend.map { raw + (wet-raw)*Float($0.read(frameTick-clip.start)) } ?? wet
                }
                decoded.append(raw)
            }
            if let insert = input.insert { try insert.apply(&decoded,channels:input.channels) }
            for frame in first..<last {
                let slot = Int(frame-cursor), frameTick = tick(frame)
                var raw = decoded[Int(frame-first)]
                if !input.routes.isEmpty {
                    var mapped = SoundFrame.zero
                    for i in input.routes.indices { mapped += input.routes[i]*raw[i] }
                    raw = mapped
                } else if input.channels == 1 && channels > 1 {
                    if surround { raw[2] = raw[0]; raw[0] = 0 } else { raw[1] = raw[0] }
                }
                if let processor = input.processor {
                    for i in stride(from: 0, to: channels, by: 2) {
                        let processed = processor.apply(SIMD2(raw[i],i+1 < channels ? raw[i+1] : raw[i]), index: i/2)
                        raw[i] = processed.x; raw[i+1] = processed.y
                    }
                }
                // A short ramp suppresses clicks on control changes. Once
                // settled, use exactly the same gain as the offline writer.
                let gain = initial != target && slot < 128
                    ? initial + (target - initial) * (Float(slot + 1) / 128) : target
                // Only source-bound keyframes stop at Out. Crossfades need
                // real sequence time through the entire outgoing overlap.
                let envelope = region.envelope(at: min(frame, region.frames.upperBound-1), tick: frameTick)
                raw *= envelope
                raw[0] *= gain.x; raw[1] *= gain.y
                for c in 2..<max(2, channels) { raw[c] *= max(gain.x,gain.y) }
                for ride in rides {
                    let amount = ride.read(frameTick-clip.start)
                    switch ride.control {
                    case .level: raw *= amount <= -60 ? 0 : Float(pow(10,amount/20))
                    case .pan:
                        if channels > 1 {
                            raw[0] *= Float(min(1,1-amount))
                            raw[1] *= Float(min(1,1+amount))
                        }
                    case .blend: break
                    }
                }
                if dialogue, enabled, let processor = input.processor {
                    let peak = max(raw.max(), -raw.min())
                    let trigger = processor.trigger(SIMD2(peak,peak), remaining: region.frames.upperBound + region.decay - frame)
                    voice[slot] = max(voice[slot], trigger)
                } else if ducking && region.duckAmount > 0 {
                    raw *= 1 - voice[slot] * region.duckAmount
                }
                for c in 0..<channels {
                    let ix = slot*channels+c
                    if metering { stem[ix] += raw[c] }
                    if send && enabled {
                        if bus == nil { mix[ix] += raw[c] } else { routed[ix] += raw[c] }
                    }
                }
            }
            if let bus { buses[bus] = routed }
            if metering { stems[region.trackID] = stem }
            if last == region.frames.upperBound + region.decay || last == limit { inputs.removeValue(forKey: clip.id) }
        }
        if live { groupPeaks.removeAll(keepingCapacity:true) }
        // At this point mix contains Direct alone. Copy its send once,
        // then accumulate post-insert, post-fader sends before the master.
        var sends = [Float]()
        if let sharedFX {
            let amount = Float(sharedFX.config.direct)
            sends = mix.map { $0 * amount }
        }
        for bus in AudioGroup.allCases {
            let buffer = buses[bus], rack = groupFX[bus]
            guard buffer != nil || rack != nil else { continue }
            var meter: Float = 0
            let gain = Float(pow(10,(groups[bus]?.db ?? 0)/20))
            let send = Float(sharedFX?.config.sends[bus] ?? 0)
            for ix in stride(from: 0, to: mix.count, by: channels) {
                var value = SoundFrame.zero
                if let buffer { for c in 0..<channels { value[c] = buffer[ix+c] } }
                if let rack { value = rack.process(value) }
                for c in 0..<channels {
                    let sample = value[c]*gain
                    mix[ix+c] += sample
                    if send > 0 { sends[ix+c] += sample * send }
                    if live { meter = max(meter,abs(sample)) }
                }
            }
            if live { groupPeaks[bus] = meter }
        }
        if let sharedFX {
            let gain = Float(pow(10,sharedFX.config.db/20))
            let isolated = wave?.isFXReturn == true
            for ix in stride(from:0,to:mix.count,by:channels) {
                var input = SoundFrame.zero
                for c in 0..<channels { input[c] = sends[ix+c] }
                let wet = sharedFX.rack.process(input) * gain
                for c in 0..<channels {
                    if isolated { mix[ix+c] = wet[c] }
                    else { mix[ix+c] += wet[c] }
                }
            }
        }
        if live {
            // Sum overlapping clip tails first. The bus processor below only
            // affects the master, never the post-fader L/R track readings.
            trackChannelPeaks = stems.mapValues { stem in
                var values = [Float](repeating: 0, count: channels)
                for i in stem.indices {
                    let channel = i % channels
                    values[channel] = max(values[channel], abs(stem[i]))
                }
                return values
            }
        }
        guard mix.allSatisfy(\.isFinite) else { throw Failure.decode }
        if master != nil {
            master?.process(&mix, channels: channels)
            guard mix.allSatisfy(\.isFinite) else { throw Failure.decode }
        }
        cursor = stop
        return mix
    }

    func nextBuffer(offsetFrames: Int64 = 0, liveMix: Faders? = nil) async throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let pts = CMTime(value: max(0, cursor - origin) + offsetFrames, timescale: rate)
        guard var pcm = try await nextSamples(liveMix: liveMix) else { return nil }
        let count = pcm.count/channels
        if live && channels > 2 {
            var stereo = [Float](repeating: 0, count: count*2)
            for i in 0..<count {
                let p = i*channels
                for c in 0..<2 {
                    var value = pcm[p+c]
                    if surround {
                        value += (pcm[p+2] + pcm[p+4+c]) * 0.70710678
                        if channels == 8 { value += pcm[p+6+c] * 0.70710678 }
                    } else {
                        for other in stride(from: 2+c, to: channels, by: 2) { value += pcm[p+other] }
                    }
                    stereo[2*i+c] = value / (surround ? (channels == 6 ? 2.414214 : 3.121321) : Float((channels+1)/2))
                }
            }
            pcm = stereo
        }
        let block = try CMBlockBuffer(length: pcm.count * MemoryLayout<Float>.size)
        let copied = pcm.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: $0.count)
        }
        var sample: CMSampleBuffer?
        guard copied == noErr, CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: pts, packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
              let sample else { throw Failure.buffer }
        return CMReadySampleBuffer(unsafeBuffer: sample)
    }

    /// One decoder per active occurrence. The previous buffer covers linear
    /// interpolation at the boundary, including repeated fractional positions.
    private final class Input {
        struct Chunk {
            let start: Int64
            let data: [Float]
        }
        var pitch: Pitch?
        var rack: SoundRack?
        var insert: StudioInsert?
        var routes = [SoundFrame]()
        var inputMask = SoundFrame(repeating: 1)
        var processor: Processor?
        let reader: AVAssetReader
        let provider: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        let rate: Int32
        let channels: Int
        private var previous: Chunk?
        private var current: Chunk?
        private(set) var end: Int64 = 0
        private(set) var finished = false

        init(asset: AVAsset, track: AVAssetTrack, start: Int64, rate: Int32, channels: Int) throws {
            self.rate = rate
            self.channels = channels
            reader = try AVAssetReader(asset: asset)
            // AVAssetReader can preserve AIFF byte order while converting to Float32.
            // Raw blocks copied into Swift arrays must match Apple silicon.
            let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
            ])
            guard reader.canAdd(pcm) else { throw Failure.format }
            reader.timeRange = CMTimeRange(start: CMTime(value: start, timescale: rate), duration: .positiveInfinity)
            provider = reader.outputProvider(for: pcm)
            try reader.start()
        }

        deinit { reader.cancelReading() }

        func consume(_ buffer: CMReadySampleBuffer<CMSampleBuffer.DynamicContent>?) throws {
            guard let buffer else {
                guard reader.status == .completed else { throw reader.error ?? Failure.decode }
                finished = true
                return
            }
            guard buffer.sampleCount > 0 else { return }
            let timestamp = buffer.presentationTimeStamp.convertScale(rate, method: .default)
            guard timestamp.isNumeric, buffer.sampleCount <= 1_048_576,
                  timestamp.value <= Int64.max - Int64(buffer.sampleCount) else { throw Failure.decode }
            let size = buffer.sampleCount * channels
            var data = [Float](repeating: 0, count: size)
            let copied = buffer.withUnsafeSampleBuffer { sample in
                guard let block = sample.dataBuffer, let description = sample.formatDescription?.audioStreamBasicDescription,
                      description.mSampleRate == Double(rate), description.mChannelsPerFrame == channels,
                      description.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                      description.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
                      block.dataLength == size * MemoryLayout<Float>.size else { return false }
                return data.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) == noErr
                }
            }
            guard copied else { throw Failure.decode }
            previous = current
            current = Chunk(start: timestamp.value, data: data)
            end = timestamp.value + Int64(buffer.sampleCount)
        }

        func value(_ frame: Int64, _ channel: Int) -> Float {
            guard let current else { return 0 }
            let chunk = frame >= current.start ? current : previous
            guard let chunk, frame >= chunk.start, frame < chunk.start + Int64(chunk.data.count / channels)
            else { return 0 } // The audio track can start late, finish early, or have a timestamp gap.
            return chunk.data[Int(frame - chunk.start) * channels + channel]
        }
    }
}

private extension NLEAudioMixer {
    /// Per-occurrence state. Stereo detector linking keeps the image stable.
    /// The two shelves split at 180 Hz / 5 kHz. A soft gate precedes RMS
    /// levelling, then the clip/track faders, fades and dialogue sidechain.
    final class Processor {
        let bass, treble, lowStep, highStep: Double
        let floor, target, levelStep, gateStep: Double
        let dialogueAttack, dialogueRelease, tailFrames: Float
        var others = [Processor]()
        var low = SIMD2<Double>.zero
        var high = SIMD2<Double>.zero
        var gatePower = 0.0
        var power = 0.0
        var dialogue: Float = 0

        init(_ settings: NLEAudioSettings, rate: Int32) {
            let hz = Double(rate)
            lowStep = 1 - exp(-2 * Double.pi * 180 / hz)
            highStep = 1 - exp(-2 * Double.pi * 5000 / hz)
            bass = pow(10, settings.lowDB/20) - 1
            treble = pow(10, settings.highDB/20) - 1
            floor = settings.noiseReduction ? pow(10, settings.noiseFloorDB/20) : 0
            target = settings.autoLevel ? pow(10, settings.targetDB/20) : 0
            power = target * target
            levelStep = 1 - exp(-1 / (0.035 * hz))
            gateStep = 1 - exp(-1 / (0.008 * hz))
            dialogueAttack = Float(1 - exp(-1 / (0.004 * hz)))
            dialogueRelease = Float(1 - exp(-1 / (0.05 * hz)))
            tailFrames = Float(hz * 0.02)
        }

        func apply(_ pair: SIMD2<Float>, index: Int = 0) -> SIMD2<Float> {
            if index > 0 { return others[index-1].apply(pair) }
            let raw = SIMD2<Double>(pair)
            var result = raw
            if bass != 0 {
                low += (raw - low) * lowStep
                result += low * bass
            }
            if treble != 0 {
                high += (raw - high) * highStep
                result += (raw - high) * treble
            }
            if floor > 0 || target > 0 {
                let energy = (result.x * result.x + result.y * result.y) * 0.5
                if floor > 0 {
                    gatePower += (energy - gatePower) * gateStep
                    let open = min(1, max(0, (sqrt(max(0, gatePower))/floor - 0.5)/1.5))
                    result *= 0.1 + 0.9 * open * open * (3 - 2*open)
                }
                if target > 0 {
                    power += (energy - power) * levelStep
                    result *= min(4, max(0.125, target/sqrt(max(1e-12, power))))
                }
            }
            return SIMD2<Float>(result)
        }

        func trigger(_ pair: SIMD2<Float>, remaining: Int64) -> Float {
            let on: Float = max(abs(pair.x), abs(pair.y)) > 0.01585 ? 1 : 0
            dialogue += (on - dialogue) * (on > dialogue ? dialogueAttack : dialogueRelease)
            return dialogue * min(1, Float(remaining - 1) / tailFrames)
        }
    }
}

private extension NLEAudioMixer {
    /// Waveform-similarity overlap-add. A single stereo correlation chooses
    /// both channels' alignment. Only two 20 ms grains and a ±10 ms search
    /// neighbourhood are needed. Re-anchor once per second so a bounded
    /// preroll can reproduce any excerpt without decoding from source zero.
    final class Pitch {
        let first, last, hop, radius: Int64
        private(set) var current: Int64 = -1
        private(set) var output = [SIMD2<Float>]()
        private var samples = [SIMD2<Float>]()
        private var overlap = [SIMD2<Float>]()
        private var start: Int64
        var next: Int64 { start + Int64(samples.count) }

        init(rate: Int32, first: Int64, last: Int64) throws {
            self.first = first
            self.last = last
            start = first
            hop = min(Int64(rate) / 50, (last - first) / 2)
            guard hop >= 64 else { throw SpeedFailure.short }
            radius = hop / 2
            samples.reserveCapacity(Int(hop * 3))
            output = Array(repeating: .zero, count: Int(hop))
            overlap = output
        }

        func window(around t: Int64) -> Range<Int64> {
            let ideal = max(first, min(last - 2*hop, t))
            return max(first, ideal - radius)..<min(last, ideal + radius + 2*hop)
        }

        func discard(before t: Int64) {
            samples.removeFirst(min(samples.count, max(0, Int(t - start))))
            start = t
        }

        func append(_ pair: SIMD2<Float>) { samples.append(pair) }

        func synthesize(_ index: Int64, desired: Int64) {
            let n = Int(hop)
            let maximum = samples.count - 2*n
            let ideal = max(0, min(maximum, Int(desired - start)))
            var best = ideal
            if current >= 0 && !index.isMultiple(of: 50) {
                var score = Double.infinity
                func compare(_ offset: Int) {
                    var error: Float = 0, power: Float = 0
                    for i in stride(from: 0, to: n, by: 6) {
                        let a = overlap[i], b = samples[offset+i], d = a - b
                        error += d.x*d.x + d.y*d.y
                        power += a.x*a.x + a.y*a.y + b.x*b.x + b.y*b.y
                    }
                    // Nearest candidate wins ties on periodic or silent input.
                    let cost = Double(error / max(1e-12, power)) + abs(Double(offset - ideal)) * 0.000001
                    if cost < score { score = cost; best = offset }
                }
                compare(ideal)
                for i in stride(from: 0, through: maximum, by: 4) { compare(i) }
                let centre = best
                for i in max(0, centre-4)...min(maximum, centre+4) { compare(i) }
            }
            for i in 0..<n {
                let u = current < 0 ? 1 : Float(i)/Float(n-1)
                output[i] = overlap[i] * (1 - u) + samples[best+i] * u
                overlap[i] = samples[best+i+n]
            }
            current = index
        }
    }
}

extension NLEAudioMixer {
    /// Transposed direct form II with independent state for left and right.
    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = SIMD8<Double>.zero
        var z2 = SIMD8<Double>.zero

        mutating func process(_ pair: SIMD8<Double>) -> SIMD8<Double> {
            let y = pair * b0 + z1
            z1 = pair * b1 - y * a1 + z2
            z2 = pair * b2 - y * a2
            return y
        }

        static func peak(hz: Double, gain: Double, rate: Int) -> Self {
            let w = 2 * Double.pi * hz / Double(rate)
            let alpha = sin(w) / 1.6
            let a = pow(10, gain / 40)
            let denominator = 1 + alpha / a
            let pole = -2 * cos(w) / denominator
            return Self(b0: (1 + alpha * a) / denominator, b1: pole, b2: (1 - alpha * a) / denominator,
                        a1: pole, a2: (1 - alpha / a) / denominator)
        }

        static func highPass(hz: Double, q: Double, rate: Int, weighting: Bool = false) -> Self {
            let k = tan(Double.pi * hz / Double(rate))
            let denominator = 1 + k / q + k * k
            let b = weighting ? 1 : 1 / denominator
            return Self(b0: b, b1: -2 * b, b2: b, a1: 2 * (k * k - 1) / denominator,
                        a2: (1 - k / q + k * k) / denominator)
        }

        static func kShelf(rate: Int) -> Self {
            let k = tan(Double.pi * 1681.9744509555 / Double(rate))
            let v = pow(10.0, 3.99984385397 / 20)
            let p = k / 0.70717523695542
            let middle = pow(v, 0.499666774155) * p
            let denominator = 1 + p + k * k
            return Self(b0: (v + middle + k * k) / denominator, b1: 2 * (k * k - v) / denominator,
                        b2: (v - middle + k * k) / denominator, a1: 2 * (k * k - 1) / denominator,
                        a2: (1 - p + k * k) / denominator)
        }
    }

    /// The same state machine runs after summing the tracks for preview, analysis
    /// and export. Stereo-linked gains preserve the image. No lookahead latency.
    private struct MasterProcessor {
        var filters = [Biquad]()
        let attack, release, threshold, slope, trim, ceiling, recovery: Double
        var envelope = 0.0
        var limiting = 1.0
        var reduction = 0.0

        init(_ value: NLEMastering, rate: Int) {
            if value.lowCut { filters.append(.highPass(hz: 80, q: 0.707, rate: rate)) }
            for (f, gain) in [(120.0, value.bassDB), (2500, value.presenceDB), (9000, value.airDB)] where gain != 0 {
                filters.append(.peak(hz: f, gain: gain, rate: rate))
            }
            attack = 1 - exp(-1000 / (value.attackMS * Double(rate)))
            release = 1 - exp(-1000 / (value.releaseMS * Double(rate)))
            threshold = pow(10, value.thresholdDB / 20)
            slope = value.compressor ? 1 / value.ratio - 1 : 0
            trim = pow(10, value.trimDB / 20)
            // Every phase of the interpolator is bounded by the sample peak
            // times the L1 norm of its kernel. This trades headroom for
            // a guaranteed bound on our estimate without adding latency.
            let headroom = value.truePeakGuard == true ? AudioPeakMeter.kernelBound : 1
            ceiling = value.limiter ? pow(10, value.ceilingDB / 20) / headroom : 0
            recovery = 1 - exp(-1 / (0.080 * Double(rate)))
        }

        mutating func process(_ samples: inout [Float], channels: Int) {
            var minimum = 1.0
            for i in stride(from: 0, to: samples.count, by: channels) {
                var pair = SIMD8<Double>.zero
                for c in 0..<channels { pair[c] = Double(samples[i+c]) }
                for j in filters.indices { pair = filters[j].process(pair) }
                let peak = max(pair.max(), -pair.min())
                var gain = trim
                if slope != 0 {
                    envelope += (peak - envelope) * (peak > envelope ? attack : release)
                    if envelope > threshold { gain *= pow(envelope / threshold, slope) }
                }
                if ceiling > 0 {
                    let allowed = peak * gain > ceiling ? ceiling / (peak * gain) : 1
                    limiting = min(allowed, limiting + (1 - limiting) * recovery)
                    gain *= limiting
                }
                minimum = min(minimum,gain/trim)
                for c in 0..<channels { samples[i+c] = Float(pair[c] * gain) }
            }
            reduction = -20*log10(max(minimum,0.000001))
        }
    }

    struct Loudness: Sendable {
        let integratedLUFS: Double?
        let samplePeakDB: Double?
        let frames: Int64
        var truePeakDB: Double?
        var momentaryMax: Double?
        var shortMax: Double?
        var rangeLU: Double?

        /// Static gain is bounded by the maximum sample peak and trim range.
        /// After limiting, a new pass is needed to verify the resulting loudness.
        func normalizedTrim(target: Double, bus: NLEMastering) -> Double? {
            guard let loudness = integratedLUFS, let peak = truePeakDB ?? samplePeakDB,
                  target.isFinite, !bus.bypass, bus.valid else { return nil }
            let headroom = (bus.limiter ? bus.ceilingDB : -1) - peak
            return min(24, max(-24, bus.trimDB + min(target - loudness, headroom)))
        }
    }

    /// K-weighted channel energy in 400 ms windows at 100 ms hops. Integrated
    /// loudness uses an absolute -70 LUFS gate and a second relative -10 LU gate.
    /// The highest PCM sample is reported separately from perceived loudness.
    func measure() async throws -> Loudness {
        var shelf = Biquad.kShelf(rate: Int(rate))
        var highPass = Biquad.highPass(hz: 38.135470876, q: 0.5003270373238773, rate: Int(rate), weighting: true)
        let hop = Int(rate) / 10
        var energy = [Double](repeating: 0, count: 30)
        var peakMeter = AudioPeakMeter()
        var short = [Double]()
        var windows = [Double]()
        let absolute = pow(10.0, (-70 + 0.691) / 10)
        var peak = 0.0
        var count: Int64 = 0
        var slot = 0
        var untilHop = hop
        while let block = try await nextSamples() {
            try Task.checkCancellation()
            for i in stride(from: 0, to: block.count, by: channels) {
                var x = SIMD8<Double>.zero
                for c in 0..<channels { x[c] = Double(block[i+c]) }
                peak = max(peak, x.max(), -x.min())
                peakMeter.add(x)
                let y = highPass.process(shelf.process(x))
                for c in 0..<channels {
                    let weight: Double = !surround ? 1 : c == 3 ? 0 : c > 3 ? 1.41 : 1
                    energy[slot] += weight*y[c]*y[c]
                }
                count += 1
                untilHop -= 1
                if untilHop == 0 {
                    if count >= hop * 4 {
                        let mean = (0..<4).reduce(0.0) { $0 + energy[(slot+30-$1)%30] } / Double(hop*4)
                        if count >= hop * 30 {
                            let s = energy.reduce(0,+) / Double(hop*30)
                            if s >= absolute { short.append(s) }
                        }
                        if mean >= absolute { windows.append(mean) }
                    }
                    slot = (slot + 1) % energy.count
                    energy[slot] = 0
                    untilHop = hop
                }
            }
        }
        var integrated: Double?
        if !windows.isEmpty {
            let relative = windows.reduce(0, +) / Double(windows.count) / 10
            var sum = 0.0
            var valid = 0
            for window in windows where window >= relative { sum += window; valid += 1 }
            if valid > 0 { integrated = -0.691 + 10 * log10(sum / Double(valid)) }
        }
        for _ in 0..<12 { peakMeter.add(.zero) }
        let threshold = short.reduce(0,+) / Double(max(1,short.count)) / 100
        let valid = short.filter { $0 >= threshold }.sorted()
        let range = valid.count > 1 ? 10*log10(valid[Int(Double(valid.count-1)*0.95)] / valid[(valid.count-1)/10]) : nil
        return Loudness(integratedLUFS: integrated, samplePeakDB: peak > 0 ? 20 * log10(peak) : nil, frames: count,
                        truePeakDB: peakMeter.db, momentaryMax: windows.max().map { -0.691 + 10*log10($0) },
                        shortMax: short.max().map { -0.691 + 10*log10($0) }, rangeLU: range)
    }
}
