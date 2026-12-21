// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Synchronization

struct NLEExportOptions: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case render, audio, copy, remix, mp4, hevc, proRes, proResHQ
        var fileExtension: String { self == .mp4 ? "mp4" : "mov" }
        var rendered: Bool { self == .render || self == .mp4 || self == .hevc || professional }
        var professional: Bool { self == .proRes || self == .proResHQ }
        var title: String {
            switch self {
            case .render: "H.264 · MOV"
            case .mp4: "H.264 · MP4"
            case .hevc: "HEVC · MOV"
            case .proRes: "ProRes 422 · MOV"
            case .proResHQ: "ProRes 422 HQ · MOV"
            case .audio: "PCM audio · MOV"
            case .copy: "H.264 + PCM copy · MOV"
            case .remix: "H.264 copy + PCM mix · MOV"
            }
        }
        func outputDepth(_ format: NLESettings) -> Int {
            professional || (self == .hevc && format.bitDepth == 10) ? 10 : 8
        }
        func videoBytesPerSecond(_ format: NLESettings, bitrate: Int) -> Double {
            if self == .audio { return 0 }
            guard professional else { return Double(bitrate) / 8 }
            let pixels = Double(format.width) * Double(format.height)
            let fps = Double(format.fpsNumerator) / Double(max(1, format.fpsDenominator))
            return pixels * fps * (self == .proResHQ ? 0.48 : 0.33)
        }
    }
    var editRevision: String?
    var wav: AudioWaveTarget?
    var sidecar: Bool?
    var fileExtension: String { sidecar == true ? "srt" : wav != nil ? "wav" : mode.fileExtension }
    var label: String { sidecar == true ? "Subtitles · SRT" : wav.map { "WAV · " + $0.label } ?? mode.title }
    var mode = Mode.render
    var bitrate = 8_000_000
    var ranges: [Range<Int64>] = []

    /// One margin for projected size and queue checks.
    static func requiredSpace(estimate bytes: Int64) -> Int64 {
        bytes + bytes / 20 + 1_048_576
    }

    static func availableSpace(at target: URL) -> Int64? {
        let folder = target.deletingLastPathComponent()
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
    }

    // Both the review and the queue show the expected file size. The queue
    // uses additional headroom only when checking disk capacity.
    func estimatedBytes(seconds: Double, format: NLESettings, hasAudio: Bool) -> Int64 {
        if sidecar == true { return 8_388_608 }
        let audio = hasAudio ? Double((mode == .mp4 ? 12_000 : format.sampleRate * 4) * format.channels) : 0
        let video = mode.videoBytesPerSecond(format, bitrate: bitrate)
        return Int64(min(8e18, max(0, seconds * (video + audio))))
    }
}

/// One frozen revision. The running task and its source reservations outlive
/// the editor. Closing a window or dropping a waiter does not cancel the job.
actor NLEExportJob {
    enum Status: Equatable, Sendable {
        case ready, running(Double), completed(URL), cancelled, failed(String)
    }

    enum Failure: LocalizedError {
        case state, range, source(String), destination
        var errorDescription: String? {
            switch self {
            case .state: "This export cannot be started or awaited in its current state."
            case .range: "Choose a non-empty interval inside the sequence."
            case .source(let name): "Check the original or relink it before exporting: \(name)."
            case .destination: "The export folder changed or the name is already in use."
            }
        }
    }

    struct Part: Sendable {
        let destination: URL
        let range: Range<Int64>
        let sources: [NLESource]
    }

    let id = UUID()
    let project: NLEProject
    let sequenceID: UUID
    let range: Range<Int64>
    let destination: URL
    let sources: [NLESource]
    private let folder: [Int64]
    let destinations: [URL]
    let parts: [Part]
    let options: NLEExportOptions
    private var beforePublish: (@Sendable (URL) async throws -> Void)?
    func setBeforePublish(_ callback: @escaping @Sendable (URL) async throws -> Void) throws {
        guard status == .ready, beforePublish == nil else { throw Failure.state }
        beforePublish = callback
    }
    func verifiedForPublication(_ temporary: URL) async throws {
        try await beforePublish?(temporary)
    }
    private let stamps: [UUID: [Int64]]
    private(set) var completedCount = 0
    private(set) var status = Status.ready
    private var task: Task<URL, Error>?

    private static let jobs = Mutex<[UUID: NLEExportJob]>([:])

    static var activeJobs: [NLEExportJob] { jobs.withLock { Array($0.values) } }

    // A paused or waiting export reserves originals even while it has no
    // running writer. This registry does not instantiate the queue on launch.
    private static let reservations = Mutex<[UUID: [NLESource]]>([:])
    static func reserve(_ sources: [NLESource], owner: UUID) {
        reservations.withLock { $0[owner] = sources.isEmpty ? nil : sources }
    }

    static func reservedSources() -> [NLESource] {
        reservations.withLock { $0.values.flatMap { $0 } }
    }

    static func activeSources() -> [NLESource] {
        var seen = Set<URL>()
        return (activeJobs.flatMap(\.sources) + reservedSources()).filter { seen.insert($0.url).inserted }
    }

    /// One movie per V1 occurrence, in timeline order. Include all visible
    /// layers, titles and mixed audio from the same interval as movie export.
    static func separateClips(project: NLEProject, sequenceID: UUID, to folder: URL) throws -> NLEExportJob {
        try NLEExportJob(project: project, sequenceID: sequenceID, to: folder, range: nil, separate: true)
    }

    init(project: NLEProject, sequenceID: UUID, to url: URL, range: Range<Int64>? = nil,
         separate: Bool = false, options: NLEExportOptions = NLEExportOptions(),
         files: [(String, Range<Int64>)] = []) throws {
        self.options = options
        try project.validate()
        guard let sequence = project.sequences.first(where: { $0.id == sequenceID }) else { throw Failure.range }
        guard !sequence.settings.isHLG || options.mode == .hevc || options.mode == .audio || options.sidecar == true
        else { throw NLESmartRender.Failure("HLG movies require HEVC Main 10. For SDR, change the sequence color space to Rec.709.") }
        guard (100_000...200_000_000).contains(options.bitrate),
              options.ranges.isEmpty || (!separate && (options.mode.rendered || options.mode == .audio)),
              options.ranges.allSatisfy({ !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= sequence.duration }),
              options.ranges.reduce(Int128(0), { $0 + Int128($1.count) }) < Int128(Int64.max)
        else { throw Failure.range }
        let interval = range ?? 0..<sequence.duration
        guard interval.lowerBound >= 0, !interval.isEmpty, interval.upperBound <= sequence.duration
        else { throw Failure.range }
        let destination = url.standardizedFileURL
        guard url.isFileURL, url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              !url.path.utf8.contains(0), separate || destination.pathExtension.lowercased() == options.fileExtension
        else { throw Failure.destination }

        guard options.wav == nil || (options.mode == .audio && options.sidecar != true),
              options.sidecar != true || (options.mode == .audio && options.ranges.isEmpty && !separate),
              options.mode != .mp4 || (sequence.settings.channels <= 2 && sequence.settings.sampleRate <= 48_000)
        else { throw Failure.state }
        let sourceMap = SourceMap(sequence, sources: project.sources, audioOnly: options.mode == .audio)
        func part(_ path: URL, _ span: Range<Int64>) -> Part {
            Part(destination: path, range: span,
                 sources: options.sidecar == true ? [] : sourceMap.sources(in: options.ranges.isEmpty ? [span] : options.ranges))
        }
        let plan: [Part]
        if separate && !files.isEmpty {
            guard Self.duplicateName(in: files) == nil else { throw Failure.destination }
            plan = try files.map { name, region in
                guard region.lowerBound >= 0, !region.isEmpty, region.upperBound <= sequence.duration,
                      name.utf8.count <= 250, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
                      !name.utf8.contains(0), name.hasSuffix("." + options.fileExtension)
                else { throw Failure.destination }
                return part(destination.appendingPathComponent(name, isDirectory: false), region)
            }
        } else if separate {
            guard let track = sequence.tracks.first(where: { $0.kind == .video }), !track.clips.isEmpty
            else { throw Failure.range }
            plan = track.clips.sorted { $0.start < $1.start }.enumerated().map { index, clip in
                let name = Self.filename(index + 1, title: clip.name) + "." + options.fileExtension
                return part(destination.appendingPathComponent(name, isDirectory: false), clip.start..<clip.end)
            }
        } else {
            plan = [part(destination, interval)]
        }
        let ids = Set(plan.flatMap(\.sources).map(\.id))
        let inputs = project.sources.filter { ids.contains($0.id) }
        stamps = try Dictionary(uniqueKeysWithValues: inputs.map {
            guard $0.fingerprint?.isEmpty == false else { throw Failure.source($0.url.lastPathComponent) }
            return ($0.id, try Self.sourceStamp($0))
        })
        let directory = try Self.targetStamp(plan[0].destination)
        for item in plan.dropFirst() {
            guard try Self.targetStamp(item.destination) == directory else { throw Failure.destination }
        }
        folder = directory
        parts = plan
        destinations = plan.map(\.destination)
        self.destination = destination
        self.project = project
        self.sequenceID = sequenceID
        self.range = interval
        self.sources = inputs
    }

    /// One definition of a name collision for both the sheet and the frozen job.
    static func duplicateName(in files: [(String, Range<Int64>)]) -> String? {
        var names = Set<String>()
        for (name, _) in files {
            if !names.insert(name.decomposedStringWithCanonicalMapping.lowercased()).inserted { return name }
        }
        return nil
    }

    /// The preflight and writer must both count an outgoing blend tail when
    /// a marked range starts in the incoming clip.
    struct SourceMap {
        private let clips: [NLEClip]
        private let table: [UUID: NLESource]
        private var extendedEnds = [UUID: Int64]()

        init(_ sequence: NLESequence, sources: [NLESource], audioOnly: Bool = false) {
            clips = sequence.tracks.filter { !audioOnly || $0.kind == .audio }.flatMap(\.clips)
            table = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
            for track in sequence.tracks {
                var previous: NLEClip?
                for clip in track.clips.sorted(by: { $0.start < $1.start }) {
                    if let length = clip.transition?.duration ?? clip.audioCrossfade,
                       let previous, previous.end == clip.start {
                        // History starts *after* the outgoing blend ends. A range
                        // can need both the transition and the ensuing effect.
                        let priorEnd = extendedEnds[previous.id] ?? clip.start
                        extendedEnds[previous.id] = priorEnd + min(max(0, length), .max - priorEnd)
                    }
                    if track.kind == .audio {
                        let lookback = sequence.audioLookback(for: clip, bus: track.audioBus)
                        extendedEnds[clip.id] = clip.end + min(max(0, lookback), .max - clip.end)
                    }
                    previous = clip
                }
            }
        }

        func sources(in ranges: [Range<Int64>]) -> [NLESource] {
            var ids = Set<UUID>()
            return clips.compactMap { clip in
                guard ranges.contains(where: {
                    clip.start < $0.upperBound && (extendedEnds[clip.id] ?? clip.end) > $0.lowerBound
                }), ids.insert(clip.sourceID).inserted else { return nil }
                return table[clip.sourceID]
            }
        }
    }

    private static func filename(_ number: Int, title: String) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let cleaned = title.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var stem = ""
        for character in cleaned.decomposedStringWithCanonicalMapping {
            if stem.utf8.count + character.utf8.count > 180 { break }
            stem.append(character)
        }
        return String(format: "%03d - ", number) + (stem.isEmpty ? "Scene" : stem)
    }

    func start() throws {
        guard status == .ready else { throw Failure.state }
        let targets = Set(destinations)
        try Self.jobs.withLock { jobs in
            guard !jobs.values.contains(where: { !targets.isDisjoint(with: $0.destinations) })
            else { throw Failure.destination }
            jobs[id] = self
        }
        status = .running(0)
        task = Task {
            defer { Self.jobs.withLock { $0[id] = nil } }
            do {
                // Check the whole batch before the first write. Each individual
                // result is staged and published exclusively, including late races.
                for part in parts { try checkStamps(part) }
                let picture = try NLEPicture(project, sequenceID: sequenceID)
                for part in parts {
                    try Task.checkCancellation()
                    if options.sidecar == true {
                        try await writeCaptions(part, sequence: picture.sequence)
                    } else {
                        try await NLEWriter.render(self, part: part, picture: picture)
                    }
                    completedCount += 1
                }
                status = .completed(destination)
                return destination
            } catch {
                if Task.isCancelled || error is CancellationError {
                    status = .cancelled
                    throw CancellationError()
                }
                status = .failed(error.localizedDescription)
                throw error
            }
        }
    }

    private func writeCaptions(_ part: Part, sequence: NLESequence) async throws {
        let span = part.range
        let cues = sequence.marks.compactMap { mark -> NLEMark? in
            guard mark.subtitle == true, mark.start < span.upperBound, mark.end > span.lowerBound else { return nil }
            var cue = mark
            cue.start = max(mark.start, span.lowerBound) - span.lowerBound
            cue.end = min(mark.end, span.upperBound) - span.lowerBound
            return cue
        }
        guard !cues.isEmpty else { throw SequenceText.Failure("No subtitles in the selected interval.") }
        let data = try SequenceText.encode(cues, format: .srt)
        let output = try MovieDestination(part.destination, extension: "srt")
        try data.write(to: output.temporary, options: .withoutOverwriting)
        try output.seal()
        guard try Data(contentsOf: output.temporary) == data else { throw Failure.destination }
        try checkStamps(part)
        try await verifiedForPublication(output.temporary)
        try Task.checkCancellation()
        try output.publish()
    }

    func cancel() {
        if status == .ready { status = .cancelled }
        task?.cancel()
    }

    func wait() async throws -> URL {
        if status == .cancelled { throw CancellationError() }
        guard let task else { throw Failure.state }
        return try await task.value
    }

    func report(_ fraction: Double) {
        let total = (Double(completedCount) + fraction) / Double(parts.count)
        if case .running(let prior) = status, total > prior { status = .running(total) }
    }

    nonisolated func verify(_ part: Part) async throws {
        try checkStamps(part)
        for source in part.sources {
            try Task.checkCancellation()
            try await NLEMedia.verify(source)
        }
        try checkStamps(part)
    }

    // Hashing several originals takes time. Recheck all paths together,
    // including the first one, after the last content check has completed.
    private nonisolated func checkStamps(_ part: Part) throws {
        try Task.checkCancellation()
        for source in part.sources {
            guard try Self.sourceStamp(source) == stamps[source.id] else { throw Failure.source(source.url.lastPathComponent) }
        }
        guard try Self.targetStamp(part.destination) == folder else { throw Failure.destination }
    }

    private static func sourceStamp(_ source: NLESource) throws -> [Int64] {
        guard let stamp = NLEImport.identity(source.url) else { throw Failure.source(source.url.lastPathComponent) }
        return stamp
    }

    private static func targetStamp(_ url: URL) throws -> [Int64] {
        var entry = stat()
        guard lstat(url.path, &entry) != 0, errno == ENOENT,
              stat(url.deletingLastPathComponent().path, &entry) == 0, entry.st_mode & S_IFMT == S_IFDIR
        else { throw Failure.destination }
        return [Int64(entry.st_dev), Int64(bitPattern: entry.st_ino)]
    }
}
