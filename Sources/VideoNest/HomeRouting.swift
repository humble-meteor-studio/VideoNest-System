// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct KeptProposal: Equatable {
    let selection: [URL]
    let visible: [URL]
    let cameras: Int
    let ids: [URL: String]

    init(selection: [URL], visible: [URL], cameras: Int, ids: [URL: String]) {
        let shown = Set(visible), eligible = Set(selection)
        self.selection = selection
        self.visible = selection.filter(shown.contains)
        self.cameras = cameras
        self.ids = ids.filter { key, _ in eligible.contains(key) }
    }

    var hidden: Int { selection.count - visible.count }
    var summary: String {
        var lines = ["\(selection.count + cameras) Keep · \(selection.count) eligible · \(hidden) eligible hidden by filters"]
        if cameras > 0 { lines.append("\(cameras) excluded 360° recording" + (cameras == 1 ? "" : "s")) }
        if selection.isEmpty { lines.append("No eligible videos. Keep a regular video to continue.") }
        else if visible.isEmpty { lines.append("No visible videos. Change the filters or choose All eligible.") }
        lines.append("Whole videos in review order. Originals and ratings stay unchanged.")
        return lines.joined(separator: "\n")
    }

    func difference(from old: KeptProposal, visibleOnly: Bool) -> String? {
        let current = visibleOnly ? visible : selection
        let previous = visibleOnly ? old.visible : old.selection
        let before = Set(previous), after = Set(current)
        let removed = previous.filter { !after.contains($0) }
        let added = current.filter { !before.contains($0) }
        let changed = current.filter { before.contains($0) && old.ids[$0] != ids[$0] }
        guard current != previous || !changed.isEmpty else { return nil }
        var detail = ["Review changed (\(previous.count) → \(current.count))."]
        for (label, urls) in [("Removed", removed), ("Added", added), ("Replaced", changed)] {
            if let url = urls.first {
                detail.append("\(label) \(urls.count) · \(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)")
            }
        }
        if detail.count == 1 { detail.append("The order changed.") }
        if current.isEmpty { detail.append("No eligible videos in this scope.") }
        detail.append("Cancel and confirm the new selection in Review.")
        return detail.joined(separator: " ")
    }
}

extension Playback {
    var keptSnapshot: KeptProposal {
        KeptProposal(selection: homeKeptVideos, visible: visibleFiles,
                     cameras: homeKeptCameraCount, ids: reviews.cachedIdentities)
    }
}

struct KeptProjectButton: View {
    @ObservedObject var playback: Playback
    var body: some View {
        Button {
            let proposal = playback.keptSnapshot
            if proposal.cameras == 0 && !proposal.selection.isEmpty && proposal.hidden == 0 {
                playback.requestProject(kept: proposal.selection)
            } else {
                playback.keptProposal = proposal
            }
        } label: {
            Label("Create Project from Kept Videos…", systemImage: "timeline.selection")
        }
        .disabled(!playback.reviewing || playback.reviewCount(.keep) == 0 || playback.preparingReviews)
        Button("Scene Collection…", systemImage: "rectangle.stack") { playback.showSceneShelf() }
            .help("Review named intervals, play them in order or create a project from them.")
    }
}

// The menu closes before the alert is presented. Hold the proposal on the
// persistent workspace, including the identities that earned each Keep.
struct KeptConfirmation: ViewModifier {
    @ObservedObject var playback: Playback

    private func confirm(_ proposal: KeptProposal, visibleOnly: Bool) {
        DispatchQueue.main.async {
            guard playback.reviewing, !playback.preparingReviews else {
                playback.openError = "Review changed. Check the selection again."
                return
            }
            if let issue = playback.keptSnapshot.difference(from: proposal, visibleOnly: visibleOnly) {
                playback.openError = issue
                return
            }
            playback.requestProject(kept: visibleOnly ? proposal.visible : proposal.selection, visibleOnly: visibleOnly)
        }
    }

    func body(content: Content) -> some View {
        content.alert("Create Project from Kept Videos?", isPresented: Binding(
            get: { playback.keptProposal != nil },
            set: { if !$0 { playback.keptProposal = nil } }
        ), presenting: playback.keptProposal) { proposal in
            if !proposal.selection.isEmpty {
                Button("All eligible (\(proposal.selection.count))") { confirm(proposal, visibleOnly: false) }
                    .keyboardShortcut(.defaultAction)
                if proposal.hidden > 0 {
                    Button("Visible only (\(proposal.visible.count))") { confirm(proposal, visibleOnly: true) }
                        .disabled(proposal.visible.isEmpty)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { proposal in Text(proposal.summary) }
    }
}
