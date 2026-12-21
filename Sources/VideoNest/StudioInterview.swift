// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A timed unit is the smallest interval supplied by the recognizer or the
/// sidecar. Never invent sub-word times by dividing a sentence by its length.
struct StudioInterview {
    struct Unit: Identifiable {
        var cue: NLEMark
        var speaker: Int
        var weakVoice = false
        var weakText = false
        var id: UUID { cue.id }
        var filler: Bool {
            let sound = cue.text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
            return ["uh","um","uhm","erm","eh","ehm","öh","öhm","äh","ähm","hmm"].contains(sound)
        }
    }

    enum Style: String, CaseIterable {
        case standard = "Classic", high = "Outline", amber = "Amber", saved = "My style"
        func title(_ settings: NLESettings, saved: NLETitle?) -> NLETitle {
            var title = SequenceText.Template.subtitle.style(settings)
            switch self {
            case .standard: break
            case .high: title.backgroundOpacity = 0; title.stroke = 2; title.shadow = true
            case .amber: title.color = "#F8BB3F"; title.backgroundOpacity = 0.85
            case .saved: if let saved, saved.valid { return saved }
            }
            return title
        }
    }

    enum Analysis { case textOnly, uncertain, twoGroups }
    var analysis = Analysis.textOnly
    var units: [Unit]
    var uncovered = ArraySlice<Range<Int64>>()

    mutating func addMissing(_ text: String) throws -> UUID {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, let gap = uncovered.first else {
            throw SequenceText.Failure("Type the words you heard first.")
        }
        guard units.count < 10_000 else { throw NLEDocument.Failure.capacity }
        let i = units.firstIndex { $0.cue.start >= gap.lowerBound } ?? units.count
        guard (i == 0 || units[i-1].cue.end <= gap.lowerBound),
              i == units.count || gap.upperBound <= units[i].cue.start else {
            throw SequenceText.Failure("A caption now overlaps this suggestion. Check the timing or skip it.")
        }
        if i < units.count { shortenBefore.remove(units[i].id) }
        let mark = NLEMark(anchor: .sequence, start: gap.lowerBound, end: gap.upperBound, text: line, subtitle: true)
        let speaker = i == 0 ? 0 : units[i-1].speaker
        units.insert(Unit(cue: mark, speaker: speaker, weakVoice: true), at: i)
        uncovered.removeFirst()
        return mark.id
    }
    var names = ["Speaker 1","Speaker 2"]
    var withNames = true
    var style = Style.standard
    var burn = false
    var excluded = Set<UUID>()
    var shortenBefore = Set<UUID>()
    var handleMS = 80
    static let ms = NLETime.scale / 1000

    init(_ cues: [NLEMark]) {
        var speaker = 0, prior: NLEMark?
        units = cues.sorted { $0.start < $1.start }.map { mark in
            if let prior {
                let gap = mark.start - prior.end
                let question = prior.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
                if gap >= 1200 * Self.ms || (gap >= 150 * Self.ms && question) || mark.text.hasPrefix("– ") {
                    speaker = 1 - speaker
                }
            }
            prior = mark
            return Unit(cue: mark, speaker: speaker)
        }
    }

    func pause(before i: Int) -> Range<Int64>? {
        guard i > 0, units.indices.contains(i) else { return nil }
        let end = units[i - 1].cue.end, next = units[i].cue.start
        guard next - end >= 500 * Self.ms else { return nil }
        return end..<next
    }

    mutating func changeTurn(at i: Int) {
        guard units.indices.contains(i) else { return }
        let old = units[i].speaker
        for j in i..<units.count {
            guard units[j].speaker == old else { break }
            units[j].speaker = 1 - old
            units[j].weakVoice = false
        }
    }

    func ranges(duration: Int64, frame: Int64) throws -> [Range<Int64>] {
        guard !units.isEmpty, duration > 0, frame > 0, (0...500).contains(handleMS),
              units.contains(where: { !excluded.contains($0.id) }) else {
            throw SequenceText.Failure("Keep at least one timed word or caption.")
        }
        let handle = Int64(handleMS) * Self.ms
        var cuts = [Range<Int64>]()
        var previous: Int64 = 0
        for (i, unit) in units.enumerated() {
            let cue = unit.cue
            guard cue.start >= previous, cue.end > cue.start, cue.end <= duration,
                  !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw SequenceText.Failure("Check text and overlapping times at row \(i+1).")
            }
            if shortenBefore.contains(unit.id), let gap = pause(before: i) {
                guard gap.count > handle * 2 else { throw SequenceText.Failure("Reduce margin to shorten this pause.") }
                cuts.append((gap.lowerBound + handle)..<(gap.upperBound - handle))
            }
            if excluded.contains(unit.id) {
                // Expand across silence, never into a kept neighbour.
                let next = i + 1 < units.count ? units[i + 1].cue.start : duration
                let lo = cue.start - min(handle, cue.start - previous)
                let hi = cue.end + max(0, min(handle, next - cue.end))
                cuts.append(lo..<hi)
            }
            previous = cue.end
        }
        var merged = [Range<Int64>]()
        for cut in cuts {
            if let last = merged.last, cut.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(cut.upperBound,last.upperBound)
            } else { merged.append(cut) }
        }
        var result = [Range<Int64>](), cursor: Int64 = 0
        for cut in merged {
            // Round removals inward to preserve spoken consonants. No
            // fraction of an excluded word may leak into the final mix.
            let pad = (frame - cut.lowerBound % frame) % frame
            let lo = cut.lowerBound + min(pad, duration - cut.lowerBound)
            let hi = cut.upperBound == duration ? duration : cut.upperBound / frame * frame
            guard hi > lo else { throw SequenceText.Failure("Cut is shorter than one frame. Adjust the boundary or margin.") }
            if lo > cursor { result.append(cursor..<lo) }
            cursor = hi
        }
        if cursor < duration { result.append(cursor..<duration) }
        guard !result.isEmpty else { throw SequenceText.Failure("Keep some material.") }
        var r = 0
        for unit in units {
            while r < result.count, result[r].upperBound <= unit.cue.start { r += 1 }
            let kept = r < result.count && result[r].lowerBound < unit.cue.end
            if excluded.contains(unit.id) == kept {
                throw SequenceText.Failure("A word touches a cut. Adjust its timing or increase the margin.")
            }
        }
        return result
    }

    func captions(_ settings: NLESettings, saved: NLETitle?) throws -> [NLEMark] {
        let title = style.title(settings, saved: saved)
        var marks = [NLEMark](), speaker: Int?
        for (i, unit) in units.enumerated() {
            if excluded.contains(unit.id) { speaker = nil; continue }
            let text = unit.cue.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, names.indices.contains(unit.speaker) else { throw SequenceText.Failure("Check speaker and caption text.") }
            let name = names[unit.speaker].trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = withNames && !name.isEmpty ? name + ": " : ""
            if let prior = marks.last, speaker == unit.speaker, !shortenBefore.contains(unit.id),
               prior.end <= unit.cue.start, unit.cue.start - prior.end < 350 * Self.ms,
               unit.cue.end - prior.start < 5 * NLETime.scale,
               prior.text.count + text.count < 64, !prior.text.contains("\n"),
               i > 0 && !"!?。！？.".contains(units[i-1].cue.text.last ?? " ") {
                marks[marks.count - 1].text += " " + text
                marks[marks.count - 1].end = unit.cue.end
            } else {
                marks.append(.init(anchor: .sequence, start: unit.cue.start, end: unit.cue.end,
                                   text: prefix + text, isTitle: burn, subtitle: true, title: title))
            }
            speaker = unit.speaker
        }
        _ = try SequenceText.encode(marks, format: .vtt)
        return marks
    }

    func roughCut(_ sequence: NLESequence, saved: NLETitle?) throws -> NLESequence {
        let keep = try ranges(duration: sequence.duration, frame: sequence.settings.frameDuration ?? 0)
        // Do not duplicate every draft word once per removal. Build only the
        // media spans first and translate the caption clock in a linear pass.
        var source = sequence
        source.marks = []
        source.pictureLayers = nil
        guard keep.count * max(1, source.tracks.flatMap(\.clips).count) <= 1_000_000 else {
            throw SequenceText.Failure("Too many cuts for one pass. Work in shorter sections.")
        }
        var result = try StudioExcerpt.cutting(source, ranges: keep)
        result.name = String(sequence.name.prefix(34)) + " · Interview"
        result.marks = try recutCaptions(sequence, keep: keep, duration: result.duration, saved: saved)
        return result
    }

    func recutCaptions(_ sequence: NLESequence, keep: [Range<Int64>], duration: Int64, saved: NLETitle?) throws -> [NLEMark] {
        var result = [NLEMark]()
        var range = 0, base: Int64 = 0
        for var mark in try captions(sequence.settings, saved: saved) {
            while range < keep.count, mark.start >= keep[range].upperBound {
                base += keep[range].upperBound - keep[range].lowerBound
                range += 1
            }
            guard range < keep.count, mark.start >= keep[range].lowerBound, mark.end <= keep[range].upperBound else {
                throw SequenceText.Failure("A caption crosses a removed region. Check the word boundaries.")
            }
            mark.start = base + (mark.start - keep[range].lowerBound)
            mark.end = base + (mark.end - keep[range].lowerBound)
            guard mark.end <= duration else { throw SequenceText.Failure("A caption lies after the final clip.") }
            result.append(mark)
        }
        _ = try SequenceText.encode(result, format: .srt)
        return result
    }
}
