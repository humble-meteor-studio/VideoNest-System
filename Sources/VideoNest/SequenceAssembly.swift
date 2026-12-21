// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// Materialized groups use the same picture and sound graph as normal edits.
/// Refresh is explicit and atomic so a source edit cannot silently rewrite a cut.
enum SequenceAssembly {
    typealias Issue = SequenceImport.Issue

    private static func check(_ seq: NLESequence, clips ids: Set<UUID>) throws {
        for row in seq.tracks {
            var previous = false
            for clip in row.clips.sorted(by: { $0.start < $1.start }) {
                let selected = ids.contains(clip.id)
                if selected && row.locked { throw Issue("Unlock the selected tracks first.") }
                if previous != selected && (clip.transition != nil || clip.audioCrossfade != nil) {
                    throw Issue("Include both sides of each transition.")
                }
                previous = selected
            }
        }
        for mark in seq.marks {
            if case let .clip(id) = mark.anchor, ids.contains(id) {
                throw Issue("Move clip markers to the sequence before nesting.")
            }
        }
        guard seq.related(ids) == ids else { throw Issue("Include all linked picture and sound clips.") }
    }

    private static func verify(_ child: NLESequence, in parent: NLESequence, project: NLEProject) throws {
        guard child.duration > 0, child.settings == parent.settings else {
            throw Issue("Use a nonempty sequence with matching timeline settings.")
        }
        guard child.marks.isEmpty, !child.hasPictureLayers, child.mastering?.bypass != false,
              !child.tracks.contains(where: { $0.solo == true }) else {
            throw Issue("Bypass mastering and use a sequence without markers, titles, adjustment layers or solo tracks.")
        }
        var pending = [child.id], seen = Set<UUID>()
        let index = Dictionary(uniqueKeysWithValues: project.sequences.map { ($0.id, $0) })
        while let id = pending.popLast() {
            guard id != parent.id else { throw Issue("A sequence cannot contain itself.") }
            if seen.insert(id).inserted, let seq = index[id] {
                pending += seq.tracks.flatMap { $0.clips.compactMap(\.nestedSequence) }
            }
        }
    }

    @discardableResult
    static func compound(_ project: inout NLEProject, index: Int, selection: Set<UUID>, name: String) throws -> UUID {
        var parent = project.sequences[index]
        let ids = parent.related(selection)
        let clips = parent.tracks.flatMap(\.clips).filter { ids.contains($0.id) }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let start = clips.map(\.start).min(), clips.count == ids.count else {
            throw Issue("Name the compound and select clips on the timeline.")
        }
        try check(parent, clips: ids)
        guard !clips.contains(where: { $0.nestedSequence != nil || $0.angleCut == true }) else {
            throw Issue("Detach existing compounds first, or nest the whole sequence.")
        }
        var child = parent.duplicate()
        child.resumePosition = nil
        child.cameraAngles = nil
        child.mastering = nil
        child.pictureLayers = nil
        child.marks = []
        child.name = title
        let group = UUID()
        for row in parent.tracks.indices {
            var parts = [NLEClip]()
            for i in parent.tracks[row].clips.indices where ids.contains(parent.tracks[row].clips[i].id) {
                var clip = child.tracks[row].clips[i]
                clip.start -= start
                parts.append(clip)
                parent.tracks[row].clips[i].groupID = group
                parent.tracks[row].clips[i].nestedSequence = child.id
                parent.tracks[row].clips[i].nestedTrack = child.tracks[row].id
                parent.tracks[row].clips[i].name = title
            }
            child.tracks[row].clips = parts
        }
        child.tracks.removeAll { $0.clips.isEmpty }
        try verify(child, in: parent, project: project)
        var next = project
        next.sequences[index] = parent
        next.sequences.append(child)
        try NLEDocument.validate(next)
        project = next
        return child.id
    }

    private static func placed(_ input: NLETrack, master: NLESequence, row: UUID, group: UUID,
                               at tick: Int64) -> [NLEClip] {
        input.clips.map { clip in
            var item = clip
            item.name = master.name
            item.start += tick
            item.groupID = group
            item.nestedSequence = master.id
            item.nestedTrack = row
            item.angleCut = nil
            return item
        }
    }

    @discardableResult
    static func nest(_ project: inout NLEProject, index: Int, source: UUID, at tick: Int64) throws -> UUID {
        var parent = project.sequences[index]
        guard let child = project.sequences.first(where: { $0.id == source }), tick >= 0,
              tick <= Int64.max - child.duration else { throw Issue("Choose a valid source sequence and start time.") }
        try verify(child, in: parent, project: project)
        let group = UUID()
        let copy = child.duplicate()
        for i in copy.tracks.indices where !copy.tracks[i].clips.isEmpty {
            var track = copy.tracks[i]
            track.locked = false
            track.name = child.name + " · " + track.name
            track.clips = placed(track, master: child, row: child.tracks[i].id, group: group, at: tick)
            parent.tracks.append(track)
        }
        var next = project
        next.sequences[index] = parent
        try NLEDocument.validate(next)
        project = next
        return group
    }

    static func change(_ project: inout NLEProject, index: Int, group: UUID, detach: Bool) throws {
        var parent = project.sequences[index]
        let members = parent.tracks.flatMap(\.clips).filter { $0.groupID == group }
        guard let first = members.first, let id = first.nestedSequence,
              members.allSatisfy({ $0.nestedSequence == id }), let start = members.map(\.start).min()
        else { throw Issue("Select one complete compound group.") }
        let ids = Set(members.map(\.id))
        try check(parent, clips: ids)
        if detach {
            for row in parent.tracks.indices {
                for j in parent.tracks[row].clips.indices where ids.contains(parent.tracks[row].clips[j].id) {
                    parent.tracks[row].clips[j].groupID = nil
                    parent.tracks[row].clips[j].nestedTrack = nil
                    parent.tracks[row].clips[j].nestedSequence = nil
                }
            }
        } else {
            guard let master = project.sequences.first(where: { $0.id == id }) else {
                throw Issue("The master sequence is missing. Detach the group to edit the clips.")
            }
            try verify(master, in: parent, project: project)
            let active = master.tracks.filter { !$0.clips.isEmpty }
            let problem = Issue("Refresh requires matching tracks, mix, start and duration. Insert a new instance instead.")
            guard let origin = active.flatMap(\.clips).map(\.start).min(), start >= origin,
                  let end = members.map(\.end).max(), end - start == master.duration - origin else { throw problem }
            let copy = master.duplicate()
            var used = Set<UUID>()
            for row in parent.tracks.indices {
                let target = parent.tracks[row]
                let parts = target.clips.filter { ids.contains($0.id) }
                guard let part = parts.first else { continue }
                guard let track = part.nestedTrack, used.insert(track).inserted,
                      parts.allSatisfy({ $0.nestedTrack == track }),
                      let i = master.tracks.firstIndex(where: { $0.id == track }),
                      !master.tracks[i].clips.isEmpty else { throw problem }
                let original = master.tracks[i]
                guard target.kind == original.kind, target.hidden == original.hidden,
                      target.gain == original.gain, target.pan == original.pan,
                      target.solo != true, target.muted == original.muted else { throw problem }
                parent.tracks[row].clips.removeAll { ids.contains($0.id) }
                parent.tracks[row].clips += placed(copy.tracks[i], master: master, row: track,
                                                   group: group, at: start - origin)
            }
            guard used.count == active.count else { throw problem }
        }
        var next = project
        next.sequences[index] = parent
        try NLEDocument.validate(next)
        project = next
    }

    static func multicam(_ project: inout NLEProject, index: Int, angles: [NLECameraAngle], audio: Bool,
                         name: String, master: NLECameraAngle? = nil) throws {
        let videos = project.sources.filter { $0.audioOnly != true && $0.isStill != true }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, (2...4).contains(angles.filter { $0.lane == nil }.count), let first = angles.first,
              let reference = videos.first(where: { $0.id == first.id }) else {
            throw Issue("Name the multicam sequence and choose two to four cameras.")
        }
        let lengths = Dictionary(videos.map { ($0.id,$0.duration) }, uniquingKeysWith: { a,_ in a })
        guard NLECameraAngle.valid(angles, lengths: lengths) else {
            throw Issue("Check the camera groups. Each take needs a unique source and must not overlap another take on the same angle.")
        }
        for angle in angles {
            guard let video = videos.first(where: { $0.id == angle.id }), angle.offset < reference.duration,
                  angle.aligned(video.duration) > 0 else {
                throw Issue("All angles must overlap the reference. Check the camera offsets.")
            }
        }
        var picture = NLEClip(sourceID: first.id, start: 0, sourceIn: 0, sourceOut: reference.duration)
        picture.angleCut = true
        picture.name = "A · " + reference.url.lastPathComponent
        let sound = try audio ? [masterClip(master ?? first, duration: reference.duration, in: project)] : []
        let sequence = NLESequence(name: title, settings: project.sequences[index].settings, tracks: [
            .init(name: "Angles", kind: .video, clips: [picture]),
            .init(name: "Master", kind: .audio, clips: sound)
        ], cameraAngles: angles)
        var next = project
        next.sequences.append(sequence)
        next.activeSequenceID = sequence.id
        try NLEDocument.validate(next)
        project = next
    }

    /// Switch at one frame boundary through the next existing edit. An angle
    /// that ends early returns to the previous camera without a picture gap.
    static func cut(_ project: inout NLEProject, index: Int, angle: UUID, at position: Int64) throws {
        var seq = project.sequences[index]
        guard let cameras = seq.cameraAngles, let step = seq.settings.frameDuration, step > 0,
              let target = cameras.first(where: { $0.id == angle }),
              let n = cameras.filter({ $0.lane == nil }).firstIndex(where: { $0.id == target.key }),
              let source = project.sources.first(where: { $0.id == angle }), position >= 0
        else { throw Issue("Choose a camera and a time inside the multicam sequence.") }
        let tick = position / step * step

        let rows = seq.tracks.indices.filter { seq.tracks[$0].kind == .video && seq.tracks[$0].clips.contains {
            $0.angleCut == true && $0.start <= tick && $0.end > tick
        } }
        guard rows.count == 1, let row = rows.first,
              let i = seq.tracks[row].clips.firstIndex(where: { $0.start <= tick && $0.end > tick }) else {
            throw Issue("Choose a frame on a single camera cut.")
        }
        let old = seq.tracks[row].clips[i]
        try check(seq, clips: [old.id])
        var plain = NLEClip(id: old.id, sourceID: old.sourceID, start: old.start, sourceIn: old.sourceIn, sourceOut: old.sourceOut, duration: old.duration)
        plain.angleCut = true
        plain.name = old.name
        guard old == plain, let current = cameras.first(where: { $0.id == old.sourceID }), current.matches(old) else {
            throw Issue("Cut angles before changing clip effects, grouping or timing.")
        }
        guard angle != old.sourceID else { return }
        // Each text edit may introduce a jump in the original interview.
        // Derive the sync origin from the outgoing clip on this side of the edit.
        let origin = current.aligned(old.sourceIn) - old.start
        let sourceIn = target.local(tick + origin)
        guard sourceIn >= 0, sourceIn < source.duration,
              source.presentationTime(at: Int64(sourceIn)) != nil || source.presentationTimes.isEmpty else {
            throw Issue("The chosen camera has no picture here.")
        }
        let until = target.aligned(source.duration) - origin
        let end = until >= old.end ? old.end : until / step * step
        guard end > tick else { throw Issue("There is no complete frame left on this camera.") }
        var parts = [NLEClip]()
        if old.start < tick {
            var lead = old
            lead.duration = tick - old.start
            lead.sourceOut = current.local(tick + origin)
            parts.append(lead)
        }
        var insert = NLEClip(sourceID: angle, start: tick, sourceIn: Int64(sourceIn),
                             sourceOut: min(source.duration, target.local(end + origin)), duration: end - tick)
        insert.name = ["A","B","C","D"][n] + " · " + source.url.lastPathComponent
        insert.angleCut = true
        parts.append(insert)
        if end < old.end {
            var tail = old
            tail.id = UUID()
            tail.start = end
            tail.sourceIn = current.local(end + origin)
            tail.duration = old.end - end
            parts.append(tail)
        }
        seq.tracks[row].clips.replaceSubrange(i...i, with: parts)
        // A shorter source schedules a fallback. If the editor cuts back to
        // that camera earlier, the fallback must not become a phantom edit.
        // Match every property, including timing and source continuity.
        let insertedID = insert.id
        for following in [true, false] {
            let clips = seq.tracks[row].clips
            guard let here = clips.firstIndex(where: { $0.id == insertedID }),
                  let neighbour = clips.firstIndex(where: { following ? $0.start == insert.end : $0.end == insert.start })
            else { continue }
            let other = clips[neighbour]
            guard other.sourceID == angle,
                  following ? other.sourceIn == insert.sourceOut : other.sourceOut == insert.sourceIn,
                  !seq.marks.contains(where: { $0.anchor == .clip(other.id) }) else { continue }
            var expected = NLEClip(id: other.id, sourceID: angle, start: other.start,
                                   sourceIn: other.sourceIn, sourceOut: other.sourceOut, duration: other.duration)
            expected.angleCut = true
            expected.name = insert.name
            guard expected == other, target.matches(other) else { continue }
            insert.start = min(insert.start, other.start)
            insert.sourceIn = min(insert.sourceIn, other.sourceIn)
            insert.sourceOut = max(insert.sourceOut, other.sourceOut)
            insert.duration += other.duration
            seq.tracks[row].clips[here] = insert
            seq.tracks[row].clips.remove(at: neighbour)
        }
        var next = project
        next.sequences[index] = seq
        try NLEDocument.validate(next)
        project = next
    }
}
