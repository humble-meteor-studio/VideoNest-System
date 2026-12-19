// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

extension SequenceEditor {
    private func confirm(_ plan: NLEPreview, label: String, detail: Bool) -> Bool {
        guard detail || !plan.removedMarks.isEmpty || !plan.changedMarks.isEmpty else { return true }
        var lines = [String]()
        let overwrite = Set(plan.overwrittenClips)
        let affected = Set(plan.affectedClips)
        for track in sequence.tracks {
            for part in track.clips where affected.contains(part.id) {
                let name = part.name.isEmpty ? project.sources.first { $0.id == part.sourceID }?.url.lastPathComponent : part.name
                let time = VisualTimeline.time(Double(part.start) / Double(NLETime.scale), precise: true)
                lines.append("\(overwrite.contains(part.id) ? "Replace" : "Change") · \(track.name) · \(time) · \(name ?? "Clip")")
            }
        }
        lines += plan.removedMarks.map { "Remove mark · " + $0.text }
        lines += plan.changedMarks.map { "Adjust mark · " + $0.text }
        if lines.isEmpty { return true }
        let alert = NSAlert()
        alert.messageText = "\(label) · \(plan.affectedClips.count) affected clips"
        let shifted = sequence.tracks.filter { track in
            track.clips.contains { affected.contains($0.id) && !overwrite.contains($0.id) }
        }
        let codes = TimelineTrackRow.rows(sequence, routing: routing).filter { row in
            shifted.contains { $0.id == row.track.id }
        }.map(\.title)
        let summary = codes.isEmpty || label != "Insert" ? "" : "Tracks shifted or split · " + codes.joined(separator: ", ") + "\n\n"
        alert.informativeText = summary + lines.prefix(14).joined(separator: "\n") +
            (lines.count > 14 ? "\n… and \(lines.count - 14) more changes" : "")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: label)
        return alert.runModal() == .alertSecondButtonReturn
    }

    @discardableResult
    func place(source: NLESource, sourceIn: Int64, sourceOut: Int64, at: Int64, videoTrack: UUID?,
               audioTrack: UUID?, hasAudio: Bool, overwrite: Bool) -> Bool {
        guard busy == nil, !closed else { return false }
        player.pause()
        do {
            let plan = try history.previewPlacement(sequence: sequence.id, source: source, sourceIn: sourceIn,
                sourceOut: sourceOut, at: at, videoTrack: videoTrack, audioTrack: audioTrack,
                hasAudio: hasAudio, overwrite: overwrite)
            guard confirm(plan, label: overwrite ? "Overwrite" : "Insert", detail: true) else { return false }
            try commit(plan.project)
            selection = Set(sequence.tracks.filter { $0.id == videoTrack || $0.id == audioTrack }
                .flatMap(\.clips).filter { $0.start == at && $0.sourceID == source.id }.map(\.id))
            return true
        } catch { report(error); return false }
    }

    func placeDropped(_ url: URL, _ at: Int64, _ track: UUID, _ overwrite: Bool) {
        guard busy == nil, !closed, url.isFileURL,
              let target = sequence.tracks.first(where: { $0.id == track }) else { return }
        guard !target.locked else { report(NLEProject.Failure.locked(track)); return }
        player.pause()
        let previous = project
        let routingAtDrop = routing
        busy = "Verifying dropped media…"
        work = Task {
            defer { busy = nil }
            do {
                let source: NLESource
                if let known = previous.sources.first(where: { NLEReference.key($0.url) == NLEReference.key(url) }) {
                    try await NLEMedia.verify(known)
                    source = known
                } else { source = try await NLEImport.scan(url) }
                let sound = source.isStill == true ? false : try await !NLEImport.restrictedAsset(url)
                    .loadTracks(withMediaType: .audio).isEmpty
                try Task.checkCancellation()
                guard previous == project, !closed else { return }
                let audio: UUID?
                let video = target.kind == .video ? track : nil
                // A direct drop explicitly selects its row. The audio target
                // still controls whether camera sound accompanies the picture.
                if target.kind == .audio {
                    guard sound else { throw SequenceImport.Issue("This source has no audio to drop.") }
                    audio = track
                } else {
                    guard source.audioOnly != true else { throw SequenceImport.Issue("Drop this source on an audio track.") }
                    let routing = NLETrackRouting(video: .track(track), audio: routingAtDrop.audio)
                    let result = try routing.resolve(in: sequence, video: true, audio: sound)
                    audio = result.audio.map { sequence.tracks[$0].id }
                }
                busy = nil
                place(source: source, sourceIn: 0, sourceOut: source.isStill == true ? min(source.duration, 5 * NLETime.scale) : source.duration,
                      at: at, videoTrack: video, audioTrack: audio, hasAudio: sound, overwrite: overwrite)
            } catch is CancellationError {} catch { report(error) }
        }
    }

    func moveClip(_ id: UUID, _ track: UUID, _ at: Int64) {
        useTool(.transfer(to: track, at: at), ids: [id])
    }

    func useTool(_ tool: NLETool, ids: Set<UUID>? = nil) {
        guard busy == nil, !closed else { return }
        player.pause()
        do {
            let plan = try history.previewTool(sequence: sequence.id, selection: ids ?? selection, tool)
            let deleting: Bool
            if case .rippleDelete = tool { deleting = true } else { deleting = false }
            guard confirm(plan, label: deleting ? "Ripple Delete" : "Apply Edit", detail: deleting) else { return }
            try commit(plan.project)
        } catch { report(error) }
    }
}

struct SequenceEditTools: View {
    @ObservedObject var model: SequenceEditor
    var body: some View {
        Menu {
            Button("Match Frame") { model.matchFrame() }
            Button("Try Another Shot…") { model.tryAnotherShot() }
            Divider()
            Button("Blade at Playhead") { model.command("split") }
            Button("Lift · Leave Gap") { model.command("delete") }
            Button("Ripple Delete…") { model.useTool(.rippleDelete) }
            Divider()
            if model.selection.count == 1, let clip = model.selected, clip.linkID != nil {
                Menu("Split Edit · J / L") {
                    Button("Set This In to Playhead") {
                        model.apply(.splitTrim(clip.id, from: model.player.position, to: clip.end))
                    }.disabled(model.player.position >= clip.end || model.player.position == clip.start)
                    Button("Set This Out to Playhead") {
                        model.apply(.splitTrim(clip.id, from: clip.start, to: model.player.position))
                    }.disabled(model.player.position <= clip.start || model.player.position == clip.end)
                }.help("Option-drag an edge to move only this side of the linked edit.")
            }
            shifts("Ripple Edit · Out", NLETool.ripple)
            shifts("Rolling Edit · Next Cut", NLETool.roll)
            shifts("Slip", NLETool.slip)
            shifts("Slide", NLETool.slide)
            if let clip = model.selected, let track = model.sequence.tracks.first(where: { $0.clips.contains(clip) }) {
                Menu("Move to Track") {
                    ForEach(model.sequence.tracks.filter { $0.kind == track.kind && $0.id != track.id }) { row in
                        Button(row.name) { model.moveClip(clip.id, row.id, clip.start) }.disabled(row.locked)
                    }
                }.disabled(model.selection.count != 1)
            }
            Divider()
            Button("Group Clips") { model.useTool(.group) }
            Button("Ungroup Clips") { model.useTool(.ungroup) }
            Button("Link Audio and Video") { model.useTool(.link) }
            Button("Unlink Audio and Video") { model.useTool(.unlink) }
            if let clip = model.selected, let delta = model.sequence.syncDelta(clip) {
                Button(String(format: "Restore Sync (%+.3f s)", Double(delta) / Double(NLETime.scale))) {
                    model.useTool(.restoreSync)
                }.disabled(delta == 0 || model.selection.count != 1)
            }
        } label: { Label("Edit Tools", systemImage: "scissors") }
            .help("Edit Tools").disabled(model.selection.isEmpty || model.busy != nil)
    }

    private func shifts(_ title: String, _ operation: @escaping (Int64) -> NLETool) -> some View {
        Menu(title) {
            ForEach([-10,-1,1,10], id: \.self) { amount in
                Button("\(amount > 0 ? "+" : "")\(amount) frame\(abs(amount) == 1 ? "" : "s")") {
                    model.useTool(operation(Int64(amount) * model.tick))
                }
            }
        }
    }
}
