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
    func selectMic(_ mic: StudioMic?, channel: Int) {
        guard !running, let hardware = input as? NLEMicrophone else { return }
        hardware.selected = mic
        hardware.channel = channel
        inputName = hardware.name
    }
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
    fileprivate var selected: StudioMic?
    fileprivate var channel = 0
    private var capture: StudioCapture?
    private var recorder: AVAudioRecorder?
    private var deviceID: String?
    private var interrupted = false
    var name: String { selected?.name ?? AVCaptureDevice.default(for: .audio)?.localizedName ?? "No input available" }

    func request() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw NLERecording.Failure.denied }
        default: throw NLERecording.Failure.denied
        }
        if let selected {
            guard StudioMic.list().contains(selected) else { throw NLERecording.Failure.unavailable }
            return
        }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw NLERecording.Failure.unavailable }
        deviceID = device.uniqueID
    }

    func start(_ temporary: URL) throws {
        if let selected {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  StudioMic.list().contains(selected) else { throw NLERecording.Failure.unavailable }
            let queue = StudioCapture(selected,channel:channel)
            try queue.start(temporary)
            capture = queue
            return
        }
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
        if let capture { return try capture.read() }
        guard !interrupted, let recorder, recorder.isRecording,
              AVCaptureDevice.default(for: .audio)?.uniqueID == deviceID
        else { throw NLERecording.Failure.interrupted }
        recorder.updateMeters()
        return (recorder.currentTime, recorder.peakPower(forChannel: 0))
    }

    func stop() {
        capture?.stop(); capture = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in self?.interrupted = true }
    }
}

import CoreAudio
import AudioToolbox

struct StudioMic: Identifiable, Hashable {
    let id: String
    let name: String
    let channels: Int
    static func list() -> [StudioMic] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var a = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDevices,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system,&a,0,nil,&size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating:0,count:Int(size)/MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system,&a,0,nil,&size,&ids) == noErr else { return [] }
        return ids.compactMap { device in
            var prop = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreamConfiguration,mScope:kAudioDevicePropertyScopeInput,mElement:kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device,&prop,0,nil,&bytes) == noErr,
                  bytes >= MemoryLayout<AudioBufferList>.size else { return nil }
            let raw = UnsafeMutableRawPointer.allocate(byteCount:Int(bytes),alignment:MemoryLayout<AudioBufferList>.alignment)
            defer { raw.deallocate() }
            guard AudioObjectGetPropertyData(device,&prop,0,nil,&bytes,raw) == noErr else { return nil }
            let channels = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to:AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
            guard (1...32).contains(channels) else { return nil }
            func label(_ selector: AudioObjectPropertySelector) -> String? {
                var address = AudioObjectPropertyAddress(mSelector:selector,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
                var value: Unmanaged<CFString>?
                var length = UInt32(MemoryLayout.size(ofValue:value))
                guard AudioObjectGetPropertyData(device,&address,0,nil,&length,&value) == noErr, let value else { return nil }
                return value.takeRetainedValue() as String
            }
            guard let uid = label(kAudioDevicePropertyDeviceUID), let name = label(kAudioObjectPropertyName) else { return nil }
            return StudioMic(id:uid,name:name,channels:channels)
        }
    }
}

/// Separate input queue for an explicitly selected device. Never changes the
/// default macOS route and never connects live microphone input to speakers.
private final class StudioCapture: @unchecked Sendable {
    private var queue: AudioQueueRef?
    private var file: AudioFileID?
    private let lock = NSLock()
    private var failed = false
    private var count: Int64 = 0
    private var peak: Float = -160
    let mic: StudioMic
    let channel: Int
    init(_ mic: StudioMic, channel: Int) { self.mic = mic; self.channel = channel }

    func start(_ url: URL) throws {
        let bytes = UInt32(2*mic.channels)
        var pcm = AudioStreamBasicDescription(mSampleRate:48000,mFormatID:kAudioFormatLinearPCM,
            mFormatFlags:kAudioFormatFlagIsPacked | kAudioFormatFlagIsSignedInteger,mBytesPerPacket:bytes,
            mFramesPerPacket:1,mBytesPerFrame:bytes,mChannelsPerFrame:UInt32(mic.channels),mBitsPerChannel:16,mReserved:0)
        var mono = pcm
        mono.mChannelsPerFrame = 1; mono.mBytesPerFrame = 2; mono.mBytesPerPacket = 2
        let error = NLERecording.Failure.unavailable
        let status = AudioQueueNewInput(&pcm, { context, q, buffer, _, _, _ in
            guard let context else { return }
            let capture = Unmanaged<StudioCapture>.fromOpaque(context).takeUnretainedValue()
            capture.consume(q,buffer)
        },Unmanaged.passUnretained(self).toOpaque(),nil,nil,0,&queue)
        guard status == noErr, let queue else { throw error }
        let deviceUID = mic.id as CFString
        defer { withExtendedLifetime(deviceUID) {} }
        var uid = Unmanaged.passUnretained(deviceUID)
        let size = UInt32(MemoryLayout.size(ofValue:uid))
        guard (0..<mic.channels).contains(channel),
              AudioQueueSetProperty(queue,kAudioQueueProperty_CurrentDevice,&uid,size) == noErr,
              AudioFileCreateWithURL(url as CFURL,kAudioFileWAVEType,&mono,[],&file) == noErr else { throw error }
        for _ in 0..<4 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(queue,bytes*1024,&buffer) == noErr,let buffer,
                  AudioQueueEnqueueBuffer(queue,buffer,0,nil) == noErr else { throw error }
        }
        guard AudioQueueStart(queue,nil) == noErr else { throw error }
    }
    private func consume(_ queue: AudioQueueRef, _ buffer: AudioQueueBufferRef) {
        lock.lock(); defer { lock.unlock() }
        guard let file,!failed else { return }
        let samples = buffer.pointee.mAudioData.assumingMemoryBound(to:Int16.self)
        let frames = Int(buffer.pointee.mAudioDataByteSize)/(2*mic.channels)
        var level: Float = 0
        for i in 0..<frames {
            let value = samples[i*mic.channels+channel]
            samples[i] = value
            level = max(level,abs(Float(value)/32768))
        }
        peak = 20*log10(max(level,0.00000001))
        var bytes = UInt32(frames*2)
        if frames > 0 {
            guard AudioFileWriteBytes(file,false,count*2,&bytes,samples) == noErr, bytes == frames*2 else { failed = true; return }
            count += Int64(frames)
        }
        if AudioQueueEnqueueBuffer(queue,buffer,0,nil) != noErr { failed = true }
    }
    func read() throws -> (Double,Float) {
        guard let queue else { throw NLERecording.Failure.interrupted }
        var running: UInt32 = 0, size: UInt32 = 4
        guard AudioQueueGetProperty(queue,kAudioQueueProperty_IsRunning,&running,&size) == noErr,
              running != 0 else { throw NLERecording.Failure.interrupted }
        lock.lock(); defer { lock.unlock() }
        guard !failed else { throw NLERecording.Failure.interrupted }
        return (Double(count)/48000,peak)
    }
    func stop() {
        if let queue { AudioQueueStop(queue,true); AudioQueueDispose(queue,true); self.queue = nil }
        if let file { AudioFileClose(file); self.file = nil }
    }
    deinit { stop() }
}
