// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A re-cut is a new revision in the same project. Build and validate the
/// complete candidate before the confirmation sheet, then commit exactly it.
struct InterviewRecut: Identifiable {
    let id = UUID()
    let project: NLEProject
    let report: [String]
    let duration: Int64

    static func matches(_ source: NLESequence, _ other: NLESequence) -> Bool {
        guard source.id != other.id, source.duration == other.duration,
              source.settings.frameDuration == other.settings.frameDuration else { return false }
        let audio = source.tracks.filter { $0.kind == .audio && !$0.clips.isEmpty }
        let target = other.tracks.filter { $0.kind == .audio && !$0.clips.isEmpty }
        guard !audio.isEmpty, audio.count == target.count else { return false }
        return zip(audio, target).allSatisfy { a,b in
            a.clips.count == b.clips.count && zip(a.clips, b.clips).allSatisfy { x,y in
                x.start == y.start && x.duration == y.duration && x.sourceID == y.sourceID &&
                x.sourceIn == y.sourceIn && x.sourceOut == y.sourceOut && x.ramp == y.ramp &&
                x.reverse == y.reverse && x.audio?.offset == y.audio?.offset && x.audioIndex == y.audioIndex
            }
        }
    }

    init(_ project: NLEProject, index: Int, edit: StudioInterview, saved: NLETitle?, variants: Bool = false) throws {
        guard project.sequences.indices.contains(index) else { throw NLEDocument.Failure.conflict }
        let source = project.sequences[index]
        let keep = try edit.ranges(duration: source.duration, frame: source.settings.frameDuration ?? 0)
        let clips = source.tracks.flatMap(\.clips)
        guard keep.count * max(1, clips.count + source.marks.count) <= 1_000_000 else {
            throw SequenceText.Failure("Too many cuts in one pass. Work in shorter sections.")
        }
        if variants {
            var next = project
            var details = [String]()
            var active: UUID?
            for i in project.sequences.indices where i == index || Self.matches(source, project.sequences[i]) {
                let plan = try Self(next, index: i, edit: edit, saved: saved)
                next = plan.project
                if i == index { active = next.activeSequenceID }
                details += plan.report.filter { !$0.hasPrefix("Other versions") && !$0.hasPrefix("The original") }
            }
            next.activeSequenceID = active
            self.project = next
            report = details + ["Only the copies above change. One Undo removes all copies together."]
            duration = next.sequences.last?.duration ?? 0
            return
        }
        var output = source.duplicate()
        output.name = String(source.name.prefix(34)) + " · Recut"
        output.resumePosition = 0
        output.marks = []
        output.pictureLayers = nil
        for row in output.tracks.indices { output.tracks[row].clips = [] }
        var dropped = 0, shortened = 0, detaches = 0, removed = 0
        var restored = 0, copied = 0
        var anchored = [UUID: [NLEMark]]()
        var offsets = [Int64]()
        var elapsed: Int64 = 0
        for span in keep {
            offsets.append(elapsed)
            elapsed += span.upperBound - span.lowerBound
        }
        let captions = try edit.recutCaptions(source, keep: keep, duration: elapsed, saved: saved)
        output.marks = captions
        // Map both edges through the same monotone clock. A title spanning a
        // removal stays one continuous title rather than restarting its animation.
        func mapped(_ time: Int64) -> Int64 {
            var a = 0, b = keep.count
            while a < b {
                let m = (a+b)/2
                if keep[m].upperBound <= time { a = m + 1 } else { b = m }
            }
            if a == keep.count { return elapsed + max(0, time - source.duration) }
            return offsets[a] + max(0, time - keep[a].lowerBound)
        }
        for var mark in source.marks {
            mark.id = UUID()
            switch mark.anchor {
            case .clip(let id): anchored[id, default: []].append(mark); continue
            case .sequence:
                if mark.subtitle == true { continue }
                let start = mapped(mark.start), end = mapped(mark.end)
                guard start < end else { dropped += 1; continue }
                if end - start != mark.end - mark.start { shortened += 1 }
                mark.start = start
                mark.end = end
                // The old master has a different clock. Preserve appearance but
                // never let a later refresh undo this edit.
                if mark.title?.graphic != nil { mark.title?.graphic = nil; detaches += 1 }
            case .source: break
            }
            output.marks.append(mark)
        }
        for var layer in source.pictureLayers ?? [] {
            let start = mapped(layer.start), end = mapped(layer.end)
            guard start < end else { dropped += 1; continue }
            if end - start != layer.end - layer.start { shortened += 1 }
            layer.id = UUID()
            layer.start = start
            layer.end = end
            if output.pictureLayers == nil { output.pictureLayers = [] }
            output.pictureLayers?.append(layer)
        }
        var surviving = Set<UUID>()
        var collected = Set<UUID>()
        for (i, span) in keep.enumerated() {
            var links = [UUID: UUID]()
            func fresh(_ id: UUID) -> UUID {
                if let new = links[id] { return new }
                let new = UUID()
                links[id] = new
                return new
            }
            for (row, track) in source.tracks.enumerated() {
                for clip in track.clips {
                    let lo = max(span.lowerBound, clip.start), hi = min(span.upperBound, clip.end)
                    guard hi > lo else { continue }
                    var piece = lo == clip.start && hi == clip.end ? clip : try clip.ranged(lo, hi)
                    piece.id = UUID()
                    piece.start = offsets[i] + (lo - span.lowerBound)
                    piece.linkID = clip.linkID.map(fresh)
                    piece.syncID = clip.syncID.map(fresh)
                    piece.groupID = clip.groupID.map(fresh)
                    if piece.nestedSequence != nil { piece.nestedSequence = nil; piece.nestedTrack = nil; detaches += 1 }
                    if let d = clip.transition?.duration ?? clip.audioCrossfade,
                       lo == clip.start, lo > span.lowerBound, hi - lo >= d {
                        restored += 1
                    } else {
                        piece.transition = nil
                        piece.audioCrossfade = nil
                    }
                    // Do not retrigger a clip's entrance/exit at an internal join.
                    if lo > clip.start { piece.audio?.fadeIn = 0 }
                    if hi < clip.end { piece.audio?.fadeOut = 0 }
                    for var mark in anchored[clip.id] ?? [] {
                        let begin = max(mark.start, lo - clip.start), end = min(mark.end, hi - clip.start)
                        guard end > begin else { continue }
                        collected.insert(mark.id)
                        mark.id = UUID()
                        mark.anchor = .clip(piece.id)
                        mark.start = begin - (lo - clip.start)
                        mark.end = end - (lo - clip.start)
                        output.marks.append(mark)
                    }
                    surviving.insert(clip.id)
                    output.tracks[row].clips.append(piece)
                    copied += 1
                    guard copied <= NLEDocument.clipLimit, output.marks.count <= NLEDocument.markLimit else {
                        throw NLEDocument.Failure.capacity
                    }
                }
            }
        }
        dropped += anchored.values.reduce(0) { $0 + $1.count } - collected.count
        removed = clips.filter { $0.transition != nil || $0.audioCrossfade != nil }.count - restored
        guard output.duration > 0, captions.allSatisfy({ $0.end <= output.duration }) else {
            throw SequenceText.Failure("A caption lies after the final retained clip. Adjust your cut.")
        }
        var next = project
        next.sequences.append(output)
        next.activeSequenceID = output.id
        do { try NLEDocument.validate(next) }
        catch NLEProject.Failure.invalidLink {
            throw SequenceText.Failure("The cut separates linked picture and sound. Adjust the boundary before continuing.")
        }
        let other = project.sequences.filter { $0.id != source.id }.map(\.name)
        var lines = ["New version · " + output.name + " · " + SequenceText.timestamp(output.duration),
                     "All tracks, including any locked tracks, follow the cuts in the copy.",
                     "\(copied) clip sections · \(captions.count) new captions · \(output.marks.count - captions.count) other marks and titles · \(output.pictureLayers?.count ?? 0) adjustment layers",
                     "\(restored) transitions and audio crossfades retained. Captions are rebuilt using the Interview style."]
        let linkedTo = Set(GraphicLinks77.groups(source).map(\.master))
        let uses = project.sequences.filter { seq in
            GraphicLinks77.groups(seq).contains { $0.master == source.id } ||
            seq.tracks.contains { track in track.clips.contains { $0.nestedSequence == source.id } }
        }
        if !linkedTo.isEmpty {
            lines.append("Linked graphics become standalone copies from " + project.sequences.filter { linkedTo.contains($0.id) }.map(\.name).joined(separator: ", "))
        }
        if !uses.isEmpty { lines.append("Existing links still point to the original in " + uses.map(\.name).joined(separator: ", ")) }
        if removed > 0 { lines.append("Check · \(removed) transitions or crossfades intersect cuts or lose a neighbour and will be omitted.") }
        if dropped + shortened > 0 { lines.append("Check · \(dropped) marks or layers removed and \(shortened) shortened. Inspect title animation.") }
        if surviving.count < clips.count { lines.append("Check · \(clips.count - surviving.count) complete clips fall in removed intervals.") }
        if detaches > 0 { lines.append("Check · \(detaches) linked titles or nested media pieces become independent in this copy.") }
        if !other.isEmpty { lines.append("Other versions stay unchanged · " + other.joined(separator: ", ")) }
        lines.append("The original is preserved. Undo removes the entire new version in one step.")
        self.project = next
        report = lines
        duration = output.duration
    }
}
