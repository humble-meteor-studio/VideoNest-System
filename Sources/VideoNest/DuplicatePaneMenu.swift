// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// A context click can target B while A remains selected and audible.
/// Capture the comparison at presentation and validate it again at dispatch.
@MainActor
struct DuplicatePaneActions {
    let playback: Playback
    let player: DuplicateComparisonPlayer
    let inspect: (DuplicateFile) -> Void
    let open: () -> Void
    let collapse: () -> Void
    var review: DuplicateReview { playback.duplicates }

    enum Command { case show, both, listen, mute, open, inspector, finder, health, keep, mark, trash, undo }

    struct Target {
        let file: DuplicateFile
        let group: Int
        let pair: [URL]

        init(_ file: DuplicateFile, group: Int, files: [DuplicateFile]) {
            self.file = file
            self.group = group
            self.pair = files.map(\.url)
        }

        var letter: String? { pair.count == 2 ? (pair.first == file.url ? "A" : "B") : nil }
    }

    @discardableResult
    func perform(_ command: Command, on target: Target) -> Bool {
        let file = target.file
        let url = file.url
        guard playback.showsDuplicates, !playback.fileOperation, review.work == nil, !review.moving,
              review.page == .groups, review.index == target.group, review.comparison.map(\.url) == target.pair,
              target.pair.contains(url) else { return false }
        if command == .undo {
            guard review.canUndo else { return false }
            collapse()
            review.undo(playback)
            return true
        }
        guard file.unchanged else {
            collapse()
            review.notice = "File changed or unavailable. Scan again."
            return false
        }
        switch command {
        case .show, .both:
            guard target.letter != nil else { return false }
            player.show(command == .show ? url : nil)
        case .listen, .mute:
            guard player.sides.contains(where: { $0.url == url && !$0.info.audioTracks.isEmpty }) else { return false }
            player.listen(to: command == .listen ? url : nil)
        case .open:
            review.select(url)
            open()
        case .inspector:
            inspect(file)
        case .finder:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .health:
            guard !playback.health.running else { return false }
            collapse()
            review.select(url)
            playback.health.checkCurrent(url)
        case .keep, .mark, .trash:
            guard review.group?.files.count ?? 0 > 1 else { return false }
            if command == .trash && !player.presents(url, in: review.comparison) { return false }
            if command == .trash || (command == .mark && !review.choice.remove.contains(url)) {
                if let reason = review.removalLock(file) {
                    collapse()
                    review.notice = reason
                    return false
                }
            }
            collapse()
            if command == .trash { review.remove(url, playback: playback) }
            else { review.choose(url, keep: command == .keep) }
        case .undo: return false
        }
        return true
    }
}

struct DuplicatePaneMenu: View {
    let actions: DuplicatePaneActions
    let target: DuplicatePaneActions.Target

    @ObservedObject private var player: DuplicateComparisonPlayer

    init(actions: DuplicatePaneActions, target: DuplicatePaneActions.Target) {
        self.actions = actions
        self.target = target
        self.player = actions.player
    }

    var body: some View {
        let review = actions.review
        let url = target.file.url
        let protected = review.removalLock(target.file) != nil
        let marked = review.choice.remove.contains(url)
        let kept = review.choice.keep.contains(url)
        let multiple = (review.group?.files.count ?? 0) > 1
        Text((target.letter.map { $0 + " · " } ?? "") + url.lastPathComponent)
            .lineLimit(1).truncationMode(.middle)
        Divider()
        if let letter = target.letter {
            if player.solo {
                item("Show Both", "rectangle.split.2x1", .both)
            } else {
                item("Show \(letter) Only", "rectangle", .show)
            }
        }
        if player.sides.contains(where: { $0.url == url && !$0.info.audioTracks.isEmpty }) {
            if player.audio == url { item("Mute", "speaker.slash", .mute) }
            else { item("Listen to " + (target.letter ?? "Video"), "speaker.wave.2", .listen) }
        }
        item("Open in Player", "play.rectangle", .open)
        Divider()
        item("Show File Information…", "info.circle", .inspector)
        item("Show in Finder", "folder", .finder)
        item("Check Video Health", "waveform.path.ecg", .health)
            .disabled(actions.playback.health.running)
        if multiple || review.canUndo { Divider() }
        if multiple {
            item(kept ? "Uncheck Keep" : "Keep", kept ? "checkmark.circle.fill" : "checkmark.circle", .keep)
            item(marked ? "Unmark for Cleanup" : "Mark for Cleanup", marked ? "checkmark.square" : "square", .mark)
                .disabled(protected && !marked)
        }
        if review.canUndo { item("Undo Last Action", "arrow.uturn.backward", .undo) }
        if multiple {
            Divider()
            item("Move \(target.letter ?? "Video") to Trash", "trash", .trash).disabled(protected)
        }
    }

    private func item(_ title: String, _ symbol: String, _ command: DuplicatePaneActions.Command) -> some View {
        Button(role: command == .trash ? .destructive : nil) {
            actions.perform(command, on: target)
        } label: { Label(title, systemImage: symbol) }
    }
}
