// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine

/// Editor-only transport. Each loaded revision owns its own decode cursors.
/// Explicit ranges keep the supplied order, including intentional overlaps.
@MainActor final class NLEPlayback: ObservableObject {
    @Published private(set) var blended77 = false
    @Published private(set) var frame: CGImage?
    // Seeking moves the playhead before the new decode has arrived. Scopes
    // and effect samples may only use the image at its actual presentation time.
    private(set) var frameTick: Int64?
    @Published private(set) var position: Int64 = 0
    @Published private(set) var playing = false
    @Published private(set) var error: String?
    @Published private(set) var activeProxyIDs = Set<UUID>()
    #if NLE_PICTURE_TEST
    var didDeliver: ((Int64, Int64) -> Void)?
    #endif
    // Only the independent HLG monitor requests extended-range pictures.
    var referenceHLG = false
    var muted = false { didSet { session?.renderer?.isMuted = muted } }
    private(set) var audioThrough: Int64?
    private(set) var groupPeaks = [AudioGroup:Float]()
    private(set) var gainReduction = 0.0
    private(set) var channelPeaks: [Float] = []
    private(set) var trackChannelPeaks = [UUID: [Float]]()
    var trackPeaks: [UUID: Float] { trackChannelPeaks.mapValues { $0.max() ?? 0 } }
    private var previewOffline = Set<UUID>()
    private var loadedProxies = [UUID: NLESource]()
    private var faders: NLEAudioMixer.Faders?
    private(set) var overloaded = false
    private var project: NLEProject?
    private var picture: NLEPicture?
    // A desk change pauses the transport while the first still is decoding.
    // Only a new seek, playback or unloading the media supersedes that still.
    private var stillTask: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var session: Session?
    private var reachedEnd = false
    private var mediaID = UUID()
    private var playRate = 1.0

    isolated deinit { stillTask?.cancel(); task?.cancel(); session?.stop() }

    func load(_ project: NLEProject, sequenceID: UUID, at tick: Int64,
              proxies: [UUID: NLESource] = [:], previewOffline: Set<UUID> = []) {
        unload(at: tick)
        self.previewOffline = previewOffline
        do {
            let view = try NLEPicture(project, sequenceID: sequenceID, proxies: proxies, previewOffline: previewOffline)
            picture = view
            loadedProxies = proxies
            faders = NLEAudioMixer.Faders(view.sequence)
            activeProxyIDs = view.sequence.settings.isHLG ? [] : Set(proxies.keys)
            self.project = project
            seek(tick)
        } catch { self.error = error.localizedDescription }
    }

    /// Only a pure fader change may reuse the loaded media and timebase.
    /// This also covers Undo/Redo. Never mask a structural edit, source
    /// replacement, proxy toggle or an intentional seek behind this shortcut.
    func updateMixOnly(_ next: NLEProject, sequenceID: UUID, proxies: [UUID: NLESource]) -> Bool {
        guard var prior = project, error == nil, picture?.sequence.id == sequenceID,
              proxies == loadedProxies, prior != next,
              let i = prior.sequences.firstIndex(where: { $0.id == sequenceID }),
              next.sequences.indices.contains(i) else { return false }
        let sequence = next.sequences[i]
        guard prior.sequences[i].tracks.count == sequence.tracks.count else { return false }
        for (index, track) in sequence.tracks.enumerated() where track.kind == .audio {
            prior.sequences[i].tracks[index].gain = track.gain
            prior.sequences[i].tracks[index].pan = track.pan
            prior.sequences[i].tracks[index].muted = track.muted
            prior.sequences[i].tracks[index].solo = track.solo
        }
        guard prior == next else { return false }
        project = next
        useMix(sequence)
        return true
    }

    /// The inspector may audition a temporary mix, but it never changes the
    /// saved project, undo stack or an export already in progress.
    func useMix(_ sequence: NLESequence) {
        guard picture?.sequence.id == sequence.id else { return }
        faders = NLEAudioMixer.Faders(sequence)
    }

    func audition(_ id: UUID, level: Double, pan: Double) {
        guard level >= 0, Float(level).isFinite, (-1...1).contains(pan) else { return }
        faders?.strips[id]?.level = level
        faders?.strips[id]?.pan = pan
    }

    func beginScrub(in span: Range<Int64>? = nil, step: Int64 = 1, loop: Bool = false,
                    valid: @escaping () -> Bool = { true }) -> PreviewScrub? {
        guard let picture, valid(), step > 0 else { return nil }
        let length = picture.sequence.duration
        let bounds = span ?? 0..<length
        guard bounds.lowerBound >= 0, bounds.upperBound <= length, !bounds.isEmpty else { return nil }
        let id = mediaID, rate = playRate, resume = playing && span == nil
        var waiting = false
        return PreviewScrub.frames(position,in:bounds,move:{ [weak self] tick, final in
            guard let self, self.mediaID == id, valid() else { return }
            // Avoid cancelling every decode when events arrive faster than frames.
            if !final && waiting && self.frameTick == nil && self.error == nil { return }
            waiting = true
            self.seek(bounds.lowerBound + (tick - bounds.lowerBound) / step * step)
        },end:{ [weak self] allow in
            guard let self, self.mediaID == id, allow, resume, valid() else { return }
            self.play(rate:rate,loop:loop)
        })
    }

    func seek(_ tick: Int64) {
        pause()
        guard let picture else { return }
        let time = min(max(0, tick), picture.sequence.duration - 1)
        reachedEnd = false
        error = nil
        frameTick = nil
        position = time
        stillTask?.cancel()
        stillTask = Task { [weak self] in
            do {
                let image = try await picture.outputFrame(at: time, reference: self?.referenceHLG == true)
                let fallback = await picture.flowFallback77
                try Task.checkCancellation()
                if self?.blended77 != fallback { self?.blended77 = fallback }
                self?.frameTick = time
                self?.frame = image
            } catch {
                if !Task.isCancelled {
                    self?.frame = nil
                    self?.error = error.localizedDescription
                }
            }
        }
    }

    func pause() {
        task?.cancel()
        task = nil
        session?.stop()
        session = nil
        playing = false
    }

    func shutdown() { unload(at: 0) }

    /// The logical cursor survives a source check, including a save during the check.
    func unload(at tick: Int64) {
        mediaID = UUID()
        stillTask?.cancel()
        stillTask = nil
        pause()
        previewOffline = []
        audioThrough = nil
        channelPeaks = []
        trackChannelPeaks = [:]
        groupPeaks = [:]
        gainReduction = 0
        loadedProxies = [:]
        faders = nil
        picture = nil
        activeProxyIDs = []
        project = nil
        frameTick = nil
        frame = nil
        position = max(0, tick)
        reachedEnd = false
        error = nil
    }

    func play(rate: Double = 1, ranges: [Range<Int64>] = [], loop: Bool = false) {
        pause()
        guard let picture, let project, rate != 0 else { return }
        let length = picture.sequence.duration
        guard rate.isFinite, (0.1...8).contains(abs(rate)),
              ranges.allSatisfy({ !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= length })
        else { error = "Choose a valid playback speed and non-empty ranges inside the sequence."; return }

        stillTask?.cancel()
        stillTask = nil
        playRate = rate
        let all = ranges.isEmpty ? [0..<length] : (rate > 0 ? ranges : ranges.reversed())
        var initial = all
        if ranges.isEmpty && !reachedEnd {
            if rate > 0 { initial = [position..<length] }
            else if position > 0 { initial = [0..<(position + 1)] }
        }
        reachedEnd = false
        trackChannelPeaks = [:]
        groupPeaks = [:]
        gainReduction = 0
        channelPeaks = []
        playing = true
        overloaded = false
        error = nil
        audioThrough = nil
        task = Task { [weak self] in
            do {
                var intervals = initial
                repeat {
                    for range in intervals {
                        try Task.checkCancellation()
                        guard self != nil else { return }
                        let segment = Session(owner: self, project: project, picture: picture, range: range, rate: rate)
                        self?.session = segment
                        try await segment.run()
                        try Task.checkCancellation()
                        self?.session = nil
                    }
                    intervals = all
                } while loop
                self?.reachedEnd = true
                self?.playing = false
            } catch {
                if !Task.isCancelled {
                    self?.session = nil
                    self?.error = error.localizedDescription
                    self?.playing = false
                }
            }
        }
    }

    /// The clock starts only after the first image and audio preroll are ready.
    /// Reverse playback steps on the same frame grid without reverse audio.
    @MainActor private final class Session {
        weak var owner: NLEPlayback?
        let project: NLEProject
        let picture: NLEPicture
        let range: Range<Int64>
        let rate: Double
        let clock = AVSampleBufferRenderSynchronizer()
        private var meters: [(tick: Int64, peaks: [Float], tracks: [UUID: [Float]], groups: [AudioGroup:Float], reduction: Double)] = []
        var renderer: AVSampleBufferAudioRenderer?
        private var receiver: AVSampleBufferAudioRenderer.Receiver?
        private var sound: Task<Void, Never>?
        private var soundError: Error?

        init(owner: NLEPlayback?, project: NLEProject, picture: NLEPicture, range: Range<Int64>, rate: Double) {
            self.owner = owner
            self.project = project
            self.picture = picture
            self.range = range
            self.rate = rate
            clock.delaysRateChangeUntilHasSufficientMediaData = false
            clock.setRate(0, time: .zero)
        }

        func stop() {
            sound?.cancel()
            sound = nil
            clock.setRate(0, time: .zero)
            receiver?.flush()
        }

        private func audio() async throws {
            let sequence = picture.sequence
            guard rate > 0, sequence.tracks.contains(where: { $0.kind == .audio && !$0.clips.isEmpty })
            else { return }
            guard let offline = owner?.previewOffline else { throw CancellationError() }
            let mixer = try NLEAudioMixer(project: project, sequence: sequence, range: range,
                                          live: true, previewOffline: offline)
            let renderer = AVSampleBufferAudioRenderer()
            renderer.isMuted = owner?.muted ?? true
            self.renderer = renderer
            let receiver = clock.sampleBufferReceiver(adding: renderer)
            self.receiver = receiver
            // Bound queued PCM by the synchronizer clock, not the receiver's
            // capacity. A long renderer queue would make fader changes inaudible
            // until seconds after the gesture. Keep ~64 ms of wall-clock lead.
            let lookahead = Int64(0.064 * rate * Double(NLETime.scale))
            var queued: Int64 = 0
            func enqueue(_ immediate: Bool) async throws -> Bool {
                if !immediate && queued > lookahead { try await wait(until: queued - lookahead) }
                guard let next = try await mixer.nextBuffer(liveMix: owner?.faders) else { return false }
                try Task.checkCancellation()
                let result = immediate ? receiver.enqueueImmediately(next) : try await receiver.enqueue(next)
                try Task.checkCancellation()
                switch result {
                case .enqueued, .enqueuedWithSuggestedFlush:
                    let start = next.presentationTimeStamp.convertScale(CMTimeScale(NLETime.scale), method: .default).value
                    let peak = await mixer.peaks
                    let tracks = await mixer.trackChannelPeaks
                    try Task.checkCancellation()
                    let groups = await mixer.groupPeaks
                    let reduction = await mixer.reductionDB
                    meters.append((range.lowerBound + start, peak, tracks, groups, reduction))
                    if meters.count > 512 { meters.removeFirst(128) }
                    let end = CMTimeAdd(next.presentationTimeStamp, next.duration)
                    if end.isNumeric {
                        let through = end.convertScale(CMTimeScale(NLETime.scale), method: .default).value
                        queued = through
                        owner?.audioThrough = range.lowerBound + min(through, range.upperBound - range.lowerBound)
                    }
                    return true
                default: throw NLEAudioMixer.Failure.buffer
                }
            }
            for _ in 0..<6 {
                if try await !enqueue(true) { return }
            }
            sound = Task { [weak self] in
                do { while try await enqueue(false) {} }
                catch { if !Task.isCancelled { self?.soundError = error } }
            }
        }

        private func elapsed() throws -> Int64 {
            try Task.checkCancellation()
            if let soundError { throw soundError }
            let now = clock.currentTime().convertScale(CMTimeScale(NLETime.scale), method: .roundTowardZero)
            guard now.isNumeric else { throw NLEPicture.Failure.output }
            return max(0, now.value)
        }

        private func wait(until target: Int64) async throws {
            // The audio timebase starts asynchronously and can stall during
            // preroll. A single wall-clock sleep could deliver pictures early.
            let deadline = ContinuousClock.now + .seconds(3 + Double(max(0, target - (try elapsed()))) /
                                                         Double(NLETime.scale) / abs(rate))
            while true {
                let remaining = target - (try elapsed())
                guard remaining > 0 else { return }
                guard ContinuousClock.now < deadline else { throw NLEPicture.Failure.output }
                let seconds = Double(remaining) / Double(NLETime.scale) / abs(rate)
                try await Task.sleep(for: .seconds(max(seconds, 0.0005)), tolerance: .microseconds(250))
            }
        }

        func run() async throws {
            defer { stop() }
            guard owner != nil else { return }
            let step = picture.frameTicks
            let length = range.upperBound - range.lowerBound
            let last = (length - 1) / step
            var index: Int64 = 0
            while index <= last {
                try Task.checkCancellation()
                let tick = range.lowerBound + (rate > 0 ? index : last - index) * step
                let image = try await picture.outputFrame(at: tick, reference: owner?.referenceHLG == true)
                let fallback = await picture.flowFallback77
                try Task.checkCancellation()
                if index == 0 {
                    try await audio()
                    try Task.checkCancellation()
                    clock.setRate(Float(abs(rate)), time: .zero)
                    try await wait(until: 1)
                } else {
                    try await wait(until: index * step)
                }
                try Task.checkCancellation()
                if owner?.blended77 != fallback { owner?.blended77 = fallback }
                owner?.frameTick = tick
                owner?.frame = image
                var peaks = [Float](repeating: 0, count: picture.sequence.settings.channels)
                var trackPeaks = [UUID: [Float]]()
                var groups = [AudioGroup:Float]()
                var reduction = 0.0
                while let entry = meters.first, entry.tick <= tick {
                    groups.merge(entry.groups,uniquingKeysWith:max)
                    reduction = max(reduction,entry.reduction)
                    for (id, value) in entry.tracks {
                        for ch in value.indices {
                            let old = trackPeaks[id]?[ch] ?? 0
                            trackPeaks[id, default: value][ch] = max(old, value[ch])
                        }
                    }
                    for ch in peaks.indices where ch < entry.peaks.count {
                        peaks[ch] = max(peaks[ch], entry.peaks[ch])
                    }
                    meters.removeFirst()
                }
                owner?.groupPeaks = groups
                owner?.gainReduction = reduction
                owner?.channelPeaks = peaks
                owner?.trackChannelPeaks = trackPeaks
                if peaks.contains(where: { $0 > 1 }) { owner?.overloaded = true }
                owner?.position = tick
                #if NLE_PICTURE_TEST
                owner?.didDeliver?(tick, try elapsed())
                #endif
                // Drop accumulated preview backlog rather than stretching sound.
                index = max(index + 1, min(last + 1, try elapsed() / step))
            }
            try await wait(until: length)
        }
    }
}
