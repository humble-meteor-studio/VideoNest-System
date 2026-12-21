// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ReviewCleanupView: View {
    @ObservedObject var playback: Playback
    let close: () -> Void
    @State private var plan = ReviewCleanup.Plan()
    @State private var selected = Set<URL>()
    @State private var confirmation: [ReviewCleanup.Candidate] = []
    @State private var trash = false
    @State private var history = false
    @State private var receipts: [CleanupReceipt] = []
    @State private var restoring: [CleanupReceipt] = []
    @State private var clear = false
    @State private var job: Task<Void, Never>?
    @State private var status = ""

    private var directory: URL { ReviewStore.storageDirectory }
    private var confirming: Bool { !confirmation.isEmpty || !restoring.isEmpty }

    static func confirmationTitle(_ count: Int) -> String {
        count == 1 ? "Confirm 1 selected video" : "Confirm \(count) selected videos"
    }

    static func destinationLabel(_ path: String, confirming: Bool, trash: Bool) -> String {
        guard confirming else { return "If archived → " + path }
        return trash ? "→ Trash" : "→ " + path
    }

    static func subtitleLabel(included: Bool, confirming: Bool, trash: Bool) -> String {
        guard included, !confirming || !trash else { return " · Stays here" }
        return confirming ? " → Archive with video" : " · Moves only if archived"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Review Cleanup", systemImage: "archivebox").font(.title2.bold())
                Spacer()
                if confirming {
                    Button("Back", action: back).disabled(job != nil)
                } else {
                    Button(history ? "Current List" : "Move History") {
                        history.toggle()
                        refresh()
                    }.disabled(job != nil)
                    Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                        .labelStyle(.iconOnly).disabled(job != nil)
                }
                Button("Done", action: close).disabled(playback.fileOperation)
            }
            if !status.isEmpty || job != nil {
                HStack {
                    if job != nil { ProgressView().controlSize(.small) }
                    Text(status).font(.callout)
                    Spacer()
                    if job != nil && playback.fileOperation { Button("Stop") { job?.cancel() } }
                }
            }
            Group {
                if history { historyPage.guideSection("review-restore-a-move-or-clear-history") }
                else { previewPage }
            }.disabled(job != nil)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            history = playback.visibleVideoCount == 0
            refresh()
        }
        .onDisappear { job?.cancel() }
        .onExitCommand {
            if playback.fileOperation { job?.cancel() }
            else if confirming { back() }
            else { close() }
        }
        .alert("Clear all move history?", isPresented: $clear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { changeHistory(clearAll: true) }
        } message: {
            Text("Files stay where they are. You will need Finder to restore them after clearing this history.")
        }
    }

    private func back() {
        restoring = []
        confirmation = []
        trash = false
        status = ""
    }

    private func refresh() {
        guard job == nil else { return }
        status = "Checking files…"
        plan = .init()
        receipts = []
        selected = []
        job = Task {
            defer { job = nil }
            do {
                if history { receipts = try await Self.readHistory(directory) }
                else { plan = try await ReviewCleanup.preview(playback) }
                status = ""
            } catch { status = error.localizedDescription }
        }
    }

    @concurrent private static func readHistory(_ directory: URL) async throws -> [CleanupReceipt] {
        try CleanupJournal(directory: directory).history()
    }

    @ViewBuilder private var previewPage: some View {
        if confirming {
            Text(Self.confirmationTitle(confirmation.count)).font(.headline)
            Text(trash ? "This may be the only copy. Subtitles stay in place. Finder may be needed to restore files. Emptying Trash cannot be undone."
                       : "This may be the only copy. Archiving moves the listed files and frees no disk space.")
        } else {
            HStack {
                ForEach(ReviewStatus.allCases, id: \.self) { rating in
                    let total = plan.totals[rating] ?? .init()
                    VStack(alignment: .leading) {
                        Text(rating.rawValue).font(.caption).foregroundStyle(.secondary)
                        Text("\(total.count) · " + ByteCountFormatter.string(fromByteCount: total.bytes, countStyle: .file))
                            .font(.headline)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("Current list · Video sizes exclude subtitles. Archiving frees no disk space.")
                .font(.callout).foregroundStyle(.secondary)
        }
        candidateList
        HStack {
            if confirming {
                Spacer()
                if trash {
                    Button("Move to Trash", role: .destructive, action: perform).buttonStyle(.borderedProminent)
                } else {
                    Button("Archive", action: perform).amberPrimary()
                }
            } else {
                Button("Select All") { selected = Set(plan.candidates.map(\.id)) }
                Button("None") { selected = [] }
                Text("\(selected.count) selected")
                Spacer()
                Button("Move to Trash…", role: .destructive) { confirm(true) }.disabled(selected.isEmpty)
                Button("Archive Selected…") { confirm(false) }
                    .amberPrimary().disabled(!plan.candidates.contains { selected.contains($0.id) && $0.archiveIssue == nil })
            }
        }
    }

    private var candidateList: some View {
        let items = confirming ? confirmation : plan.candidates
        let folders = Dictionary(grouping: items) { $0.id.deletingLastPathComponent() }
        return List {
            if items.isEmpty { Text("No eligible Remove Later videos in this list.") }
            ForEach(folders.keys.sorted(by: { $0.path < $1.path }), id: \.self) { folder in
                Section(folder.path) {
                    ForEach(folders[folder] ?? []) { candidate in
                        candidateRow(candidate)
                    }
                }
            }
            if !confirming && !plan.excluded.isEmpty {
                Section("Excluded") {
                    ForEach(plan.excluded.keys.sorted(by: { $0.path < $1.path }), id: \.self) { url in
                        Text(url.path + " — " + (plan.excluded[url] ?? "Unavailable"))
                    }
                }
            }
        }
    }

    private func candidateRow(_ item: ReviewCleanup.Candidate) -> some View {
        HStack {
            if !confirming {
                Toggle("Select " + item.id.lastPathComponent, isOn: Binding(
                    get: { selected.contains(item.id) },
                    set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }))
                    .toggleStyle(.checkbox).amberControl().labelsHidden()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.id.path).fontWeight(.medium)
                if let issue = item.archiveIssue, !confirming {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(Self.destinationLabel(item.folder.appendingPathComponent(item.id.lastPathComponent).path,
                                               confirming: confirming, trash: trash))
                        .foregroundStyle(.secondary)
                }
                ForEach(item.subtitles, id: \.url) { track in
                    Text(track.url.lastPathComponent + Self.subtitleLabel(included: item.archiveIssue == nil && item.included.contains(track.url),
                                                                         confirming: confirming, trash: trash)).font(.caption)
                }
            }.textSelection(.enabled)
            Spacer()
            if !confirming {
                Button("Review") {
                    close()
                    playback.inspectVisual(item.id, seconds: nil)
                }
            }
        }.padding(.vertical, 4)
    }

    private func confirm(_ toTrash: Bool) {
        do {
            confirmation = try plan.selection(selected, trash: toTrash)
            let blocked = selected.count - confirmation.count
            status = blocked > 0 ? "Excluded from archive due to subtitle checks (\(blocked)). Go back to see details." : ""
            trash = toTrash
        } catch { status = error.localizedDescription }
    }

    private func perform() {
        let frozen = confirmation
        guard plan.session == playback.queueID, plan.files == playback.visibleFiles,
              !frozen.isEmpty, frozen.map(\.id) == (try? plan.selection(selected, trash: trash).map(\.id)),
              playback.beginReviewCleanup() else {
            status = "The playing list changed or is busy. Go back and refresh."
            return
        }
        let session = plan.session
        playback.reviews.flush()
        job = Task {
            let result = await ReviewCleanup.perform(frozen, trash: trash, directory: directory, approved: { item in
                playback.queueID == session &&
                    playback.reviews.duplicateRating(item.identity) == .removeLater &&
                    !ReviewCleanup.Protection.current(playback).contains(item.id)
            }, progress: { status = $0 })
            finish(result)
        }
    }

    @ViewBuilder private var historyPage: some View {
        Text(confirming ? "Check the paths before restoring. A conflict skips the video and its linked subtitles."
             : "Source and destination paths, file identities, dates and results stay on this Mac until cleared. History contains no backup. Check Finder if a file is missing. Emptied Trash cannot be restored.")
            .font(.callout).foregroundStyle(.secondary)
        let groups = Dictionary(grouping: confirming ? restoring : receipts, by: \.batch)
        let batches = groups.keys.sorted { (groups[$0]?.first?.date ?? .distantPast) > (groups[$1]?.first?.date ?? .distantPast) }
        List {
            if receipts.isEmpty { Text("No recorded moves.") }
            ForEach(batches, id: \.self) { batch in
                if let rows = groups[batch], let first = rows.first {
                    Section {
                        ForEach(rows) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.source.path).fontWeight(.medium)
                                    Text("→ " + (row.destination?.path ?? "Trash")).foregroundStyle(.secondary)
                                    Text(row.state.rawValue + (row.message.isEmpty ? "" : " · " + row.message))
                                        .font(.callout)
                                }.textSelection(.enabled)
                                Spacer()
                                if !confirming && row.canRestore {
                                    if let video = row.videoSource, video != row.source,
                                       let linked = rows.first(where: { $0.source == video && $0.canRestore }) {
                                        Button("Restore with Video…") { restoring = [linked, row] }
                                    } else {
                                        Button("Restore…") { restoring = [row] }
                                    }
                                }
                            }.padding(.vertical, 4)
                        }
                    } header: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text((first.duplicate ? "Duplicate Review · " : "") + first.date.formatted())
                                Text(summary(rows)).font(.caption)
                            }
                            Spacer()
                            let eligible = rows.filter(\.canRestore)
                            if !confirming && !eligible.isEmpty {
                                Button("Restore Group…") { restoring = eligible }
                            }
                        }
                    }
                }
            }
        }
        HStack {
            Spacer()
            if confirming {
                Button(restoring.count == 1 ? "Restore File" : "Restore \(restoring.count) Files") { changeHistory(clearAll: false) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Clear History…", role: .destructive) { clear = true }.disabled(receipts.isEmpty)
            }
        }
    }

    private func summary(_ rows: [CleanupReceipt]) -> String {
        let counts = Dictionary(grouping: rows, by: \.state)
        let states: [CleanupReceipt.State] = [.moved, .skipped, .failed, .queued, .restored, .pending, .restoring]
        return states.compactMap { state in
            counts[state].map { "\($0.count) " + state.rawValue.lowercased() }
        }.joined(separator: " · ")
    }

    private func changeHistory(clearAll: Bool) {
        guard playback.beginReviewCleanup() else { status = "Wait for the current operation to finish."; return }
        status = clearAll ? "Clearing history…" : "Restoring files…"
        let selection = Set(restoring.map(\.id))
        job = Task {
            let result = await Self.update(directory, clearAll: clearAll, ids: selection)
            finish(result)
        }
    }

    @concurrent private static func update(_ directory: URL, clearAll: Bool, ids: Set<UUID>) async -> ReviewCleanup.Result {
        var result = ReviewCleanup.Result()
        do {
            let journal = try CleanupJournal(directory: directory)
            if clearAll { try journal.clear() }
            else { try journal.restore(ids, removing: &result.removed) }
        } catch is CancellationError { result.error = "Stopped." }
        catch { result.error = "Check History and Finder. " + error.localizedDescription }
        return result
    }

    private func finish(_ result: ReviewCleanup.Result) {
        playback.finishReviewCleanup(removing: result.removed)
        back()
        history = true
        receipts = []
        status = result.error ?? (Task.isCancelled ? "Stopped." : "")
        job = Task {
            defer { job = nil }
            do { receipts = try await Self.readHistory(directory) }
            catch { status += " History unavailable. " + error.localizedDescription }
        }
    }
}
