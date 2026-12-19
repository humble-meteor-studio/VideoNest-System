// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension SequenceEditor {
    func focusCut(incoming: Bool) {
        guard mode == .precision, busy == nil, !closed, !composing, !player.playing else { return }
        let edges = incoming ? cutIndex.incoming : cutIndex.outgoing
        guard let id = edges[player.position] else { return }
        viewer.pause()
        selection = [id]
        enterTrimAtEnd = !incoming
        mode = .trim
    }

    func goToCut(forward: Bool) {
        guard mode == .precision, busy == nil, !closed, !composing else { return }
        let cursor = cutIndex.cursor(at: player.position)
        guard let target = forward ? cursor.next : cursor.previous else { return }
        viewer.pause()
        player.seek(target)
        cutVisited.send(())
    }
}

struct SequenceCutControls: View {
    @ObservedObject var model: SequenceEditor
    @ObservedObject private var player: NLEPlayback

    init(model: SequenceEditor) {
        self.model = model
        player = model.player
    }

    var body: some View {
        let map = model.cutIndex
        let cursor = map.cursor(at: player.position)
        let count = "\(cursor.passed)/\(map.times.count)"
        let label = map.layer.map { "V\($0)" } ?? "–"
        HStack(spacing: 3) {
            Button { model.goToCut(forward: false) } label: { Image(systemName: "backward.end") }
                .disabled(cursor.previous == nil)
                .accessibilityLabel("Previous Cut").help("Previous Cut (⌥←)")
            Menu {
                Button("Trim Incoming Clip") { model.focusCut(incoming: true) }
                    .disabled(player.playing || map.incoming[player.position] == nil)
                Button("Trim Outgoing Clip") { model.focusCut(incoming: false) }
                    .disabled(player.playing || map.outgoing[player.position] == nil)
                Divider()
                Button("Match Frame") { model.matchFrame() }
                Button("Try Another Shot…") { model.tryAnotherShot() }
                Divider()
                Picker("Review cuts on", selection: $model.reviewTrackID) {
                    Text("Follow Selection").tag(UUID?.none)
                    ForEach(model.sequence.tracks.filter { $0.kind == .video }) { track in
                        Text(track.name).tag(Optional(track.id))
                    }
                }
            } label: {
                Text("\(label)  \(count)").monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
            .menuStyle(.borderlessButton).frame(width: 76)
            .help("Review cuts on \(label) · \(count). Choose a picture track or match a frame.")
            .accessibilityLabel("Cut Review, \(label), \(count)")
            Button { model.goToCut(forward: true) } label: { Image(systemName: "forward.end") }
                .disabled(cursor.next == nil)
                .accessibilityLabel("Next Cut").help("Next Cut (⌥→)")
        }
        .buttonStyle(.borderless)
        .disabled(model.busy != nil || model.mode != .precision || model.composing)
    }
}
