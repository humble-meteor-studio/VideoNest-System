// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Combine

extension SequenceAssembly {
    static func masterClip(_ input: NLECameraAngle, duration: Int64, in project: NLEProject) throws -> NLEClip {
        guard let source = project.sources.first(where: { $0.id == input.id }), source.isStill != true,
              input.supported else {
            throw Issue("Choose an available sound master and check its offset.")
        }
        let start = max(0, input.offset), sourceIn = input.local(max(0,input.offset))
        let length = min(input.aligned(source.duration), duration) - start
        guard length > 0 else { throw Issue("The sound master does not overlap camera A.") }
        return NLEClip(sourceID: input.id, start: start, sourceIn: sourceIn, sourceOut: min(source.duration, input.local(start + length)), duration: length)
    }

    /// The original clock can jump between quotes. Preserve those boundaries
    /// when rolling a camera cut. Sound and all other tracks stay untouched.
    static func rollCamera(_ project: inout NLEProject, index: Int, at cut: Int64, by delta: Int64) throws {
        var seq = project.sequences[index]
        guard let angles = seq.cameraAngles, let step = seq.settings.frameDuration, step > 0,
              delta == step || delta == -step,
              let row = seq.tracks.firstIndex(where: { $0.clips.contains { $0.angleCut == true } }),
              !seq.tracks[row].locked, seq.tracks[row].kind == .video,
              let a = seq.tracks[row].clips.firstIndex(where: { $0.end == cut && $0.angleCut == true }),
              let b = seq.tracks[row].clips.firstIndex(where: { $0.start == cut && $0.angleCut == true })
        else { throw Issue("Choose a camera cut on an unlocked track.") }
        let left = seq.tracks[row].clips[a], right = seq.tracks[row].clips[b]
        func origin(_ clip: NLEClip) throws -> Int128 {
            var clean = NLEClip(id: clip.id, sourceID: clip.sourceID, start: clip.start,
                                sourceIn: clip.sourceIn, sourceOut: clip.sourceOut, duration: clip.duration)
            clean.angleCut = true
            clean.name = clip.name
            guard clip == clean, let angle = angles.first(where: { $0.id == clip.sourceID }),
                  angle.matches(clip), !seq.marks.contains(where: { $0.anchor == .clip(clip.id) }) else {
                throw Issue("Roll before adding clip effects, markers or retiming.")
            }
            return Int128(angle.aligned(clip.sourceIn)) - Int128(clip.start)
        }
        let clips = seq.tracks[row].clips
        let base = try origin(left)
        guard try abs(base - origin(right)) <= 3,
              let from = angles.first(where: { $0.id == left.sourceID }),
              let to = angles.first(where: { $0.id == right.sourceID }),
              from.key != to.key, let point = Int64(exactly: Int128(cut + delta) + base),
              left.duration > -delta, right.duration > delta, to.local(point) >= 0,
              let limit = project.sources.first(where: { $0.id == left.sourceID })?.duration,
              from.local(point) <= limit,
              !clips.contains(where: { $0.start == right.end && $0.transition != nil }) else {
            throw Issue("Cannot cross a quote boundary, transition or the end of a camera.")
        }
        seq.tracks[row].clips[a].sourceOut = from.local(point)
        seq.tracks[row].clips[a].duration += delta
        seq.tracks[row].clips[b].sourceIn = to.local(point)
        seq.tracks[row].clips[b].start += delta
        seq.tracks[row].clips[b].duration -= delta
        var next = project
        next.sequences[index] = seq
        try NLEDocument.validate(next)
        project = next
    }
}

struct CameraWindow: Equatable {
    var start: Int64
    var sourceIn: Int64
    var duration: Int64
    var sourceLength: Int64?
    var sourceID: UUID?
    var end: Int64 { start + duration }

    static func windows(for angle: NLECameraAngle, sequence: NLESequence, duration: Int64) throws -> [Self] {
        let shots = sequence.tracks.filter { $0.kind == .video }.flatMap(\.clips)
            .filter { $0.angleCut == true }.sorted { $0.start < $1.start }
        var result = [Self](), previous: Int64 = 0
        for shot in shots {
            guard shot.start >= previous,
                  (shot.ramp ?? 0) == 0, shot.reverse != true, shot.frozenAt == nil,
                  let original = sequence.cameraAngles?.first(where: { $0.id == shot.sourceID }), original.matches(shot) else {
                throw SequenceAssembly.Issue("Use a single camera track at normal speed for live switching.")
            }
            previous = shot.end
            let origin = original.aligned(shot.sourceIn)
            let lo = max(origin, angle.offset)
            let hi = min(origin + shot.duration, angle.aligned(duration))
            guard hi > lo else { continue }
            let start = shot.start + (lo - origin)
            let first = angle.local(lo)
            let length = min(duration, angle.local(hi)) - first
            guard length > 0 else { continue }
            if let last = result.last, last.end == start && abs(last.sourceIn + (last.sourceLength ?? last.duration) - first) <= 3 {
                result[result.count - 1].duration += hi - lo
                result[result.count - 1].sourceLength = first + length - last.sourceIn
            } else {
                result.append(Self(start: start, sourceIn: first, duration: hi - lo, sourceLength: length, sourceID: angle.id))
            }
        }
        return result
    }
}

/// All cameras share a host clock. One independent audio item plays the
/// original master continuously. Switching a camera never reloads a player.
@MainActor final class LiveMulticam: ObservableObject {
    struct Monitor {
        let player: AVPlayer
        let windows: [CameraWindow]
        let proxy: Bool
        let filename: String
        func available(at time: Int64) -> Bool {
            windows.contains { $0.start <= time && time < $0.end }
        }
    }

    @Published private(set) var screens = [UUID: Monitor]()
    @Published private(set) var issue = ""
    @Published private(set) var status = ""
    @Published private(set) var position: Int64 = 0
    @Published private(set) var playing = false
    @Published private(set) var ready = false
    @Published private(set) var drops: Int?
    @Published private(set) var draft: NLEProject? {
        didSet {
            changed = draft != initial
            shots = sequence?.tracks.flatMap(\.clips).filter { $0.angleCut == true }.sorted { $0.start < $1.start } ?? []
            boundaries = shots.dropFirst().map(\.start)
        }
    }
    @Published var preview: UUID?
    private var master: Monitor?
    private var initial: NLEProject?
    private var index = 0
    private var token = UUID()
    private var run: Task<Void, Never>?
    private var base: CMTime = .zero
    private var duration: Int64 = 0
    private var step: Int64 = 1
    private var monitors: [Monitor] { Array(screens.values) + [master].compactMap { $0 } }
    var sequence: NLESequence? { draft?.sequences[index] }
    private(set) var changed = false
    private(set) var shots = [NLEClip]()
    var active: UUID? {
        let id = shots.first { $0.start <= position && position < $0.end }?.sourceID
        return sequence?.cameraAngles?.first { $0.id == id }?.key
    }
    private(set) var boundaries = [Int64]()
    var nearest: Int64? { boundaries.min { abs(position - $0) < abs(position - $1) } }
    private func time(_ ticks: Int64) -> CMTime { .init(value: ticks, timescale: CMTimeScale(NLETime.scale)) }
    private var now: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    private var clock: Int64 {
        guard playing else { return position }
        return min(duration, max(position, (now - base).convertScale(CMTimeScale(NLETime.scale), method: .roundTowardZero).value))
    }

    private struct Input {
        let source: NLESource
        let windows: [CameraWindow]
        let proxy: Bool
    }

    private func makeMonitor(_ inputs: [Input], video: Bool) async throws -> Monitor {
        let type: AVMediaType = video ? .video : .audio
        let composition = AVMutableComposition()
        guard let output = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw SequenceAssembly.Issue("Could not create monitor.") }
        let scale = CMTimeScale(NLETime.scale)
        output.naturalTimeScale = scale
        var actual = [CameraWindow]()
        var tracks = [(asset: AVURLAsset, track: AVAssetTrack,bounds: CMTimeRange)]()
        // AVAssetTrack does not retain its asset. Keep all takes alive through insertion.
        defer { withExtendedLifetime(tracks) {} }
        for input in inputs {
            let asset = NLEImport.restrictedAsset(input.source.url)
            guard let track = try await asset.loadTracks(withMediaType: type).first else {
                throw SequenceAssembly.Issue("Missing camera or audio track.")
            }
            if video {
                let transform = try await track.load(.preferredTransform)
                guard tracks.isEmpty || transform == output.preferredTransform else {
                    throw SequenceAssembly.Issue("Use takes with matching orientation in one angle.")
                }
                output.preferredTransform = transform
            }
            tracks.append((asset, track, try await track.load(.timeRange)))
        }
        let segments = inputs.indices.flatMap { index in inputs[index].windows.map { (index,$0) } }
        for (index, window) in segments.sorted(by: { $0.1.start < $1.1.start }) {
            try Task.checkCancellation()
            let (_,track,bounds) = tracks[index]
            let length = window.sourceLength ?? window.duration
            let lo = CMTimeMaximum(bounds.start,time(window.sourceIn)).convertScale(scale,method:.roundTowardPositiveInfinity)
            let hi = CMTimeMinimum(bounds.end,time(window.sourceIn + length)).convertScale(scale,method:.roundTowardNegativeInfinity)
            guard hi > lo else { continue }
            func outputTime(_ t: CMTime) -> Int64 {
                window.start + Int64((Int128(t.value - window.sourceIn)*Int128(window.duration)+Int128(length/2))/Int128(length))
            }
            let start = outputTime(lo), end = outputTime(hi)
            guard end > start else { continue }
            let at = time(start)
            try output.insertTimeRange(CMTimeRange(start: lo,end: hi), of: track, at: at)
            if hi.value-lo.value != end-start {
                output.scaleTimeRange(CMTimeRange(start:at,duration:hi-lo),toDuration:time(end-start))
            }
            actual.append(.init(start:start,sourceIn:lo.value,duration:end-start,sourceLength:hi.value-lo.value,sourceID:window.sourceID))
        }
        guard !actual.isEmpty else { throw SequenceAssembly.Issue("No media at these offsets.") }
        let player = AVPlayer(playerItem: AVPlayerItem(asset: composition))
        player.isMuted = video
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        let filename = inputs.count == 1 ? inputs[0].source.url.lastPathComponent : "\(inputs.count) takes"
        return Monitor(player: player, windows: actual, proxy: inputs.contains(where: \.proxy), filename: filename)
    }

    func prepare(_ project: NLEProject, index: Int, offline: Set<UUID>, proxies: Bool, start: Int64) async {
        close()
        let id = token
        let seq = project.sequences[index]
        self.index = index
        initial = project
        draft = project
        drops = nil
        duration = seq.duration
        step = max(1, seq.settings.frameDuration ?? 1)
        status = "Checking cameras…"
        issue = ""
        var missing = [String](), prepared = [UUID: Monitor]()
        do {
            let cameras = seq.cameraAngles ?? []
            for (n, root) in cameras.filter({ $0.lane == nil }).enumerated() {
                var inputs = [Input]()
                for angle in cameras where angle.key == root.id {
                    try Task.checkCancellation()
                    guard token == id else { return }
                    guard let source = project.sources.first(where: { $0.id == angle.id }), !offline.contains(angle.id),
                          (try? await NLEMedia.verify(source)) != nil else {
                        missing.append(String(n + 1))
                        continue
                    }
                    let windows = try CameraWindow.windows(for: angle, sequence: seq, duration: source.duration)
                    guard !windows.isEmpty else { continue }
                    var copy: NLESource?
                    if proxies && source.variants.contains(where: { $0.kind == .proxy }) {
                        copy = try? await NLEImport.proxy(for: source)
                    }
                    inputs.append(Input(source:copy ?? source,windows:windows,proxy:copy != nil))
                }
                guard !inputs.isEmpty else { continue }
                if let monitor = try? await makeMonitor(inputs, video: true) {
                    prepared[root.id] = monitor
                } else { missing.append(String(n + 1)) }
            }
            let tracks = seq.tracks.filter { $0.kind == .audio && !$0.clips.isEmpty }
            var audio: Monitor?
            if let track = tracks.first, let first = track.clips.first {
                guard tracks.count == 1, track.clips.allSatisfy({
                    $0.sourceID == first.sourceID && ($0.audioIndex ?? 0) == 0 &&
                    abs(Double($0.sourceOut-$0.sourceIn)/Double($0.duration)-1) <= 0.011 && $0.reverse != true &&
                    ($0.ramp ?? 0) == 0 && $0.frozenAt == nil
                }), let source = project.sources.first(where: { $0.id == first.sourceID }),
                      !offline.contains(first.sourceID)
                else { throw SequenceAssembly.Issue("Live switching needs one available, sound master within 1% of normal speed.") }
                if !prepared.keys.contains(first.sourceID) { try await NLEMedia.verify(source) }
                let spans = track.clips.sorted { $0.start < $1.start }.map {
                    CameraWindow(start: $0.start, sourceIn: $0.sourceIn, duration: $0.duration, sourceLength: $0.sourceOut - $0.sourceIn)
                }
                audio = try await makeMonitor([Input(source:source, windows:spans, proxy:false)], video:false)
                audio?.player.isMuted = track.muted == true
            }
            guard !Task.isCancelled, token == id else { return }
            screens = prepared
            master = audio
            status = audio.map { "Raw master · " + $0.filename } ?? "No master sound"
            if !missing.isEmpty { issue = "Missing camera \(missing.joined(separator: ", ")). Relink before delivery." }
            ready = !screens.isEmpty
            seek(start)
        } catch {
            if !Task.isCancelled && token == id { status = "Live unavailable"; issue = error.localizedDescription }
        }
    }

    func seek(_ tick: Int64) {
        pause()
        position = min(max(duration - 1, 0), max(0, tick)) / step * step
        for monitor in monitors {
            monitor.player.seek(to: time(position), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func pause() {
        position = min(clock, max(0, duration - 1)) / step * step
        playing = false
        run?.cancel()
        run = nil
        for monitor in monitors { monitor.player.pause() }
    }

    func play() {
        guard !playing, ready else { return }
        if duration - position <= step { seek(0) }
        let list = monitors
        let at = time(position)
        run?.cancel()
        run = Task { [weak self] in
            for _ in 0..<120 {
                if list.allSatisfy({ $0.player.currentItem?.status == .readyToPlay }) { break }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard list.allSatisfy({ $0.player.currentItem?.status == .readyToPlay }) else {
                self?.issue = "Camera or audio decoder unavailable. Check media or create proxies."
                return
            }
            let start = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(value: 1, timescale: 8)
            self?.base = start - at
            self?.playing = true
            for monitor in list {
                monitor.player.setRate(1, time: at, atHostTime: start)
            }
            var metricsAt = start
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let current = self.clock
                if current >= self.duration { self.seek(self.duration - 1); return }
                self.position = current / self.step * self.step
                guard self.now > start + CMTime(value: 1, timescale: 4) else { continue }
                if !self.inSync(list) {
                    self.seek(current)
                    self.issue = "Preview lost sync. Paused on a shared frame. Check proxies or media."
                    return
                }
                if self.now >= metricsAt {
                    metricsAt = self.now + CMTime(value: 1, timescale: 1)
                    var dropped = 0, reporting = 0
                    for monitor in self.screens.values {
                        if let log = await monitor.player.currentItem?.accessLog,
                           let count = log.events.last?.numberOfDroppedVideoFrames, count >= 0 {
                            reporting += 1
                            dropped += count
                        }
                    }
                    guard !Task.isCancelled else { return }
                    self.drops = reporting == 0 ? nil : dropped
                }
            }
        }
    }

    private func inSync(_ monitors: [Monitor]) -> Bool {
        let instant = now
        let expected = (instant - base).seconds
        for monitor in monitors where monitor.available(at: position) {
            guard let item = monitor.player.currentItem, item.status == .readyToPlay,
                  let timeline = item.timebase else { return false }
            let actual = CMSyncConvertTime(instant, from: CMClockGetHostTimeClock(), to: timeline).seconds
            if !actual.isFinite || abs(actual - expected) > max(time(step).seconds * 2, 0.075) { return false }
        }
        return true
    }

    func take(_ id: UUID) {
        let tick = clock / step * step
        guard var next = draft, let screen = screens[id],
              let take = screen.windows.first(where: { $0.start <= tick && tick < $0.end })?.sourceID else {
            issue = "Camera unavailable at this time."
            return
        }
        do {
            try SequenceAssembly.cut(&next, index: index, angle: take, at: tick)
            draft = next
            position = tick
            preview = nil
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func roll(_ delta: Int64) {
        guard !playing, var next = draft, let cut = nearest else { return }
        do {
            try SequenceAssembly.rollCamera(&next, index: index, at: cut, by: delta)
            draft = next
            seek(cut + delta)
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func reset() { pause(); draft = initial; issue = "" }
    func close() {
        token = UUID()
        pause()
        screens = [:]
        master = nil
        ready = false
    }
    isolated deinit { run?.cancel() }
}
