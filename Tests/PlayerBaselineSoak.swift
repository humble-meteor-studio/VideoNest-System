// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
import Darwin
import CoreAudio
import MediaToolbox
import Synchronization

/// One writer per slot. The main actor reads only published slots. Never
/// recycle a slot under the reader, or wait if the diagnostic budget runs out.
private final class TapEvent: @unchecked Sendable {
    let ready = Atomic<Bool>(false)
    var tick: UInt64 = 0, priorTimedTick: UInt64 = 0
    var kind: Kind = .block
    enum Kind { case prepare, unprepare, block, untimed, empty, sourceError }
    var requested = 0, count = 0, previous = -1, start = -1, end = -1, pending = 0
    var inputFlags: UInt32 = 0, outputFlags: UInt32 = 0, channels: UInt32 = 0
    var rate = 0.0
    var status: OSStatus = 0
}

/// Check PCM delivery timing during muted playback. No microphone,
/// recording, global output change or file writes from the audio callback.
private final class AudioProbe: Sendable {
    let frames = Atomic<Int>(0)
    let lastEnd = Atomic<Int>(-1)
    let gaps = Atomic<Int>(0)
    let errors = Atomic<Int>(0)
    let status = Atomic<Int32>(0)
    let invalidSpan = Atomic<Int>(0)
    let invalidAt = Atomic<Int>(-1)
    let firstStart = Atomic<Int>(-1)
    let maxFrameError = Atomic<Int>(0)
    let callbacks = Atomic<Int>(0)
    let previousTick = Atomic<UInt64>(0)
    let maxTicks = Atomic<UInt64>(0)
    let entered = Atomic<Int>(0), completed = Atomic<Int>(0)
    let gapBlocks = Atomic<Int>(0), overlapBlocks = Atomic<Int>(0), overlapFrames = Atomic<Int>(0)
    let untimedBlocks = Atomic<Int>(0), pending = Atomic<Int>(0), wrongLength = Atomic<Int>(0)
    let gapsAfterUntimed = Atomic<Int>(0), emptyBlocks = Atomic<Int>(0)
    let jumps = Atomic<Int>(0)
    let eventCount = Atomic<Int>(0)
    let events = (0..<256).map { _ in TapEvent() }
    let slowTicks: UInt64

    init(tickSeconds: Double) { slowTicks = UInt64(0.15 / tickSeconds) }

    private func record(_ kind: TapEvent.Kind, at tick: UInt64, requested: Int = 0, count: Int = 0,
                        previous: Int = -1, start: Int = -1, end: Int = -1, pending: Int = 0,
                        input: UInt32 = 0, output: UInt32 = 0, status: OSStatus = 0,
                        rate: Double = 0, channels: UInt32 = 0, priorTimedTick: UInt64 = 0) {
        let index = eventCount.wrappingAdd(1, ordering: .relaxed).oldValue
        guard index < events.count else { return }
        let event = events[index]
        event.kind = kind
        event.tick = tick
        event.priorTimedTick = priorTimedTick
        event.requested = requested
        event.count = count
        event.previous = previous
        event.start = start
        event.end = end
        event.pending = pending
        event.inputFlags = input
        event.outputFlags = output
        event.status = status
        event.rate = rate
        event.channels = channels
        event.ready.store(true, ordering: .releasing)
    }

    @MainActor func drain(_ index: inout Int, tickSeconds: Double) {
        while index < events.count && events[index].ready.load(ordering: .acquiring) {
            let e = events[index]
            print("DIAG_BLOCK", index, e.kind, "host", Double(e.tick) * tickSeconds,
                  "priorTimedHost", Double(e.priorTimedTick) * tickSeconds,
                  "requested", e.requested, "frames", e.count, "previousEnd", e.previous,
                  "start", e.start, "end", e.end, "untimedBefore", e.pending,
                  "inputFlags", e.inputFlags, "outputFlags", e.outputFlags,
                  "status", e.status, "rate", e.rate, "channels", e.channels)
            index += 1
        }
    }

    func makeTap() throws -> MTAudioProcessingTap {
        var callbacks = MTAudioProcessingTapCallbacks(version: 0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, info, storage in
                guard let info else { return }
                storage.pointee = Unmanaged<AudioProbe>.fromOpaque(info).retain().toOpaque()
            }, finalize: { tap in
                Unmanaged<AudioProbe>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            }, prepare: { tap, maximum, format in
                let probe = Unmanaged<AudioProbe>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                probe.record(.prepare, at: mach_absolute_time(), requested: maximum,
                             rate: format.pointee.mSampleRate, channels: format.pointee.mChannelsPerFrame)
            }, unprepare: { tap in
                let probe = Unmanaged<AudioProbe>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                probe.record(.unprepare, at: mach_absolute_time())
            }, process: { tap, n, incoming, buffers, count, flags in
                let probe = Unmanaged<AudioProbe>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                probe.entered.wrappingAdd(1, ordering: .sequentiallyConsistent)
                defer { probe.completed.wrappingAdd(1, ordering: .sequentiallyConsistent) }
                var span = CMTimeRange.invalid
                let result = MTAudioProcessingTapGetSourceAudio(tap, n, buffers, flags, &span, count)
                let tick = mach_absolute_time()
                guard result == noErr else {
                    count.pointee = 0
                    probe.record(.sourceError, at: tick, requested: n, input: incoming, status: result)
                    probe.status.store(result, ordering: .relaxed)
                    probe.errors.wrappingAdd(1, ordering: .relaxed)
                    return
                }
                guard count.pointee > 0 else {
                    if probe.emptyBlocks.wrappingAdd(1, ordering: .relaxed).oldValue == 0 || incoming != 0 || flags.pointee != 0 {
                        probe.record(.empty, at: tick, requested: n, input: incoming, output: flags.pointee)
                    }
                    return
                }
                guard span.isValid, span.start.isNumeric, span.end.isNumeric else {
                    probe.untimedBlocks.wrappingAdd(1, ordering: .relaxed)
                    probe.pending.wrappingAdd(count.pointee, ordering: .relaxed)
                    probe.record(.untimed, at: tick, requested: n, count: count.pointee,
                                 previous: probe.lastEnd.load(ordering: .relaxed), input: incoming, output: flags.pointee)
                    probe.invalidAt.store(probe.frames.load(ordering: .relaxed), ordering: .relaxed)
                    probe.invalidSpan.wrappingAdd(count.pointee, ordering: .relaxed)
                    probe.errors.wrappingAdd(1, ordering: .relaxed)
                    return
                }
                let start = Int((span.start.seconds * 48000).rounded())
                let end = Int((span.end.seconds * 48000).rounded())
                let priorTick = probe.previousTick.exchange(tick, ordering: .relaxed)
                if priorTick > 0 { probe.maxTicks.max(tick &- priorTick, ordering: .relaxed) }
                let previous = probe.lastEnd.load(ordering: .relaxed)
                let pending = probe.pending.exchange(0, ordering: .relaxed)
                if previous < 0 { probe.firstStart.store(start, ordering: .relaxed) }
                let mismatch = end - start != count.pointee
                let overlap = previous >= 0 && start < previous - 1
                let gap = previous >= 0 && start > previous + 1
                if mismatch { probe.wrongLength.wrappingAdd(1, ordering: .relaxed) }
                if overlap {
                    probe.overlapBlocks.wrappingAdd(1, ordering: .relaxed)
                    probe.overlapFrames.wrappingAdd(previous - start, ordering: .relaxed)
                }
                if mismatch || overlap {
                    probe.errors.wrappingAdd(1, ordering: .relaxed)
                }
                if gap {
                    probe.gapBlocks.wrappingAdd(1, ordering: .relaxed)
                    if pending > 0 { probe.gapsAfterUntimed.wrappingAdd(1, ordering: .relaxed) }
                    probe.gaps.wrappingAdd(start - previous, ordering: .relaxed)
                }
                if previous < 0 || gap || overlap || mismatch || pending > 0 || incoming != 0 || flags.pointee != 0 ||
                    (priorTick > 0 && tick &- priorTick > probe.slowTicks) {
                    probe.record(.block, at: tick, requested: n, count: count.pointee,
                                 previous: previous, start: start, end: end, pending: pending,
                                 input: incoming, output: flags.pointee, priorTimedTick: priorTick)
                }
                // A muted player can deliver silent PCM. Check the actual
                // frame count independently of PTS and of the source tone.
                let delivered = probe.frames.wrappingAdd(count.pointee, ordering: .relaxed).newValue
                let spanFrames = end - probe.firstStart.load(ordering: .relaxed)
                probe.maxFrameError.max(abs(delivered - spanFrames), ordering: .relaxed)
                probe.callbacks.wrappingAdd(1, ordering: .relaxed)
                probe.lastEnd.store(end, ordering: .releasing)
            })
        var tap: MTAudioProcessingTap?
        let code = MTAudioProcessingTapCreate(nil, &callbacks,
            kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard code == noErr, let tap else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(code)) }
        return tap
    }
}

/// Isolated, muted Player instrument. Render readiness uses presentation timestamps
/// of available AVPlayer frames, not completion callbacks or physical scan-out.
@main @MainActor enum PlayerBaselineSoak {
    struct Failure: Error { let message: String }
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func report(_ key: String, _ value: Double) {
        print("MEASURE", key, value)
    }

    // Read only the system default, not a claim about a physical output.
    // Unavailable driver properties are reported with their OSStatus.
    static func reportOutput() {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let result = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                                &size, &device)
        guard result == noErr, device != 0 else {
            print("DIAG_OUTPUT host", now, "device", device, "status", result)
            return
        }
        var nominal = 0.0, actual = 0.0
        var frames: UInt32 = 0
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        size = UInt32(MemoryLayout<Double>.size)
        let n = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &nominal)
        address.mSelector = kAudioDevicePropertyActualSampleRate
        size = UInt32(MemoryLayout<Double>.size)
        let a = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &actual)
        address.mSelector = kAudioDevicePropertyBufferFrameSize
        size = UInt32(MemoryLayout<UInt32>.size)
        let b = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &frames)
        print("DIAG_OUTPUT host", now, "device", device, "nominal", nominal, "actual", actual,
              "bufferFrames", frames, "status", n, a, b)
    }
    static func wait(_ key: String, _ ready: () -> Bool) async throws {
        let until = now + 30
        while !ready() {
            if now > until { throw Failure(message: "Timeout " + key) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    static func sample(_ stage: String, _ dir: URL) throws {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        var usage = rusage()
        guard result == KERN_SUCCESS, getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure(message: "RSS") }
        var power = task_power_info_v2_data_t()
        var words = mach_msg_type_number_t(MemoryLayout.size(ofValue: power) / MemoryLayout<natural_t>.stride)
        let powerResult = withUnsafeMutablePointer(to: &power) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(words)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &words)
            }
        }
        var size = 0
        for area in ["tmp", "session"] {
            guard let files = FileManager.default.enumerator(at: dir.appendingPathComponent(area),
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { throw Failure(message: area) }
            for case let file as URL in files {
                if let info = try? file.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey]), info.isRegularFile == true {
                    size += info.fileSize ?? 0
                }
            }
        }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
            Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        print("SAMPLE", stage, "time", now, "rss_MiB", Double(info.resident_size)/1048576,
            "peak_MiB", Double(usage.ru_maxrss)/1048576, "cpu_sec", cpu, "temp_bytes", size,
            "gpu_raw", powerResult == KERN_SUCCESS ? String(power.gpu_energy.task_gpu_utilisation) : "n/a")
        fflush(nil)
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    // Validate compressed sample timing off the playback path. The synthetic
    // material is CFR without B frames and has one continuous AAC track.
    @concurrent static func validateFixture(_ url: URL, seconds: Double) async throws {
        let asset = AVURLAsset(url: url)
        for type in [AVMediaType.video, .audio] {
            guard let track = try await asset.loadTracks(withMediaType: type).first else {
                throw Failure(message: "Missing fixture track")
            }
            let reader = try AVAssetReader(asset: asset)
            let input = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(input) else { throw Failure(message: "Cannot check fixture") }
            let provider = reader.outputProvider(for: input)
            try reader.start()
            defer { reader.cancelReading() }
            let step = type == .video ? 1.0 / 25 : 1024.0 / 48000
            var next: Double?
            var count = 0
            while let buffer = try await provider.next() {
                let pts = buffer.presentationTimeStamp.seconds
                let samples = buffer.sampleCount
                // AVAssetReader can emit empty boundary markers. They carry
                // no compressed units, so only samples advance the clock.
                if samples == 0 { continue }
                // A compressed AAC reader can expose the encoder priming
                // packet at -1024/48000 before the edit-list start at zero.
                let expected = next ?? (type == .audio && pts < -step / 2 ? -step : 0)
                guard pts.isFinite, abs(pts - expected) <= 1.0 / 48000 else {
                    throw Failure(message: "Unexpected fixture PTS at \(type.rawValue) sample \(count), \(samples) units at \(pts) expected \(expected)")
                }
                next = pts + Double(samples) * step
                count += samples
            }
            // Count complete AAC packets including encoder priming and the
            // padded tail, but require the edited presentation to be exact.
            let range = try await track.load(.timeRange)
            let padding = type == .audio ? 2 * step : 0
            guard let end = next, end >= seconds - 0.0001, end <= seconds + padding + 0.0001,
                  abs(range.start.seconds) < 0.0001, abs(range.end.seconds - seconds) < 0.0001 else {
                throw Failure(message: "Incomplete fixture track \(type.rawValue) count \(count) end \(next ?? -1), expected \(seconds)")
            }
            print("FIXTURE", type.rawValue, "samples", count, "packetEnd", end, "end", range.end.seconds)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let duration = Double(args[2]), let iterations = Int(args[3]),
            iterations >= 0, ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil
        else { throw Failure(message: "Expected sandbox, duration and switch count") }
        let dir = URL(fileURLWithPath: args[1], isDirectory: true).standardizedFileURL
        let movie = dir.appendingPathComponent("clips/short.mp4")
        let long = dir.appendingPathComponent("long.mp4")
        try await validateFixture(long, seconds: duration + 6)
        NSApplication.shared.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true,
            "resumeFolder": false, "sidebarRecursive": false], forName: UserDefaults.argumentDomain)
        let p = Playback()
        p.player.isMuted = true
        let player = ZoomablePlayerView()
        player.updatesNowPlayingInfoCenter = false
        player.player = p.player
        player.controlsStyle = .none
        let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 1160,height: 780),
                              styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let footer = FullScreenFooter(mouseButtonDown: { false })
        let host = PlayerView(playback: p, playerView: player, fullScreenFooter: footer,
            chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try sample("idle", dir)
        p.open([movie])
        try await wait("initial") { p.phase == .ready && p.canEditVideo && p.activeFile == movie }
        let editors = NSHashTable<ClipEditor>.weakObjects()
        func visitEditor() async throws {
            p.beginEditing()
            guard p.workspace == .editor, p.isPaused, let editor = p.clipEditor else { throw Failure(message: "Edit") }
            editors.add(editor)
            editor.player.isMuted = true
            try await wait("editor preview") {
                editor.error != nil || (editor.busy == nil && editor.timeline != nil && editor.player.currentItem?.status == .readyToPlay)
            }
            if let error = editor.error { throw Failure(message: error) }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            p.endEditing(nil)
        }
        try sample("player", dir)
        for i in 0..<iterations {
            p.enterWorkspace(.visual)
            try await wait("Review") { p.workspace == .visual && p.reviewing && !p.preparingReviews }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            let state = p.visualState
            state.restore(p.visibleFiles, session: p.queueID, active: p.activeFile)
            state.choose(movie, in: p.visibleFiles)
            guard state.selected == movie else { throw Failure(message: "Review lost selection") }
            p.inspectVisual(movie, seconds: nil)
            try await wait("edit available") { p.canEditVideo && p.workspace == .player }
            try await visitEditor()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
            guard p.workspace == .player, p.activeFile == movie, p.phase == .ready, p.clipEditor == nil else {
                throw Failure(message: "Lost Player after Edit")
            }
            if (i + 1) % 10 == 0 { try sample("switch-\(i + 1)", dir) }
        }
        try await Task.sleep(for: .seconds(1))
        try sample("settled", dir)
        print("SWITCHES", iterations, "remainingEditors", editors.allObjects.count)

        p.open([long], expandSingle: false)
        try await wait("long") { p.activeFile == long && p.phase == .ready && p.player.currentItem?.status == .readyToPlay }
        guard let item = p.player.currentItem else { throw Failure(message: "No Item") }
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS else { throw Failure(message: "Host clock") }
        let tickSeconds = Double(timebase.numer) / Double(timebase.denom) * 1e-9
        let probe = AudioProbe(tickSeconds: tickSeconds)
        var cursor = 0
        let observation = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification,
            object: item, queue: nil) { _ in
            probe.jumps.wrappingAdd(1, ordering: .relaxed)
        }
        defer {
            NotificationCenter.default.removeObserver(observation)
            probe.drain(&cursor, tickSeconds: tickSeconds)
            print("DIAG_TOTAL includingPreroll true untimedBlocks", probe.untimedBlocks.load(ordering: .relaxed),
                  "emptyBlocks", probe.emptyBlocks.load(ordering: .relaxed),
                  "overlapBlocks", probe.overlapBlocks.load(ordering: .relaxed),
                  "overlapSamples48k", probe.overlapFrames.load(ordering: .relaxed),
                  "gapBlocks", probe.gapBlocks.load(ordering: .relaxed),
                  "gapsAfterUntimed", probe.gapsAfterUntimed.load(ordering: .relaxed),
                  "lengthMismatches", probe.wrongLength.load(ordering: .relaxed),
                  "timeJumps", probe.jumps.load(ordering: .relaxed),
                  "eventsNotRead", probe.eventCount.load(ordering: .relaxed) - cursor)
        }
        reportOutput()
        guard let track = item.tracks.first(where: { $0.isEnabled && $0.assetTrack?.mediaType == .audio })?.assetTrack
        else { throw Failure(message: "Missing test audio") }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = try probe.makeTap()
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        item.audioMix = mix
        let output = FrameExport.output()
        item.add(output)
        defer { item.remove(output) }
        p.player.isMuted = true
        if p.isPaused { p.togglePlaying() }
        do {
            try await wait("audio and video primed") {
                p.player.timeControlStatus == .playing && item.currentTime().seconds > 2 &&
                probe.lastEnd.load(ordering: .relaxed) > 96000 && output.hasNewPixelBuffer(forItemTime: item.currentTime())
            }
        } catch {
            let current = item.currentTime()
            print("PRIME_FAILED time", current.seconds, "rate", p.player.rate,
                  "audioFrames", probe.frames.load(ordering: .relaxed),
                  "picture", output.hasNewPixelBuffer(forItemTime: current))
            throw error
        }
        // AVFoundation may supply untimed preroll when attaching an audio mix.
        // Account for that independently, before the full timed interval starts.
        let preroll = probe.invalidSpan.load(ordering: .relaxed)
        let earlyErrors = probe.errors.load(ordering: .relaxed)
        let earlyTotal = probe.frames.load(ordering: .relaxed)
        print("PREROLL unknownTimestampFrames", preroll, "sourceStatus", probe.status.load(ordering: .relaxed))
        let audio = item.tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
        guard audio else { throw Failure(message: "No enabled audio") }
        try sample("start", dir)
        let start = now, t0 = item.currentTime().seconds
        print("CLOCK start", t0, "audioEnd", Double(probe.lastEnd.load(ordering: .relaxed)) / 48000)
        var next = start + 30, frames = 0, gaps = 0, stalls = 0
        var nextAudio = start + 1
        var nextRoute = start + 5, previousHost = start, previousMedia = t0
        var largestStep = 0.0, stepHost = start, lastJumps = 0
        var rejectedSnapshots = 0
        var minLead = Double.infinity
        var last: Double?, stalled = false
        while now - start < duration {
            guard p.player.currentItem === item, item.status == .readyToPlay, p.clipEditor == nil,
                p.workspace == .player, p.player.isMuted else { throw Failure(message: "Playback interrupted") }
            let t = item.currentTime()
            let hostTime = now
            let step = (t.seconds - previousMedia) - (hostTime - previousHost)
            if abs(step) > abs(largestStep) { largestStep = step; stepHost = hostTime }
            previousHost = hostTime
            previousMedia = t.seconds
            let complete = hostTime >= nextAudio ? probe.completed.load(ordering: .sequentiallyConsistent) : 0
            let audioEnd = probe.lastEnd.load(ordering: .acquiring)
            let lead = Double(audioEnd) / 48000 - t.seconds
            minLead = min(minLead, lead)
            if hostTime >= nextAudio {
                // Never combine a new frame count with the previous block's
                // timestamp. Defer a crossed snapshot to the next monitor poll.
                // The original per-poll minimumLead test above remains active.
                let tick = probe.previousTick.load(ordering: .relaxed)
                let delivered = probe.frames.load(ordering: .relaxed)
                let observed = mach_absolute_time()
                if complete == probe.entered.load(ordering: .sequentiallyConsistent) {
                    print("TAP", t.seconds, "audioEnd", Double(audioEnd) / 48000, "lead", lead,
                          "callbackAge", Double(observed - tick) * tickSeconds, "deliveredFrames", delivered)
                    let jumps = probe.jumps.load(ordering: .relaxed)
                    print("DIAG_CLOCK host", hostTime, "callbackHost", Double(tick) * tickSeconds,
                          "completed", complete, "timeJumps", jumps, "maxStep", largestStep,
                          "stepHost", stepHost, "itemRate", p.player.rate, "rejectedSnapshots", rejectedSnapshots)
                    let oldCursor = cursor
                    probe.drain(&cursor, tickSeconds: tickSeconds)
                    if hostTime >= nextRoute || jumps != lastJumps || cursor != oldCursor || abs(largestStep) > 0.04 {
                        reportOutput()
                        nextRoute = hostTime + 5
                    }
                    lastJumps = jumps
                    largestStep = 0
                    stepHost = hostTime
                    nextAudio += 1
                } else {
                    rejectedSnapshots += 1
                }
            }
            let waiting = p.player.timeControlStatus != .playing
            if !stalled && waiting { stalls += 1 }
            stalled = waiting
            if output.hasNewPixelBuffer(forItemTime:t) {
                let frame = output.pixelBufferAndDisplayTime(forItemTime:t)
                if frame.pixelBuffer != nil {
                    let pts = frame.itemTimeForDisplay.seconds
                    if let last, pts - last > 0.06 { gaps += Int(((pts - last)*25).rounded()) - 1 }
                    last = pts
                    frames += 1
                }
            }
            if now >= next {
                try sample("play-\(Int(now-start))",dir)
                next += 30
            }
            try await Task.sleep(for: .milliseconds(6))
        }
        let advanced = item.currentTime().seconds - t0, elapsed = now - start
        let end = Double(probe.lastEnd.load(ordering: .acquiring)) / 48000
        minLead = min(minLead, end - (t0 + advanced))
        let frameError = Double(probe.maxFrameError.load(ordering: .relaxed)) / 48000
        print("TAP_LIMITS minimumLead", minLead, "maximumCallbackInterval", Double(probe.maxTicks.load(ordering: .relaxed)) * tickSeconds)
        print("CLOCK end", t0 + advanced, "audioEnd", end)
        print("AUDIO callbacks", probe.callbacks.load(ordering: .relaxed),
              "firstStart", probe.firstStart.load(ordering: .relaxed), "maxFrameErrorSec", frameError, "minimumLead", minLead)
        let drops = await item.accessLog?.events.reduce(0) { $0 + $1.numberOfDroppedVideoFrames }
        try sample("end", dir)
        print("PLAY", elapsed, "media_sec", advanced, "audioEnabled", audio, "stalls", stalls,
            "frames", frames, "outputGaps", gaps, "accessLogDrops", drops.map(String.init) ?? "n/a")
        print("EDITORS_AFTER_PLAYBACK", editors.allObjects.count)
        let total = probe.frames.load(ordering: .relaxed)
        let gapsPCM = probe.gaps.load(ordering: .relaxed)
        let errors = probe.errors.load(ordering: .relaxed) - earlyErrors
        print("AUDIO decodedFrames", total, "gapSamples48k", gapsPCM, "errors", errors)
        print("AUDIO sourceStatus", probe.status.load(ordering: .relaxed),
              "unknownAt", probe.invalidAt.load(ordering: .relaxed),
              "lastEnd", probe.lastEnd.load(ordering: .relaxed),
              "unknownTimestampFrames", probe.invalidSpan.load(ordering: .relaxed))
        guard total > earlyTotal, gapsPCM == 0, errors == 0, probe.status.load(ordering: .relaxed) == 0,
              minLead >= -0.1, frameError <= 0.1
        else { throw Failure(message: "Audio discontinuity or missing measurements") }
        guard editors.allObjects.isEmpty else { throw Failure(message: "Retained editor(s) after playback") }
        guard abs(advanced - elapsed) < 0.5, frames > 0 else { throw Failure(message: "Media clock or picture") }
        await p.shutdown()
        print("PASS")
    }
}
