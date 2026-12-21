// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension NLESource {
    /// Index of the first picture at or after a tick. The end index is
    /// useful for an exclusive Out even if audio outlasts the last image.
    func pictureIndex(atOrAfter time: Int64) -> Int {
        var lo = 0, hi = presentationTimes.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if presentationTimes[mid] < time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// A temporary reference to one timeline picture. Never persist Source viewer
/// state in the project or use a file name to identify an original.
struct NLEShot: Sendable {
    struct Issue: LocalizedError {
        let detail: String
        init(_ text: String) { detail = text }
        var errorDescription: String? { detail }
    }

    let generation: UInt64
    let sequenceID: UUID
    let trackName: String
    let trackCode: String
    let clip: NLEClip
    let original: NLESource
    let playhead: Int64
    let step: Int64

    init(project: NLEProject, selection: Set<UUID>, at time: Int64, generation: UInt64,
         replacing: Bool) throws {
        guard let sequence = project.sequences.first(where: { $0.id == project.activeSequenceID }) ?? project.sequences.first,
              let step = sequence.settings.frameDuration, step > 0,
              selection.count == 1, let id = selection.first,
              let track = sequence.tracks.first(where: { $0.kind == .video && $0.clips.contains { $0.id == id } }),
              let clip = track.clips.first(where: { $0.id == id }) else {
            throw Issue("Select one picture clip on a video track.")
        }
        guard let source = project.sources.first(where: { $0.id == clip.sourceID }),
              source.isStill != true, source.audioOnly != true, source.fingerprint != nil else {
            throw Issue("Select a movie clip with an original in Media.")
        }
        self.generation = generation
        self.sequenceID = sequence.id
        self.trackName = track.name
        let earlier = sequence.tracks.prefix { $0.id != track.id }
        self.trackCode = "V\(1 + earlier.filter { $0.kind == .video }.count)"
        self.clip = clip
        self.original = source
        self.playhead = time
        self.step = step
        if replacing {
            guard !track.locked, track.syncLocked != true else { throw Issue("Unlock \(track.name) first.") }
            guard track.hidden != true else { throw Issue("Show \(track.name) to compare pictures.") }
            guard clip.linkID == nil, clip.splitLink != true, clip.groupID == nil,
                  clip.syncID == nil, clip.syncOffset == nil else {
                throw Issue("Choose a standalone picture without linked audio, groups or sync bindings.")
            }
            // The incoming clip stores a transition at each shared cut.
            guard clip.transition == nil, clip.audioCrossfade == nil,
                  !track.clips.contains(where: { $0.start == clip.end && $0.transition != nil }) else {
                throw Issue("Remove transitions at both ends of this shot first.")
            }
            guard clip.duration == clip.sourceOut - clip.sourceIn,
                  clip.frozenAt == nil, clip.reverse != true, (clip.ramp ?? 0) == 0,
                  clip.transform == nil, clip.adjustments == nil, clip.pictureEffects == nil, clip.stabilization == nil, !clip.hasSelectiveEffects, !clip.advancedPicture, clip.keyframes?.isEmpty != false,
                  clip.audio == nil, clip.audioIndex == nil, clip.preservePitch != true,
                  clip.gain == 1, clip.opacity == 1, clip.scale == 1, clip.x == 0, clip.y == 0 else {
                throw Issue("Choose a normal-speed picture without effects or keyframes.")
            }
            guard clip.start % step == 0, clip.end % step == 0,
                  hasWholeFrames(source, from: clip.sourceIn, to: clip.sourceOut) else {
                throw Issue("Choose a shot with whole frames at the sequence frame rate.")
            }
        }
    }

    func matchedTime() throws -> Int64 {
        // Mirror NLEPicture, including holds, reverse and speed ramps. A clip
        // ending at the playhead has no local time and must never match.
        guard let time = clip.sourceTime(at: playhead) else {
            throw Issue("Move the playhead inside the selected picture, before its Out point.")
        }
        guard let pts = original.presentationTime(at: clip.frozenAt ?? time) else {
            throw Issue("The original has no picture at this position.")
        }
        return pts
    }

    func checkCurrent(generation: UInt64, selection: Set<UUID>, sequenceID: UUID) throws {
        guard generation == self.generation, selection == [clip.id], sequenceID == self.sequenceID else {
            throw Issue("Selection or project changed. Select the shot again.")
        }
    }

    // Reject partial frames and irregular timestamps anywhere in the used
    // span. Container duration alone can include a tail of audio only.
    private func hasWholeFrames(_ source: NLESource, from start: Int64, to end: Int64) -> Bool {
        guard start >= 0, start < end, end <= source.duration,
              end == source.duration || source.presentationTime(at: end) == end else { return false }
        let times = source.presentationTimes
        var lo = source.pictureIndex(atOrAfter: start)
        var expected = start
        while lo < times.count && times[lo] < end {
            guard times[lo] == expected, step <= end - expected else { return false }
            lo += 1
            expected += step
        }
        return expected == end
    }

    func proposedRange(source: NLESource, input: Int64, output: Int64) throws -> Range<Int64> {
        guard source.isStill != true, source.audioOnly != true, source.fingerprint != nil else {
            throw Issue("Choose an original movie from Media.")
        }
        guard input >= 0, output > input, output <= source.duration else {
            throw Issue("Set In before Out within the movie.")
        }
        let available = output - input
        guard available >= clip.duration else {
            let missing = (clip.duration - available - 1) / step + 1
            throw Issue("Short by \(missing) frame\(missing == 1 ? "" : "s"). Move In earlier or extend Out.")
        }
        let end = input + clip.duration
        guard source.id != original.id || input != clip.sourceIn else {
            throw Issue("Choose another movie or set a different In.")
        }
        guard hasWholeFrames(source, from: input, to: end) else {
            throw Issue("Choose whole frames at the sequence frame rate.")
        }
        return input..<end
    }

    /// Recheck the target and the exact proposed range at commit time. Only
    /// three fields change. Retain the clip ID, name, anchors and all tracks.
    func replacing(in project: NLEProject, selection: Set<UUID>, generation: UInt64,
                   source: NLESource, input: Int64, output: Int64) throws -> NLEProject {
        let current = try Self(project: project, selection: selection, at: playhead,
                               generation: generation, replacing: true)
        try checkCurrent(generation: generation, selection: selection, sequenceID: current.sequenceID)
        guard current.clip == clip, current.original == original, current.step == step,
              project.sources.contains(source),
              let s = project.sequences.firstIndex(where: { $0.id == sequenceID }),
              let t = project.sequences[s].tracks.firstIndex(where: { $0.clips.contains(clip) }),
              let c = project.sequences[s].tracks[t].clips.firstIndex(of: clip) else {
            throw Issue("Choose an unchanged picture and a movie already in Media.")
        }
        let range = try proposedRange(source: source, input: input, output: output)
        var next = project
        next.sequences[s].tracks[t].clips[c].sourceID = source.id
        next.sequences[s].tracks[t].clips[c].sourceIn = range.lowerBound
        next.sequences[s].tracks[t].clips[c].sourceOut = range.upperBound
        try next.validate()
        return next
    }
}
