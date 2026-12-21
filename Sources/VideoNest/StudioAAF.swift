// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import AppKit

/// Immutable render plan. Clip boundaries and media use the mixer's
/// half-open intervals on one absolute sample grid, including at 29.97.
struct StudioAAF: Sendable {
    typealias Issue = SequenceExchange.Issue
    typealias Region = StudioAAFStorage.Region
    typealias Lane = StudioAAFStorage.Lane
    private let project: NLEProject
    private let sequence: NLESequence
    private let sources: [NLESource]
    private let tracks: [(NLETrack,[Region])]
    private let frames: Int64
    private let bytes: Int64
    private let handles: Int
    private let reference: Bool
    let report: String

    private static func label(_ name: String) -> String {
        String(decoding: name.utf16.prefix(100),as: UTF16.self)
            .components(separatedBy: .controlCharacters).joined(separator:" ")
    }

    init(_ snapshot: NLEProject, sequenceID: UUID, handles: Int = 0, reference: Bool = false) throws {
        guard (0...10).contains(handles) else { throw Issue("Choose up to 10 seconds per side.") }
        self.handles = handles
        self.reference = reference
        try snapshot.validate()
        guard let seq = snapshot.sequences.first(where: { $0.id == sequenceID }),
              seq.settings.sampleRate == 48_000, seq.settings.validAudioLayout,
              let count = NLETime.sampleIndex(atOrAfter: seq.duration, rate: 48_000),
              count > 0, count <= (Int64(UInt32.max)-44)/3 else {
            throw Issue("Use a nonempty 48 kHz timeline with less than 4 GB per mono WAV.")
        }
        let audio = seq.tracks.filter { $0.kind == .audio }
        let groups = seq.audioGroups ?? [:]
        let solo = audio.contains { $0.solo == true }, groupSolo = groups.values.contains(where: \.solo)
        var plan = [(NLETrack,[Region])](), cuts = 0, skipped = 0, ignored = 0
        var used = Set<UUID>()
        let durations = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0.duration) })
        let sample = NLETime.scale / 48_000
        var extra: Int64 = 0
        var limited = 0
        for track in audio {
            let group = track.audioBus.flatMap { groups[$0] }
            guard track.muted != true, !solo || track.solo == true, group?.mute != true, !groupSolo || group?.solo == true else {
                skipped += 1
                continue
            }
            var regions = [Region](), cursor: Int64 = 0
            var reel = [NLEClip]()
            var offset: Int64 = 0
            for clip in track.clips.sorted(by: { $0.start < $1.start }) {
                guard clip.reverse != true, clip.frozenAt == nil else { ignored += 1; continue }
                guard let start = NLETime.sampleIndex(atOrAfter: clip.start, rate: 48_000),
                      let end = NLETime.sampleIndex(atOrAfter: clip.end, rate: 48_000),
                      start >= cursor, end > start, end <= count else { throw Issue("Invalid AAF cut or clip shorter than one sample.") }
                if cursor < start { regions.append(Region(start: cursor, end: start, gap: true)) }
                var region = Region(start: start, end: end, gap: false)
                if handles > 0 {
                    guard (clip.audio?.offset ?? 0) == 0 else {
                        throw Issue("Commit audio offsets as timeline edits or use the printed mix.")
                    }
                    guard let total = durations[clip.sourceID] else { throw StudioWave.Failure.missing }
                    // Add whole samples, preserving each cut's fractional phase at 29.97.
                    let limit = Int64(handles) * 48_000
                    let linear = clip.duration == clip.sourceOut - clip.sourceIn && (clip.ramp ?? 0) == 0
                    let head = linear ? min(limit,clip.sourceIn/sample) : 0
                    let tail = linear ? min(limit,(total-clip.sourceOut)/sample) : 0
                    if head < limit || tail < limit { limited += 1 }
                    region.mediaStart = start + offset + head
                    region.head = head
                    region.tail = tail
                    var dry = NLEClip(sourceID:clip.sourceID, start:clip.start + offset*sample,
                                      sourceIn:clip.sourceIn-head*sample, sourceOut:clip.sourceOut+tail*sample,
                                      duration:clip.duration+(head+tail)*sample)
                    dry.audioIndex = clip.audioIndex
                    dry.ramp = clip.ramp
                    dry.preservePitch = clip.preservePitch
                    if let route = clip.audio?.studio, route.mapping != .automatic {
                        var routing = StudioSound()
                        routing.mapping = route.mapping
                        routing.routes = route.routes
                        dry.audio = NLEAudioSettings(studio:routing)
                    }
                    reel.append(dry)
                    offset += head+tail
                    extra += head+tail
                }
                regions.append(region)
                cursor = end
                used.insert(clip.sourceID)
            }
            guard !regions.isEmpty else { skipped += 1; continue }
            if cursor < count { regions.append(Region(start: cursor, end: count, gap: true)) }
            guard count+offset <= (Int64(UInt32.max)-45)/3 else { throw StudioWave.Failure.overflow }
            let media = NLETrack(id:track.id,name:track.name,kind:.audio,clips:reel)
            plan.append((handles == 0 ? track : media,regions))
            cuts += regions.count
        }
        guard !plan.isEmpty else { throw Issue("Add an active forward audio clip. Check Mute and Solo.") }
        let channels = seq.settings.channels
        let lanes = plan.count * channels
        guard lanes <= 128, cuts*channels <= 6500 else { throw Issue("Limit this AAF to 128 mono lanes and 6,500 regions including gaps.") }
        project = snapshot
        sequence = seq
        tracks = plan
        sources = snapshot.sources.filter { used.contains($0.id) }
        frames = count
        if reference && count > (Int64(UInt32.max)-128)/(4*Int64(channels)) { throw StudioWave.Failure.overflow }
        let size = (count*3+45)*Int64(lanes) + extra*3*Int64(channels) + (reference ? count*4*Int64(channels)+128 : 0)
        let detail = handles == 0 ? "Track mix, panning, processing and fades are printed. No source handles. Group processing is rendered per track." :
            "Dry clips with channel routing. Up to \(handles) s of extra source audio on each side will be shared. \(limited) cuts with reduced handles (source ends or retiming). Retimed clips have no handles. Fades, level changes and inserts are removed."
        bytes = size
        let estimate = ByteCountFormatter.string(fromByteCount:size,countStyle:.file)
        report = """
        \(plan.count) active tracks → \(lanes) mono WAVs · 48 kHz / 24-bit · about \(estimate)
        \(seq.settings.fpsNumerator)/\(seq.settings.fpsDenominator) fps · 00:00:00:00 NDF · \(count) samples on timeline
        \(skipped) empty, muted or excluded tracks. \(ignored) reverse or frozen clips omitted.

        \(detail)
        Picture, master, return and automation are excluded from AAF. \(reference ? "Reference.wav includes the full mix (32-bit float)." : "No reference mix.")

        Share the whole folder, including track names. Check relinking, channels and sync in the receiving editor. Verify import in your DAW before relying on this beta.
        """
    }

    private func header(_ frames: Int64) -> Data {
        var wav = Data()
        func text(_ s: String) { wav.append(contentsOf:s.utf8) }
        func word(_ n: Int64) { withUnsafeBytes(of: UInt16(n).littleEndian) { wav.append(contentsOf:$0) } }
        func dword(_ n: Int64) { withUnsafeBytes(of: UInt32(n).littleEndian) { wav.append(contentsOf:$0) } }
        text("RIFF"); dword(36+frames*3+frames%2); text("WAVEfmt "); dword(16)
        word(1); word(1); dword(48_000); dword(144_000); word(3); word(24)
        text("data"); dword(frames*3)
        return wav
    }

    private func render(_ track: NLETrack, regions: [Region], number: Int, in directory: URL) async throws -> [Lane] {
        let n = sequence.settings.channels
        var cuts = regions
        let mediaCount = frames + regions.reduce(Int64(0)) { $0 + $1.head + $1.tail }
        let waveHeader = header(mediaCount)
        var renderSequence = sequence
        if handles > 0 {
            renderSequence = NLESequence(name:"Source reel",settings:sequence.settings,tracks:[track])
        }
        let files = (1...n).map { String(format:"A%03d_C%02d.wav",number,$0) }
        var outputs = [FileHandle]()
        defer { for output in outputs { try? output.close() } }
        for file in files {
            let url = directory.appendingPathComponent(file)
            try waveHeader.write(to:url,options:.withoutOverwriting)
            let handle = try FileHandle(forWritingTo:url)
            outputs.append(handle)
            try handle.seekToEnd()
        }
        let mixer = try NLEAudioMixer(project: project, sequence: renderSequence, range: 0..<renderSequence.duration,
                                      wave: AudioWaveTarget(label: track.name, track:track.id))
        var cursor: Int64 = 0, index = 0
        while let block = try await mixer.nextSamples() {
            try Task.checkCancellation()
            guard block.count % n == 0, cursor + Int64(block.count/n) <= mediaCount else { throw StudioWave.Failure.length }
            var split = (0..<n).map { _ in [UInt8](repeating:0,count:block.count/n*3) }
            for i in 0..<(block.count/n) {
                if handles == 0 && cursor == cuts[index].end { index += 1 }
                for channel in 0..<n {
                    let x = block[i*n+channel]
                    guard abs(x) <= 1 else { throw Issue("AAF audio would clip. Lower the track level before retrying.") }
                    let value = Int32(min(8_388_607,(Double(x)*8_388_608).rounded()))
                    // Do not turn a ringing insert or crossfade tail into silence.
                    if handles == 0 && value != 0 { cuts[index].gap = false }
                    split[channel][i*3] = UInt8(truncatingIfNeeded:value)
                    split[channel][i*3+1] = UInt8(truncatingIfNeeded:value>>8)
                    split[channel][i*3+2] = UInt8(truncatingIfNeeded:value>>16)
                }
                cursor += 1
            }
            for c in 0..<n { try outputs[c].write(contentsOf:Data(split[c])) }
        }
        guard cursor == (handles == 0 ? frames : NLETime.sampleIndex(atOrAfter:renderSequence.duration,rate:48_000)) else { throw StudioWave.Failure.length }
        var lanes = [Lane]()
        for (c,file) in files.enumerated() {
            let handle = outputs[c]
            if cursor < mediaCount { try handle.truncate(atOffset:UInt64(44+mediaCount*3)); try handle.seekToEnd() }
            if mediaCount%2 == 1 { try handle.write(contentsOf:Data([0])) }
            try handle.synchronize()
            try handle.close()
            let audio = try AVAudioFile(forReading:directory.appendingPathComponent(file))
            let desc = audio.fileFormat.streamDescription.pointee
            guard audio.length == mediaCount, desc.mChannelsPerFrame == 1, desc.mSampleRate == 48_000,
                  desc.mBitsPerChannel == 24 else { throw StudioWave.Failure.length }
            let title = "A\(number) \(Self.label(track.name)) · \(Self.label(sequence.settings.outputNames[c]))"
            lanes.append(Lane(title:title,file:file,regions:cuts,fileLength:mediaCount,waveHeader:waveHeader))
        }
        return lanes
    }

    @concurrent func export(to destination: URL) async throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        guard destination.isFileURL, !fm.fileExists(atPath:destination.path),
              try parent.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal == true
        else { throw Issue("Choose a new AAF folder on a local disk.") }
        if let free = try parent.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Int64(free) < bytes+8_388_608 { throw Issue("Not enough space for the AAF and WAV files.") }
        for source in sources { try await NLEMedia.verify(source) }
        let temp = parent.appendingPathComponent(".\(UUID().uuidString).staging",isDirectory:true)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var committed = false
        defer { if !committed { try? fm.removeItem(at:temp) } }
        var lanes = [Lane]()
        for (i,pair) in tracks.enumerated() {
            try Task.checkCancellation()
            lanes += try await render(pair.0,regions:pair.1,number:i+1,in:temp)
        }
        if reference {
            try await StudioWave.write(project, sequence: sequence, ranges:[0..<sequence.duration],
                                       target: AudioWaveTarget(label:"Reference",bits:32),
                                       to:temp.appendingPathComponent("Reference.wav"))
        }
        let aaf = try StudioAAFStorage.encode(name:Self.label(sequence.name),lanes:lanes,summary:header(frames),length:frames)
        var summary = report + "\n\nRelative links · sample intervals [start,end)\n"
        for lane in lanes {
            summary += "\n\(lane.file) · \(lane.title)\n"
            for cut in lane.regions {
                summary += "\(cut.gap ? "Gap" : "Audio") \(cut.start)–\(cut.end)"
                if let source = cut.mediaStart { summary += " · file start \(source) · handles \(cut.head)/\(cut.tail) samples" }
                summary += "\n"
            }
        }
        try Data(summary.utf8).write(to:temp.appendingPathComponent("Transfer.txt"),options:.withoutOverwriting)
        try aaf.write(to:temp.appendingPathComponent("Timeline.aaf"),options:.withoutOverwriting)
        for source in sources { try await NLEMedia.verify(source) }
        try Task.checkCancellation()
        guard renamex_np(temp.path,destination.path,UInt32(RENAME_EXCL)) == 0 else {
            throw Issue("Could not save this AAF folder. Check the name and destination.")
        }
        committed = true
    }
}

extension SequenceEditor {
    func exportAAF78(handles: Int = 0) {
        guard ready, !closed, running == nil else { return }
        guard audioDrafts.count == 0 else { message = "Apply or discard audio previews before AAF export."; return }
        player.pause()
        viewer.pause()
        let snapshot = project, id = sequence.id
        busy = "Timeline exchange · Checking audio…"
        work = Task {
            defer { busy = nil }
            do {
                let plan = try await Task.detached { try StudioAAF(snapshot, sequenceID:id, handles:handles, reference:true) }.value
                try Task.checkCancellation()
                guard !closed, SequenceExchange.confirm("AAF Audio (Beta) · Transfer Report",plan.report,action:"Choose Folder…", guide: "exchange-send-sound-for-mixing-with-aaf-beta").0 else { return }
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.message = "Create a new folder for the AAF, mono WAVs, reference mix and transfer report."
                guard panel.runModal() == .OK, !closed, let base = panel.url else { return }
                let url = base.appendingPathComponent("VideoNest Audio " + UUID().uuidString.prefix(8),isDirectory:true)
                busy = "Timeline exchange · Rendering AAF audio…"
                try await plan.export(to:url)
                notice = "Exported \(url.lastPathComponent). Keep its files together."
            } catch is CancellationError {} catch { report(error) }
        }
    }
}
