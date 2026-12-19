// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

enum SequenceImport {
    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func ticks(_ seconds: Double) -> Int64 {
        Int64((seconds * Double(NLETime.scale)).rounded())
    }

    /// Keep a v1 project readable in Quick Edit. Never overwrite it in place.
    @concurrent static func migrate(_ timeline: EditTimeline) async throws -> NLEProject {
        let settings = timeline.settings
        guard !settings.audioOnly else {
            throw Issue("Audio-only output cannot retain picture edits. Turn off Audio Only or export a separate audio copy and add it in Studio.")
        }
        let turns = (settings.quarterTurns % 4 + 4) % 4
        let box = settings.crop
        var (l, t, r, b) = (box.minX, box.minY, 1 - box.maxX, 1 - box.maxY)
        // Quick Edit crops before orientation. Studio stores margins on the displayed axes.
        for _ in 0..<turns { (l, t, r, b) = (b, l, t, r) }
        if settings.flipHorizontal { swap(&l, &r) }
        let geometry = NLETransform(rotation: Double(turns * 90), flipX: settings.flipHorizontal,
                                    left: l, right: r, top: t, bottom: b)
        guard geometry.valid else { throw Issue("Adjust the crop or export a separate copy first.") }
        var sources = [NLESource]()
        var sourceIndices = [URL: Int]()
        var sourceBudget = NLEDocument.payloadLimit
        var pictures = [NLEClip](), sound = [NLEClip]()
        var cursor: Int64 = 0
        var format = NLESettings()
        var audible = Set<UUID>()
        for segment in timeline.clips {
            try Task.checkCancellation()
            guard CacheStamp(segment.url) == segment.stamp else { throw NLEImport.Failure.changed }
            let source: NLESource
            if let index = sourceIndices[segment.url] { source = sources[index] }
            else {
                source = try await NLEImport.scan(segment.url)
                guard CacheStamp(segment.url) == segment.stamp else { throw NLEImport.Failure.changed }
                // Stop a large selection before accumulating more frame
                // indexes than any one saved document can hold.
                sourceBudget -= try JSONEncoder().encode(source).count
                guard sourceBudget > 0 else { throw NLEDocument.Failure.capacity }
                let asset = NLEImport.restrictedAsset(segment.url)
                if sources.isEmpty, let track = try await asset.loadTracks(withMediaType: .video).first {
                    let size = try await track.load(.naturalSize)
                    let rotation = try await track.load(.preferredTransform)
                    let canvas = try ClipExport.Layout(size: size, transform: rotation, settings: settings, canvas: .zero).canvas
                    guard max(canvas.width, canvas.height) <= 8192 else { throw Issue("Choose a lower resolution before continuing in Studio.") }
                    format.width = Int(canvas.width)
                    format.height = Int(canvas.height)
                    let fps = try await track.load(.nominalFrameRate)
                    if let rate = NLESettings.matchedRate(Double(fps)) {
                        format.fpsNumerator = rate.0
                        format.fpsDenominator = rate.1
                    }
                }
                if let index = settings.audioIndex {
                    let tracks = try await asset.loadTracks(withMediaType: .audio)
                    if tracks.indices.contains(index), try await tracks[index].load(.isDecodable) {
                        audible.insert(source.id)
                    } else if index != 0 || !tracks.isEmpty {
                        throw Issue("Check the selected audio track for \(segment.url.lastPathComponent) or export a separate copy first.")
                    }
                }
                sourceIndices[segment.url] = sources.count
                sources.append(source)
            }
            let withSound = audible.contains(source.id)
            var clip = NLEClip(sourceID: source.id, start: cursor, sourceIn: ticks(segment.startSeconds),
                               sourceOut: min(source.duration, ticks(segment.endSeconds)), linkID: withSound ? UUID() : nil)
            if geometry != NLETransform() { clip.transform = geometry }
            pictures.append(clip)
            if withSound {
                var audio = clip
                audio.id = UUID()
                audio.transform = nil
                if let index = settings.audioIndex, index != 0 { audio.audioIndex = index }
                sound.append(audio)
            }
            guard pictures.count + sound.count <= NLEDocument.clipLimit else { throw NLEDocument.Failure.capacity }
            cursor = clip.end
        }
        let marks = timeline.ranges.enumerated().map { index, range in
            NLEMark(id: range.id, anchor: .sequence, start: ticks(range.start),
                    end: ticks(range.end), text: "Range \(index+1)")
        }
        let sequence = NLESequence(name: "Sequence 1", settings: format, tracks: [
            .init(name: "V1", kind: .video, clips: pictures), .init(name: "V2", kind: .video),
            .init(name: "A1", kind: .audio, clips: sound), .init(name: "A2", kind: .audio)
        ], marks: marks)
        let project = NLEProject(sources: sources, sequences: [sequence])
        try NLEDocument.validate(project)
        return project
    }

    @concurrent static func read(_ url: URL, store: NLEDocumentStore) async throws -> NLEDocument? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 7) == Data("VNEDIT ".utf8) else { return nil }
        return try store.open(url, remember: true)
    }
}
