// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A document only describes cuts. A reference never grants permission to read a file.
enum SequenceExchange: String, Sendable {
    case otio, fcpxml
    var title: String { self == .otio ? "OpenTimelineIO" : "Final Cut Pro XML" }
    static let limit = 32 * 1024 * 1024
    static let day = NLETime.scale * 86_400

    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func local(_ text: String) throws -> URL {
        guard text.utf8.count <= 8_192, let url = URL(string: text, encodingInvalidCharacters: false),
              url.isFileURL, url.baseURL == nil, url.user == nil, url.password == nil, url.port == nil,
              ["", "localhost"].contains(url.host()?.lowercased() ?? ""),
              url.query == nil, url.fragment == nil, !url.hasDirectoryPath, !url.lastPathComponent.isEmpty,
              let path = url.path(percentEncoded: true).removingPercentEncoding,
              path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              path.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Issue("Use absolute local file URLs. Remote, relative and ambiguous media paths are unsupported.") }
        return url
    }

    static func settings(_ rate: Double, width: Int = 1920, height: Int = 1080) throws -> NLESettings {
        guard let (n,d) = NLESettings.matchedRate(rate), abs(Double(n)/Double(d) - rate) < 0.000001,
              (2...8192).contains(width), (2...8192).contains(height), width.isMultiple(of: 2), height.isMultiple(of: 2)
        else { throw Issue("Use a supported exact frame rate and even picture dimensions up to 8192 pixels.") }
        return .init(width: width, height: height, fpsNumerator: n, fpsDenominator: d)
    }

    /// Build an isolated project with placeholder sources. The UI replaces every placeholder
    /// with a freshly indexed user-selected file before handing the result to SequenceEditor.
    struct Draft: Sendable {
        var sequence: NLESequence
        var sources = [URL: NLESource]()
        var warnings = Set<String>()
        var count = 0

        mutating func add(_ url: URL, name: String, start: Int64, sourceIn: Int64, duration: Int64,
                          row: Int, role: NLEAudioSettings.Role = .normal, link: UUID? = nil, split: Bool = false) throws {
            guard count < 10_000, sequence.tracks.indices.contains(row), name.utf8.count <= 4096,
                  duration > 0, duration <= day, (0...day-duration).contains(start),
                  (0...day-duration).contains(sourceIn) else { throw Issue("Invalid clip bounds or too many cuts.") }
            let end = sourceIn + duration
            var source = sources[url] ?? NLESource(url: url, duration: end)
            source.duration = max(end, source.duration)
            sources[url] = source
            var clip = NLEClip(sourceID: source.id, start: start, sourceIn: sourceIn, sourceOut: end, linkID: link)
            clip.splitLink = split ? true : nil
            clip.name = name
            if role != .normal { clip.audio = .init(role: role) }
            sequence.tracks[row].clips.append(clip)
            count += 1
        }

        func project() throws -> NLEProject {
            guard count > 0, sequence.tracks.count <= 128, sources.count <= 1024, sequence.name.utf8.count <= 4096,
                  sequence.tracks.allSatisfy({ $0.name.utf8.count <= 4096 })
            else { throw Issue("Use 1–10,000 clips, up to 128 tracks, 1,024 sources and short track names.") }
            let value = NLEProject(sources: sources.values.sorted { $0.url.absoluteString < $1.url.absoluteString },
                                   sequences: [sequence], activeSequenceID: sequence.id, autoProxies: false)
            do { try value.validate() }
            catch { throw Issue("The imported edits overlap, have inconsistent links or contain invalid timing.") }
            return value
        }
    }

    func read(_ bytes: Data) throws -> Draft {
        guard bytes.count <= Self.limit else { throw Issue("Choose a timeline of 32 MiB or less.") }
        let draft = try self == .otio ? SequenceOTIO.read(bytes) : SequenceFCPXML.read(bytes)
        _ = try draft.project()
        return draft
    }

    struct Output: Sendable {
        var data: Data
        var report: String
        var segments: [Segment] = []
    }

    func prepare(_ project: NLEProject, sequenceID: UUID, renderFolder: URL? = nil) throws -> Output {
        try project.validate()
        guard var sequence = project.sequences.first(where: { $0.id == sequenceID }),
              sequence.settings.frameDuration != nil, sequence.duration > 0, sequence.duration <= Self.day
        else { throw Issue("Choose a nonempty timeline of up to 24 hours.") }
        let duration = sequence.duration
        var omitted = [String:Int]()
        if sequence.settings.isHLG {
            omitted["Rec.2100 HLG and 10-bit settings are lost in the cut list. Reapply HLG. Export an HEVC reference separately in Deliver"] = 1
        }
        let byID = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        var used = Set<UUID>()
        var cuts = 0
        var segments = [Segment]()
        var replacements = [NLESource]()
        var details = [String]()
        let clock = sequence.settings
        func label(_ name: String) -> String {
            String(name.prefix(120)).components(separatedBy: .newlines).joined(separator: " ")
        }
        var counts = [NLETrack.Kind:Int]()
        var marked = [UUID:(lane: String, start: Int64)]()
        let anchors = Set(sequence.marks.compactMap { mark -> UUID? in
            if case .clip(let id) = mark.anchor { return id }
            return nil
        })
        let broken = renderFolder == nil ? Set(sequence.tracks.flatMap(\.clips).compactMap {
            Self.reasons($0).isEmpty ? nil : $0.linkID
        }) : []
        for index in sequence.tracks.indices {
            let track = sequence.tracks[index]
            counts[track.kind, default: 0] += 1
            let lane = (track.kind == .video ? "V" : "A") + String(counts[track.kind]!) + " · " + label(track.name)
            if (track.gain ?? 1) != 1 || (track.pan ?? 0) != 0 || track.audioBus != nil {
                omitted["Track mix / routing",default:0] += 1
                details.append(lane + " · Track mix / routing omitted for entire track")
            }
            var clips = [NLEClip]()
            for (position, clip) in track.clips.sorted(by: { $0.start < $1.start }).enumerated() {
                try Task.checkCancellation()
                guard let source = byID[clip.sourceID] else { throw SequenceOTIO.Issue.source }
                _ = try Self.local(source.url.absoluteString)
                guard clip.sourceOut <= Self.day, source.duration <= Self.day else { throw Issue("Keep source times within 24 hours.") }
                if anchors.contains(clip.id) { marked[clip.id] = (lane + " · #\(position+1)", clip.start) }
                let reasons = Self.reasons(clip)
                let baking = renderFolder != nil && !reasons.isEmpty
                var losses = [String]()
                func loss(_ note: String) {
                    omitted[note, default:0] += 1
                    losses.append(note)
                }
                if clip.groupID != nil || clip.syncID != nil || clip.nestedSequence != nil || clip.angleCut == true {
                    loss("Compound, nested or camera relationships")
                }
                if self == .fcpxml && clip.linkID != nil { loss("Linked A/V clips become independent") }
                if let id = clip.linkID, !baking, reasons.isEmpty, broken.contains(id) { losses.append("Linked partner missing") }
                if clip.transition != nil || clip.audioCrossfade != nil { loss("Transitions converted to cuts") }
                if !baking {
                    if clip.masks != nil { loss("Masks (UNREDACTED originals)") }
                    if clip.advancedPicture { loss("Motion tracking, matching or blend") }
                    if clip.adjustments != nil || clip.pictureEffects != nil || clip.stabilization != nil || clip.chromaKey != nil ||
                        clip.transform != nil || clip.opacity != 1 || clip.scale != 1 || clip.x != 0 || clip.y != 0 {
                        loss("Picture effects, color or transforms")
                    }
                    if clip.keyframes != nil { loss("Animated values") }
                    if clip.gain != 1 || clip.audio != nil { loss("Audio processing / levels (roles retained)") }
                }
                var replacement: NLEClip?
                if !reasons.isEmpty {
                    let why = reasons.joined(separator: ", ")
                    if let renderFolder {
                        let name = String(format: "Segment-%04d.mov", segments.count+1)
                        let segment = Segment(clip: clip, kind: track.kind, source: source, name: name, settings: clock)
                        let rendered = NLESource(url: renderFolder.appendingPathComponent(name), duration: clip.duration)
                        var cut = NLEClip(id: clip.id, sourceID: rendered.id, start: clip.start, sourceIn: 0,
                                          sourceOut: clip.duration, linkID: clip.linkID)
                        cut.name = clip.name.isEmpty ? source.url.lastPathComponent : clip.name
                        cut.splitLink = clip.splitLink
                        if let role = clip.audio?.role { cut.audio = .init(role: role) }
                        replacement = cut
                        replacements.append(rendered)
                        segments.append(segment)
                        losses.insert("Render " + why + " → " + name + " · " + segment.options.label, at: 0)
                    } else {
                        omitted["Speed, freeze, reverse or alternate / offset audio replaced by GAPS", default:0] += 1
                        losses.insert("GAP · " + why, at: 0)
                    }
                }
                if !losses.isEmpty {
                    let tc = Self.interval(clip.start, clip.end, clock)
                    let file = label(source.url.lastPathComponent)
                    let title = label(clip.name)
                    let display = title.isEmpty ? file : title.hasSuffix(file) ? title : title + " · " + file
                    details.append("\(lane) · #\(position+1) · \(display) · \(tc)\n" +
                                   losses.joined(separator: " · "))
                }
                if let replacement {
                    clips.append(replacement)
                    cuts += 1
                    continue
                }
                if !reasons.isEmpty { continue }
                used.insert(clip.sourceID)
                clips.append(clip)
                cuts += 1
            }
            sequence.tracks[index].clips = clips
        }
        guard sequence.duration == duration else {
            throw Issue("Speed, freeze, reverse, alternate channels or offset audio would change the end of this timeline. Render those edits to normal-speed media first.")
        }
        if !broken.isEmpty {
            omitted["Broken A/V links"] = broken.count
            for i in sequence.tracks.indices {
                for j in sequence.tracks[i].clips.indices {
                    if let id = sequence.tracks[i].clips[j].linkID, broken.contains(id) {
                        sequence.tracks[i].clips[j].linkID = nil
                        sequence.tracks[i].clips[j].splitLink = nil
                    }
                }
            }
        }
        if !sequence.marks.isEmpty { omitted["Titles, captions or markers"] = sequence.marks.count }
        if let n = sequence.pictureLayers?.count, n > 0 { omitted["Adjustment layers"] = n }
        if sequence.mastering != nil || sequence.audioGroups != nil || sequence.audioReturn != nil { omitted["Master, groups or sends"] = 1 }
        if sequence.settings.background != nil { omitted["Custom background"] = 1 }
        // Validate the stripped cut list separately. Remaining marks and transitions can
        // refer to removed clips or outgoing handles, so drop them before validation.
        for (index, mark) in sequence.marks.enumerated() {
            let item = (mark.isTitle ? "Title" : mark.subtitle == true ? "Caption" : "Marker") + " #\(index+1) omitted"
            switch mark.anchor {
            case .sequence:
                details.append(item + " · " + Self.interval(mark.start, mark.end, clock))
            case .clip(let id):
                if let target = marked[id] {
                    details.append(item + " · " + target.lane + " · " + Self.interval(target.start + mark.start, target.start + mark.end, clock))
                }
            case .source(let id):
                if let source = byID[id] {
                    details.append(item + " · Source time · " + label(source.url.lastPathComponent) + " · " + Self.interval(mark.start, mark.end, clock))
                }
            }
        }
        sequence.marks = []
        let sequenceLayers = sequence.pictureLayers ?? []
        sequence.pictureLayers = nil
        sequence.cameraAngles = nil
        for i in sequence.tracks.indices {
            for j in sequence.tracks[i].clips.indices {
                sequence.tracks[i].clips[j].transition = nil
                sequence.tracks[i].clips[j].audioCrossfade = nil
            }
        }
        let clean = NLEProject(sources: project.sources.filter { used.contains($0.id) } + replacements, sequences: [sequence])
        let data = try self == .otio ? SequenceOTIO.data(clean, sequenceID: sequenceID) : SequenceFCPXML.data(clean, sequence: sequence)
        _ = try read(data)
        let loss = omitted.keys.sorted().map { "\($0) × \(omitted[$0] ?? 0)" }.joined(separator: "\n")
        let mapping = self == .fcpxml ? "Connected video lanes above a gap, audio below. Roles map to dialogue, music or effects." :
            "Ordered picture and sound tracks. VideoNest metadata stores A/V links and roles."
        let cutCount = cuts == 1 ? "1 cut" : "\(cuts) cuts"
        let trackCount = sequence.tracks.count == 1 ? "1 track" : "\(sequence.tracks.count) tracks"
        var report = "\(cutCount) · \(trackCount) · \(sequence.settings.frameRateLabel)\n\(mapping)\n\n" +
            "Includes full local paths to original media, including hidden tracks. Cuts alone expose unmasked imagery. Share a rendered movie alone for privacy.\n" +
            "Track locks, automation, channel layout, timecode origin and project settings outside picture size and rate stay in Studio.\n" +
            (loss.isEmpty ? "" : "\nChanges in the simplified copy\n" + loss)
        if !segments.isEmpty {
            report = "Rendered clips · \(segments.count) · New folder with MOV media. Normal cuts still link to originals. Keep the folder in place.\n" +
                "Each MOV contains one clip with its edits and no extra handles. Hidden and muted tracks also generate media. Video is opaque. Track mix, transitions, titles and shared effects are excluded. Check layered edits and audio before delivery.\n\n" + report
        }
        for layer in sequenceLayers {
            details.append("Adjustment layer omitted · " + Self.interval(layer.start, layer.end, clock))
        }
        if !details.isEmpty {
            report += "\n\nAffected edits · Timeline In – Out (exclusive) unless marked as source time · non-drop · t = 1/35,280,000 s\n" + details.joined(separator: "\n\n")
        }
        return Output(data: data, report: report, segments: segments)
    }
}
