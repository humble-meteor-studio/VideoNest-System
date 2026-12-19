// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension NLESequence {
    /// Number tracks by position within their kind. Renaming a track never
    /// makes it unreachable, and a lock must not redirect an edit elsewhere.
    func trackIndex(kind: NLETrack.Kind, layer: Int) -> Int? {
        guard layer > 0 else { return nil }
        var n = 0
        for i in tracks.indices where tracks[i].kind == kind {
            n += 1
            if n == layer { return tracks[i].locked ? nil : i }
        }
        return nil
    }
}

enum NLETrackChange {
    case rename(String), lock(Bool), syncLock(Bool), move(Int), remove
    case hide(Bool), mute(Bool), solo(Bool)
    case level(Double), clipLevel(UUID, Double), pan(Double)
}

extension NLESequence {
    /// Append without renumbering existing layers. Names are display labels.
    @discardableResult
    mutating func addTrack(_ kind: NLETrack.Kind) -> UUID {
        let prefix = kind == .video ? "V" : "A"
        let names = Set(tracks.map(\.name))
        var number = tracks.filter { $0.kind == kind }.count + 1
        while names.contains(prefix + String(number)) { number += 1 }
        let track = NLETrack(name: prefix + String(number), kind: kind)
        tracks.append(track)
        return track.id
    }

    /// Keep a locked track and all its linked occurrences unchanged. Changing
    /// an unrelated clip on the same unlocked track remains possible.
    func lockedMember(of track: NLETrack, clipID: UUID? = nil) -> UUID? {
        if track.locked { return track.id }
        guard tracks.contains(where: \.locked) else { return nil }
        let ids = clipID.map { Set([$0]) } ?? Set(track.clips.map(\.id))
        let protected = related(ids)
        return tracks.first { other in
            other.locked && other.clips.contains { protected.contains($0.id) }
        }?.id
    }

    func attachedMarks(_ track: NLETrack) -> [NLEMark] {
        let clips = Set(track.clips.map(\.id))
        return marks.filter {
            if case .clip(let id) = $0.anchor { return clips.contains(id) }
            return false
        }
    }

    mutating func changeTrack(_ id: UUID, _ action: NLETrackChange) throws {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { throw NLEProject.Failure.invalidEdit }
        if case .lock(let value) = action {
            tracks[i].locked = value
            return
        }
        let target = tracks[i]
        let clipID: UUID?
        if case .clipLevel(let id, _) = action { clipID = id } else { clipID = nil }
        if let locked = lockedMember(of: target, clipID: clipID) {
            throw NLEProject.Failure.locked(locked)
        }
        let invalid = NLEProject.Failure.invalidEdit
        switch action {
        case .lock: break
        case .syncLock(let value): tracks[i].syncLocked = value ? true : nil
        case .rename(let raw):
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw invalid }
            tracks[i].name = name
        case .move(let step):
            guard step == 1 || step == -1, tracks.indices.contains(i + step) else { throw invalid }
            if let locked = lockedMember(of: tracks[i + step]) { throw NLEProject.Failure.locked(locked) }
            tracks.swapAt(i, i + step)
        case .hide(let value):
            guard target.kind == .video else { throw invalid }
            tracks[i].hidden = value ? true : nil
        case .mute(let value):
            guard target.kind == .audio else { throw invalid }
            tracks[i].muted = value ? true : nil
        case .solo(let value):
            guard target.kind == .audio else { throw invalid }
            tracks[i].solo = value ? true : nil
        case .pan(let value):
            guard target.kind == .audio, (-1...1).contains(value) else { throw invalid }
            tracks[i].pan = value == 0 ? nil : value
        case .level(let value):
            guard target.kind == .audio, value >= 0, Float(value).isFinite else { throw invalid }
            tracks[i].gain = value == 1 ? nil : value
        case .clipLevel(let clipID, let value):
            guard target.kind == .audio, value >= 0, Float(value).isFinite,
                  let clip = target.clips.firstIndex(where: { $0.id == clipID }) else { throw invalid }
            tracks[i].clips[clip].gain = value
        case .remove:
            // Remove only this track and its own occurrence marks. Keep other
            // linked occurrences; dissolve a link only when one kind remains.
            let removedMarks = Set(attachedMarks(target).map(\.id))
            marks.removeAll { removedMarks.contains($0.id) }
            tracks.remove(at: i)
            let links = Set(target.clips.compactMap(\.linkID))
            if links.isEmpty { return }
            var kinds = [UUID: Set<NLETrack.Kind>]()
            for remaining in tracks {
                for clip in remaining.clips {
                    if let link = clip.linkID, links.contains(link) {
                        kinds[link, default: []].insert(remaining.kind)
                    }
                }
            }
            for row in tracks.indices {
                for clip in tracks[row].clips.indices {
                    if let link = tracks[row].clips[clip].linkID, kinds[link]?.count == 1 {
                        tracks[row].clips[clip].linkID = nil
                        tracks[row].clips[clip].splitLink = nil
                    }
                }
            }
        }
    }
}

/// Explicit targets follow stable track IDs across track reordering. Automatic
/// audio follows the routed picture (or A1 for audio-only use without picture).
struct NLETrackRouting: Equatable, Sendable {
    enum Target: Hashable, Sendable {
        case automatic, off, track(UUID)
    }
    var video = Target.automatic
    var audio = Target.automatic

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Show the designated rows even when a lock prevents insertion. Audio-only
    /// media has no picture row and therefore starts matching at A1.
    func destinations(in sequence: NLESequence, video hasVideo: Bool) -> (video: Int?, audio: Int?) {
        func index(_ target: Target, _ kind: NLETrack.Kind, _ ordinal: Int) -> Int? {
            switch target {
            case .off: return nil
            case .automatic:
                let indices = sequence.tracks.indices.filter { sequence.tracks[$0].kind == kind }
                return indices.indices.contains(ordinal) ? indices[ordinal] : nil
            case .track(let id):
                return sequence.tracks.firstIndex { $0.kind == kind && $0.id == id }
            }
        }
        let v = hasVideo ? index(video, .video, 0) : nil
        let ordinal = v.map { at in sequence.tracks[..<at].filter { $0.kind == .video }.count } ?? 0
        return (v, index(audio, .audio, ordinal))
    }

    func resolve(in sequence: NLESequence, video hasVideo: Bool, audio hasAudio: Bool)
    throws -> (video: Int?, audio: Int?) {
        func checked(_ target: Target, _ kind: NLETrack.Kind, _ item: Int?) throws -> Int? {
            if target == .off { return nil }
            guard let item else {
                throw Failure(kind == .video ? "Choose an available video target or turn video off."
                              : "Choose an available audio target or turn audio off.")
            }
            let track = sequence.tracks[item]
            if track.locked {
                let ordinal = sequence.tracks[...item].filter { $0.kind == kind }.count
                let code = (kind == .video ? "V" : "A") + String(ordinal)
                throw Failure("\(code) · “\(track.name)” is locked. Choose another target or turn that source component off.")
            }
            return item
        }
        let proposed = destinations(in: sequence, video: hasVideo)
        let v = hasVideo ? try checked(video, .video, proposed.video) : nil
        let a = hasAudio ? try checked(audio, .audio, proposed.audio) : nil
        guard v != nil || a != nil else { throw Failure("Enable a target for picture or sound from this source.") }
        return (v, a)
    }
}

/// Only the visual rows are stacked top-down. Rendering, routing and edits
/// still operate on the sequence's original track array and stable IDs.
struct TimelineTrackRow: Identifiable {
    let track: NLETrack
    let code: String
    let targeted: Bool
    var id: UUID { track.id }
    var title: String { track.name == code ? code : code + " · " + track.name }

    static func rows(_ sequence: NLESequence, routing: NLETrackRouting) -> [Self] {
        let target = routing.destinations(in: sequence, video: true)
        var video = [Self](), audio = [Self]()
        for (index, track) in sequence.tracks.enumerated() {
            if track.kind == .video {
                video.append(Self(track: track, code: "V\(video.count + 1)", targeted: target.video == index))
            } else {
                audio.append(Self(track: track, code: "A\(audio.count + 1)", targeted: target.audio == index))
            }
        }
        return video.reversed() + audio
    }
}

extension NLETrackRouting {
    struct Placement {
        let video: UUID?
        let audio: UUID?
        let label: String
    }

    func placement(in sequence: NLESequence, video hasVideo: Bool, audio hasAudio: Bool) throws -> Placement {
        let resolved = try resolve(in: sequence, video: hasVideo, audio: hasAudio)
        func code(_ index: Int) -> String {
            let kind = sequence.tracks[index].kind
            return (kind == .video ? "V" : "A") + String(sequence.tracks[...index].filter { $0.kind == kind }.count)
        }
        var text = [resolved.video, resolved.audio].compactMap { $0.map(code) }.joined(separator: " + ")
        if !hasAudio { text += " · No source audio" }
        else if audio == .off { text += " · Audio Off" }
        if hasVideo && video == .off { text += " · Video Off" }
        return Placement(video: resolved.video.map { sequence.tracks[$0].id },
                         audio: resolved.audio.map { sequence.tracks[$0].id }, label: text)
    }
}
