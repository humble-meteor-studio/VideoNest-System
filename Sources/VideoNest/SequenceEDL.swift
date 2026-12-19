// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

enum SequenceEDL {
    static func render(_ project: NLEProject, sequence: NLESequence) throws -> String {
        let settings = sequence.settings
        let tracks = sequence.tracks.filter { $0.kind == .video && !$0.clips.isEmpty }
        let fps = settings.fpsNumerator
        guard !sequence.hasPictureLayers, settings.fpsDenominator == 1, [24, 25, 30].contains(fps),
              let frame = settings.frameDuration, tracks.count == 1, tracks[0].hidden != true,
              tracks[0].clips.count <= 999, sequence.marks.allSatisfy({ !$0.isTitle }) else {
            throw SequenceImport.Issue("EDL requires one visible video track, 24, 25 or 30 fps, up to 999 cuts and no titles or adjustment layers.")
        }
        let sources = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0) })
        var reels = [UUID: String]()
        var rows = ["TITLE: VIDEONEST", "FCM: NON-DROP FRAME", ""]
        func code(_ time: Int64) throws -> String {
            guard time >= 0, time < NLETime.scale * 86400, time % frame == 0 else {
                throw SequenceImport.Issue("EDL cuts must be frame-aligned and below 24 hours.")
            }
            let n = Int(time / frame)
            return String(format: "%02d:%02d:%02d:%02d", n / fps / 3600, (n / fps / 60) % 60, (n / fps) % 60, n % fps)
        }
        for (i, clip) in tracks[0].clips.enumerated() {
            guard let source = sources[clip.sourceID], source.isStill != true, source.audioOnly != true,
                  clip.sourceOut - clip.sourceIn == clip.duration, clip.opacity == 1, clip.x == 0, clip.y == 0,
                  clip.transform == nil, clip.frozenAt == nil, settings.background == nil,
                  clip.transition == nil, clip.keyframes?.isEmpty != false,
                  clip.reverse != true, (clip.ramp ?? 0) == 0, clip.adjustments == nil, clip.pictureEffects == nil, clip.stabilization == nil, !clip.hasSelectiveEffects,
                  clip.scale == 1, source.presentationTimes.first == 0 else {
                throw SequenceImport.Issue("EDL supports untransformed, normal-speed video cuts only.")
            }
            if reels[source.id] == nil {
                for (index, time) in source.presentationTimes.enumerated() where time != Int64(index) * frame {
                    throw SequenceImport.Issue("EDL needs constant-rate video matching the sequence frame rate.")
                }
                reels[source.id] = String(format: "R%07d", reels.count + 1)
            }
            let name = source.url.lastPathComponent
            guard name.utf8.allSatisfy({ (32...126).contains($0) }) else {
                throw SequenceImport.Issue("Use ASCII source names for CMX interchange.")
            }
            let codes = try [clip.sourceIn, clip.sourceOut, clip.start, clip.end].map(code).joined(separator: " ")
            rows.append(String(format: "%03d  ", i + 1) + (reels[source.id] ?? "") + " V     C        " + codes)
            rows.append("* FROM CLIP NAME: " + name)
            rows.append("")
        }
        return rows.joined(separator: "\r\n")
    }
}

extension SequenceEditor {
    func saveEDL() {
        player.pause()
        do {
            let text = try SequenceEDL.render(project, sequence: sequence)
            let panel = NSSavePanel()
            panel.title = "Export Video Cuts · CMX 3600"
            panel.message = "Video cuts only. No sound, markers, effects or media. Reels are numbered from 1. Source time starts at zero. Reconnect originals manually."
            panel.nameFieldStringValue = "Cuts.edl"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        } catch { report(error) }
    }
}

extension SequenceEditor {
    func saveOTIO() {
        guard ready else { return }
        player.pause()
        let panel = NSSavePanel()
        panel.title = "Export Multitrack Cuts · OpenTimelineIO"
        panel.message = "Includes local file paths, clip names, audio and video cuts, gaps and track order. No media, effects, transitions, titles or mix levels. Review paths before sharing."
        if sequence.tracks.contains(where: { $0.clips.contains { $0.masks != nil } }) {
            panel.message = "Masks are omitted. These cuts link to unredacted originals and include local file paths. Export a rendered movie to share the masked result."
        }
        panel.nameFieldStringValue = "Timeline.otio"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension.lowercased() == "otio" else { message = "Use an .otio file name."; return }
        let snapshot = project, id = sequence.id
        busy = "Exporting timeline…"
        Task {
            defer { busy = nil }
            do {
                try await Task.detached(priority: .utility) {
                    let data = try SequenceOTIO.data(snapshot, sequenceID: id)
                    try data.write(to: url, options: .withoutOverwriting)
                }.value
                notice = "Exported multitrack cuts to " + url.lastPathComponent
            } catch { report(error) }
        }
    }
}
