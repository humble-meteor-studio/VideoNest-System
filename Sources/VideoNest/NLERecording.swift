// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Combine

/// The input is injected so the entire recording lifecycle can be exercised
/// without opening a capture device, requesting permission or making sound.
@MainActor protocol NLERecordingInput: AnyObject {
    var name: String { get }
    func request() async throws
    func start(_ temporary: URL) throws
    func poll() throws -> (seconds: Double, peak: Float)
    func stop()
}

@MainActor final class NLERecording: ObservableObject {
    enum Phase: Equatable {
        case idle, permission, countdown(Int), recording, saving, saved, failed, cancelled
    }

    enum Failure: LocalizedError {
        case denied, unavailable, interrupted, empty, changed, storage
        var errorDescription: String? {
            switch self {
            case .denied: "Microphone access is off. Check System Settings → Privacy & Security → Microphone."
            case .unavailable: "No usable input. Check System Settings → Sound → Input."
            case .interrupted: "Recording stopped unexpectedly. Check the selected input and available storage."
            case .empty: "The recording contained no readable audio."
            case .changed: "The project changed. The take was saved without editing the timeline."
            case .storage: "The project media folder is unavailable. Check its location and permissions."
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level: Float = -160
    @Published private(set) var seconds: Double = 0
    @Published private(set) var issue: String?
    @Published private(set) var source: NLESource?
    @Published private(set) var inputName: String
    let projectID: UUID
    let sequenceID: UUID
    let position: Int64
    let destination: URL
    private let root: URL
    private let input: any NLERecordingInput
    private var operation: Task<Void, Never>?
    private let interval: Duration
    private var stopRequested = false
    private let components: [String]

    var running: Bool {
        switch phase {
        case .permission, .countdown, .recording, .saving: true
        default: false
        }
    }

    init(projectID: UUID, sequenceID: UUID, at tick: Int64, directory: URL,
         input: any NLERecordingInput, interval: Duration = .seconds(1)) {
        self.projectID = projectID
        self.sequenceID = sequenceID
        position = tick
        root = directory
        self.input = input
        inputName = input.name
        self.interval = interval
        components = ["NLE Projects", "Voice-overs", projectID.uuidString]
        let folder = components.reduce(directory) { $0.appendingPathComponent($1, isDirectory: true) }
        destination = folder.appendingPathComponent("Voice-over-\(UUID()).wav", isDirectory: false)
    }

    private func prepare() throws -> MovieDestination {
        var path = root
        let fm = FileManager.default
        try fm.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.storage }
        for directory in components {
            path.appendPathComponent(directory, isDirectory: true)
            guard (mkdir(path.path, 0o700) == 0 || errno == EEXIST),
                  lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == geteuid() else { throw Failure.storage }
        }
        return try MovieDestination(destination, extension: "wav")
    }

    /// The only permission request in this workflow follows a press of Record.
    func start() {
        guard !running, source == nil else { return }
        phase = .permission
        stopRequested = false
        seconds = 0
        level = -160
        issue = nil
        operation = Task { [self] in
            defer { operation = nil }
            do {
                try await input.request()
                try Task.checkCancellation()
                inputName = input.name
                let output = try prepare()
                for n in (1...3).reversed() {
                    phase = .countdown(n)
                    try await Task.sleep(for: interval)
                }
                try Task.checkCancellation()
                guard inputName == input.name else { throw Failure.unavailable }
                try input.start(output.temporary)
                phase = .recording
                while !stopRequested {
                    try Task.checkCancellation()
                    do {
                        let reading = try input.poll()
                        seconds = reading.seconds
                        level = reading.peak
                    } catch {
                        // A disconnected device can leave a valid partial WAV.
                        // Preserve that take without automatically inserting it.
                        issue = error.localizedDescription
                        break
                    }
                    try await Task.sleep(for: .milliseconds(50))
                }
                input.stop()
                try Task.checkCancellation()
                if phase != .saving { phase = .saving }
                try output.seal()
                var media = try await NLEImport.scan(output.temporary)
                guard media.audioOnly == true, media.duration > 0 else { throw Failure.empty }
                try Task.checkCancellation()
                try output.publish()
                media.url = destination
                seconds = Double(media.duration) / Double(NLETime.scale)
                source = media
                phase = .saved
            } catch {
                input.stop()
                if Task.isCancelled {
                    phase = .cancelled
                } else {
                    if issue == nil { issue = error.localizedDescription }
                    phase = .failed
                }
            }
        }
    }

    func stop() {
        guard phase == .recording else { return }
        stopRequested = true
        input.stop()
        phase = .saving
    }

    func cancel() {
        guard running else { return }
        operation?.cancel()
        input.stop()
    }

    /// Apply a single undoable change to the current revision. Do not copy
    /// unrelated edit decisions from an older recording-time snapshot.
    func inserting(into project: NLEProject) throws -> (NLEProject, UUID) {
        guard let source, project.id == projectID, position >= 0,
              let index = project.sequences.firstIndex(where: { $0.id == sequenceID }),
              !project.sources.contains(where: { $0.id == source.id }) else { throw Failure.changed }
        var result = project
        let take = result.sequences[index].tracks.filter { $0.name.hasPrefix("Voice-over ") }.count + 1
        let name = "Voice-over \(take)"
        var clip = NLEClip(sourceID: source.id, start: position, sourceIn: 0, sourceOut: source.duration)
        clip.name = name
        clip.audio = NLEAudioSettings(role: .voice)
        result.sources.append(source)
        result.sequences[index].tracks.append(.init(name: name, kind: .audio, clips: [clip]))
        try NLEDocument.validate(result)
        return (result, clip.id)
    }
}

/// AVAudioRecorder follows macOS Sound → Input. Never change the system route.
/// Creating the sheet only reads a device name. No recorder exists until the
/// permission check and three-second countdown have completed.
@MainActor final class NLEMicrophone: NSObject, NLERecordingInput, AVAudioRecorderDelegate {
    private var recorder: AVAudioRecorder?
    private var deviceID: String?
    private var interrupted = false
    var name: String { AVCaptureDevice.default(for: .audio)?.localizedName ?? "No input available" }

    func request() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw NLERecording.Failure.denied }
        default: throw NLERecording.Failure.denied
        }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw NLERecording.Failure.unavailable }
        deviceID = device.uniqueID
    }

    func start(_ temporary: URL) throws {
        guard let deviceID, AVCaptureDevice.default(for: .audio)?.uniqueID == deviceID,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else { throw NLERecording.Failure.unavailable }
        interrupted = false
        let recorder = try AVAudioRecorder(url: temporary, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        self.recorder = recorder
        recorder.isMeteringEnabled = true
        recorder.delegate = self
        guard recorder.record() else { throw NLERecording.Failure.unavailable }
    }

    func poll() throws -> (seconds: Double, peak: Float) {
        guard !interrupted, let recorder, recorder.isRecording,
              AVCaptureDevice.default(for: .audio)?.uniqueID == deviceID
        else { throw NLERecording.Failure.interrupted }
        recorder.updateMeters()
        return (recorder.currentTime, recorder.peakPower(forChannel: 0))
    }

    func stop() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in self?.interrupted = true }
    }
}
