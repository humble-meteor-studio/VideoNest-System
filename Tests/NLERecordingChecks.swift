// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine

@MainActor private final class SyntheticInput: NLERecordingInput {
    var name = "Synthetic voice"
    var denied = false
    var interrupted = false
    var requests = 0, starts = 0
    var open = false

    func request() async throws {
        requests += 1
        if denied { throw NLERecording.Failure.denied }
    }

    static func sample(_ url: URL, hertz: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        let stream = try AVAudioFile(forWriting: url, settings: settings)
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12_000)!
        samples.frameLength = 12_000
        for i in 0..<12_000 { samples.floatChannelData![0][i] = Float(0.5*sin(2 * .pi * hertz * Double(i)/48_000)) }
        try stream.write(from: samples)
    }

    func start(_ temporary: URL) throws {
        starts += 1
        open = true
        try Self.sample(temporary, hertz: 440)
    }
    func poll() throws -> (seconds: Double, peak: Float) {
        if interrupted { throw NLERecording.Failure.interrupted }
        return (0.25, -6.02)
    }
    func stop() { open = false }
}

@main @MainActor enum RecordingChecks {
    struct Failure: Error { let message: String }
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static let storage = root.appendingPathComponent("Support")
    static let file = root.appendingPathComponent("Voices.vnedit")
    static let collected = root.appendingPathComponent("Collected")
    static let fm = FileManager.default
    static let at = NLETime.scale / 8

    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }
    static func wait(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now >= deadline { throw Failure(message: label) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    static func main() async {
        guard root.lastPathComponent.hasPrefix("vn-voice.") else { exit(2) }
        do {
            if CommandLine.arguments[1] == "capture" { try await capture() }
            else { try await reopen() }
        } catch { print("FAIL", error); exit(1) }
    }
    static func capture() async throws {
        let music = root.appendingPathComponent("source.wav")
        try SyntheticInput.sample(music, hertz: 880)
        let existing = try await NLEImport.scan(music)
        let original = NLEClip(sourceID: existing.id, start: 0, sourceIn: 0, sourceOut: existing.duration)
        let sequence = NLESequence(name: "Assembly", tracks: [
            .init(name: "A1", kind: .audio, clips: [original], locked: true)])
        let project = NLEProject(sources: [existing], sequences: [sequence])
        let device = SyntheticInput()
        func make() -> NLERecording {
            NLERecording(projectID: project.id, sequenceID: sequence.id, at: at, directory: storage,
                         input: device, interval: .milliseconds(15))
        }
        let denied = make()
        try check(device.requests == 0 && device.starts == 0 && denied.inputName == device.name, "premature access")
        device.denied = true
        denied.start()
        try await wait("denied") { !denied.running }
        try check(denied.phase == .failed && denied.issue != nil && device.starts == 0 &&
                  !fm.fileExists(atPath: storage.path), "denied wrote a file")
        device.denied = false
        let cancel = make()
        cancel.start()
        try await wait("countdown") { cancel.phase == .countdown(2) }
        cancel.cancel()
        try await wait("cancel countdown") { !cancel.running }
        try check(cancel.phase == .cancelled && device.starts == 0, "capture after cancellation")
        print("PASS no access on creation, denied permission, countdown cancellation")

        let abort = make()
        abort.start()
        try await wait("abort") { abort.phase == .recording }
        abort.cancel()
        try await wait("abort cleanup") { !abort.running }
        try check(!device.open && !fm.fileExists(atPath: abort.destination.path), "aborted output")
        let collision = make()
        collision.start()
        try await wait("collision") { collision.phase == .recording }
        let protected = Data("existing".utf8)
        try protected.write(to: collision.destination)
        collision.stop()
        try await wait("collision cleanup") { !collision.running }
        try check(collision.phase == .failed && collision.source == nil, "overwrote a file")
        try check(try Data(contentsOf: collision.destination) == protected, "target changed")
        print("PASS capture abort and concurrent file collision")

        device.interrupted = true
        let partial = make()
        partial.start()
        try await wait("interrupted") { !partial.running }
        try check(!device.open && partial.issue != nil && partial.phase == .saved &&
                  partial.source != nil, "unexpected interruption lost readable part")
        try await NLEMedia.verify(partial.source!)
        print("PASS interruption keeps readable take without timeline insertion")
        device.interrupted = false
        let take = make()
        var phases = [NLERecording.Phase]()
        let observer = take.$phase.sink { phases.append($0) }
        defer { observer.cancel() }
        take.start()
        take.start()
        try await wait("recording") { take.phase == .recording }
        try check(take.level == -6.02 && take.seconds == 0.25 && device.open, "meter")
        take.stop()
        try await wait("saving") { !take.running }
        guard let source = take.source else { throw Failure(message: take.issue ?? "missing source") }
        try check(phases == [.idle, .permission, .countdown(3), .countdown(2), .countdown(1),
                             .recording, .saving, .saved] && !device.open, "phase order")
        try check(source.audioOnly == true && source.duration == NLETime.scale/4 &&
                  source.url.path == take.destination.path && source.url.path.hasPrefix(storage.path + "/"), "media")
        try await NLEMedia.verify(source)
        print("PASS countdown 3/2/1, input meter, stop, 12000 mono frames and fingerprint")
        var revised = project
        revised.sequences[0].name = "Edited during capture"
        let (next, id) = try take.inserting(into: revised)
        let track = next.sequences[0].tracks.last!
        let clip = track.clips[0]
        try check(next.sequences[0].name == revised.sequences[0].name && next.sequences[0].tracks.count == 2 &&
                  next.sequences[0].tracks[0] == sequence.tracks[0] && track.kind == .audio &&
                  clip.audio?.role == .voice && clip.id == id && clip.start == at && clip.sourceID == source.id,
                  "insertion altered unrelated edits or locked clip")
        try check((try? take.inserting(into: next)) == nil, "double insertion")
        var unrelated = revised
        unrelated.id = UUID()
        try check((try? take.inserting(into: unrelated)) == nil, "wrong target")
        var history = try NLEHistory(project: revised)
        try history.replace(next)
        history.undo()
        try check(history.project == revised, "undo")
        try await NLEMedia.verify(source)
        history.redo()
        try check(history.project == next, "redo")
        print("PASS .voice track at playhead, preserve other edits, duplicate guard, undo/redo")
        let store = NLEDocumentStore(directory: storage)
        try store.save(history.project, to: file)
        let plan = try await NLEPortable.prepare(next, selected: Set(next.sources.map(\.id)))
        _ = try await NLEPortable.collect(plan, to: collected)
        let cache = NLEWaveformCache.shared
        let peaks = try await cache.peaks(for: source, clip: clip, visible: at..<clip.end, columns: 12)
        try check((peaks.max() ?? 0) > 0.4, "waveform")
        await cache.retain(sources: [])
        try fm.moveItem(at: music, to: root.appendingPathComponent("changed-primary.wav"))
        try await NLEMedia.verify(source)
        let folder = take.destination.deletingLastPathComponent()
        try check(try !fm.contentsOfDirectory(atPath: folder.path).contains(where: { $0.hasPrefix(".videonest-") }),
                  "leftover temporary directory")
        print("PASS collected media, waveform cache cleared and primary moved")
    }
    static func reopen() async throws {
        let project = try NLEDocumentStore(directory: storage).open(file).project
        let clip = project.sequences[0].tracks[1].clips[0]
        let media = project.sources[1]
        try check(clip.start == at && clip.audio?.role == .voice && media.id == clip.sourceID, "role or position")
        try await NLEMedia.verify(media)
        let portable = try await NLEPortable.open(collected.appendingPathComponent(NLEPortable.document))
        try check(portable?.sources[1].fingerprint == media.fingerprint &&
                  portable?.sources[1].url != media.url, "portable media")
        print("PASS fresh-process project and portable reopen, voice identity and placement intact")
    }
}
