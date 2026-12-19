// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

enum SequenceSync {
    enum Mode: String, CaseIterable, Sendable {
        case external = "External Sync"
        case replace = "Replace Audio"
        case music = "Background Music"
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    struct Input: Sendable {
        let source: NLESource
        let span: Range<Int64>
        let audioIndex: Int

        var clip: NLEClip {
            var part = NLEClip(sourceID: source.id, start: 0, sourceIn: span.lowerBound, sourceOut: span.upperBound)
            part.audioIndex = audioIndex
            return part
        }

        @concurrent static func open(_ url: URL, project: NLEProject, index: Int = 0) async throws -> Self {
            let source: NLESource
            if let known = project.sources.first(where: { $0.url.standardized == url.standardized }) {
                try await NLEMedia.verify(known)
                source = known
            } else { source = try await NLEImport.scan(url) }
            let tracks = try await NLEImport.restrictedAsset(url).loadTracks(withMediaType: .audio)
            guard tracks.indices.contains(index) else { throw Failure("Choose a recording with an audio track.") }
            let range = try await tracks[index].load(.timeRange)
            let scale = CMTimeScale(NLETime.scale)
            let from = range.start.convertScale(scale, method: .roundHalfAwayFromZero)
            let to = range.end.convertScale(scale, method: .roundHalfAwayFromZero)
            let lower = max(0, from.value), upper = min(to.value, source.duration)
            guard from.isNumeric, to.isNumeric, upper > lower else { throw Failure("No usable sound interval.") }
            return Self(source: source, span: lower..<upper, audioIndex: index)
        }
    }

    struct Plan: Sendable {
        let project: NLEProject
        let clip: NLEClip
        let track: UUID
        let span: Range<Int64>
        let leadingGap, trailingGap: Int64
        let headTrim, tailTrim: Int64
        let changedMarks: Int
        let unlinked: Bool
        let inaudible: Bool

        var audition: Range<Int64> {
            let start = max(span.lowerBound, clip.start - NLETime.scale)
            let end = min(span.upperBound, Int64(clamping: Int128(start) + Int128(15 * NLETime.scale)))
            return start..<end
        }
    }

    static func reference(_ id: UUID, in sequence: NLESequence) -> NLEClip? {
        let sound = sequence.tracks.filter { $0.kind == .audio }.flatMap(\.clips)
        if let match = sound.first(where: { $0.id == id }) { return match }
        guard let clip = sequence.tracks.flatMap(\.clips).first(where: { $0.id == id }) else { return nil }
        if let link = clip.linkID, let part = sound.first(where: { $0.linkID == link }) { return part }
        return clip
    }

    static func plan(_ project: NLEProject, sequenceID: UUID, input: Input, mode: Mode,
                     reference: UUID?, offset: Int64, gain: Double, trimMusic: Bool = true, duckMusic: Bool = false) throws -> Plan {
        guard let index = project.sequences.firstIndex(where: { $0.id == sequenceID }),
              input.span.lowerBound >= 0, input.span.upperBound <= input.source.duration,
              !input.span.isEmpty, gain >= 0, gain.isFinite else { throw NLEProject.Failure.invalidEdit }
        var copy = project
        if let existing = copy.sources.first(where: { $0.id == input.source.id }) {
            guard existing == input.source else { throw NLEProject.Failure.invalidEdit }
        } else { copy.sources.append(input.source) }
        var seq = copy.sequences[index]
        let all = seq.tracks.flatMap(\.clips)
        let chosen = all.first { $0.id == reference }
        let target: Range<Int64>
        let origin: Int128
        let length = input.span.upperBound - input.span.lowerBound
        if mode == .music {
            guard offset >= 0, offset <= Int64.max - length else { throw Failure("Enter a valid music start time.") }
            origin = Int128(offset)
            let end = trimMusic && seq.duration > 0 ? seq.duration : max(seq.duration, offset + length)
            guard end > offset else { throw Failure("Choose a start before the end or allow the music to extend the sequence.") }
            target = 0..<end
        } else {
            guard let chosen else { throw Failure("Select the clip to sync or replace.") }
            let ids = seq.related([chosen.id])
            guard !seq.tracks.contains(where: { row in row.locked && row.clips.contains { ids.contains($0.id) } })
            else { throw Failure("Unlock the linked or grouped tracks before changing this clip.") }
            target = chosen.start..<chosen.end
            origin = Int128(chosen.start) + Int128(offset)
        }
        let start = max(Int128(target.lowerBound), origin)
        let end = min(Int128(target.upperBound), origin + Int128(length))
        guard start < end else { throw Failure("This offset leaves no overlapping audio. Try a smaller offset.") }
        let cut = Int64(start - origin)
        let span = Int64(end - start)
        let lo = input.span.lowerBound + cut
        var clip = NLEClip(sourceID: input.source.id, start: Int64(start), sourceIn: lo, sourceOut: lo + span, gain: gain)
        clip.name = input.source.url.deletingPathExtension().lastPathComponent
        clip.audioIndex = input.audioIndex
        if mode == .music { clip.audio = NLEAudioSettings(role: .music, duck: duckMusic) }
        let whole = clip.start == target.lowerBound && clip.end == target.upperBound
        var affected = 0
        var unlinked = false
        let trackID: UUID
        if mode == .replace {
            guard let chosen, let old = Self.reference(chosen.id, in: seq),
                  let row = seq.tracks.firstIndex(where: { $0.kind == .audio && $0.clips.contains(old) }),
                  let slot = seq.tracks[row].clips.firstIndex(where: { $0.id == old.id })
            else { throw Failure("Choose an audio clip or a picture with linked audio.") }
            trackID = seq.tracks[row].id
            clip.id = old.id
            clip.groupID = old.groupID
            if whole { clip.linkID = old.linkID }
            seq.tracks[row].clips[slot] = clip
            if !whole, let link = old.linkID {
                unlinked = true
                // An older multi-mic link may still have another sound part.
                let audioRemains = seq.tracks.contains { $0.kind == .audio && $0.clips.contains { $0.linkID == link } }
                if !audioRemains {
                    for i in seq.tracks.indices {
                        for j in seq.tracks[i].clips.indices where seq.tracks[i].clips[j].linkID == link {
                            seq.tracks[i].clips[j].linkID = nil
                        }
                    }
                }
            }
            // Keep each attached mark on the same sequence frames. Only marks
            // inside the retained audio interval can remain clip-local.
            let delta = clip.start - old.start
            seq.marks = seq.marks.compactMap { mark in
                guard mark.anchor == .clip(old.id) else { return mark }
                let lower = max(0, mark.start - delta), upper = min(clip.duration, mark.end - delta)
                if lower != mark.start || upper != mark.end { affected += 1 }
                guard upper > lower else { return nil }
                var replacement = mark
                replacement.start = lower
                replacement.end = upper
                return replacement
            }
        } else {
            if mode == .external, whole, let chosen,
               let row = seq.tracks.firstIndex(where: { $0.kind == .video && $0.clips.contains(chosen) }),
               let slot = seq.tracks[row].clips.firstIndex(where: { $0.id == chosen.id }) {
                let link = chosen.linkID ?? UUID()
                seq.tracks[row].clips[slot].linkID = link
                clip.linkID = link
            }
            let track = NLETrack(name: mode == .music ? "Music" : "External Sync", kind: .audio, clips: [clip])
            trackID = track.id
            seq.tracks.append(track)
        }
        copy.sequences[index] = seq
        try NLEDocument.validate(copy)
        let solo = seq.tracks.contains { $0.kind == .audio && $0.solo == true }
        let silent = seq.tracks.contains { $0.id == trackID && ($0.muted == true || (solo && $0.solo != true) || $0.gain == 0) }
        return Plan(project: copy, clip: clip, track: trackID, span: target,
                    leadingGap: clip.start - target.lowerBound, trailingGap: target.upperBound - clip.end,
                    headTrim: cut, tailTrim: length - cut - span, changedMarks: affected,
                    unlinked: unlinked, inaudible: silent)
    }
}
