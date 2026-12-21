// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The check belongs to an exact output scope. A delivery receipt belongs to
/// the edit that produced it, independent of the next output choice.
struct StudioProgress: Sendable, Equatable {
    struct Key: Equatable, Sendable {
        let project: UUID
        let sequence: UUID
        let generation: UInt64
        let checking: Bool
        let checkedAt: Date?
        let reportKey: String?
    }
    let key: Key
    let revision: String
    let originalsUnchanged: Bool
    let delivery: StudioDeliveryStatus

    // Reading file metadata and encoding an edit must never run on the UI thread.
    @concurrent static func read(key: Key, project: NLEProject, sequence: NLESequence,
                                 report: StudioCheck.Report?, queue: NLEExportQueue) async -> Self? {
        guard !Task.isCancelled, let revision = try? NLEExportQueue.editID(project, sequence) else { return nil }
        var same = true
        if let report, report.revision == revision {
            let paths = Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, $0.url) })
            same = report.stamps.allSatisfy { id, stamp in
                guard !Task.isCancelled, let url = paths[id] else { return false }
                return NLEImport.identity(url) == stamp
            }
        }
        guard !Task.isCancelled else { return nil }
        let status = await queue.studioStatus(projectID: key.project, sequenceID: key.sequence, revision: revision)
        return Self(key: key, revision: revision, originalsUnchanged: same, delivery: status)
    }
}

extension SequenceEditor {
    var progressKey: StudioProgress.Key {
        .init(project: project.id, sequence: sequence.id, generation: generation, checking: checkingMedia,
              checkedAt: studioPage.lastCheck?.date, reportKey: outputChoice.result?.key)
    }

    var currentProgress: StudioProgress? {
        guard let studioProgress, studioProgress.key == progressKey else { return nil }
        return studioProgress
    }

    func refreshStudioProgress(queue: NLEExportQueue = .shared) async {
        let key = progressKey
        guard !closed, !key.checking, indexed.duration > 0 else { return }
        let next = await StudioProgress.read(key: key, project: project, sequence: sequence,
                                             report: outputChoice.result, queue: queue)
        guard !closed, !Task.isCancelled, progressKey == key else { return }
        if studioProgress != next { studioProgress = next }
    }

    var currentCheck: StudioEvidence.Check {
        guard let progress = currentProgress else { return .unchecked }
        guard let report = outputChoice.result, outputChoice.sequence == sequence.id else {
            return studioPage.lastCheck == nil ? .unchecked : .changed
        }
        guard report.key == studioCheckInput.key, report.revision == progress.revision,
              progress.originalsUnchanged, offline.isDisjoint(with: report.stamps.keys) else { return .changed }
        if report.findings.contains(where: \.blocking) { return .blocked }
        if report.findings.contains(where: { !outputChoice.accepted.contains($0.id) }) { return .review }
        return .ready
    }

    var currentDelivery: StudioDeliveryStatus { currentProgress?.delivery ?? .none }

    var pictureSources: Set<UUID> {
        Set(sequence.tracks.lazy.filter { $0.kind == .video && $0.hidden != true }.flatMap(\.clips).map(\.sourceID))
    }

    var canCompareFormats: Bool { canReviewExport && !pictureSources.isEmpty }

    func compareFormats() {
        guard canCompareFormats, !exportOptions, !previewFormats else { return }
        player.pause()
        viewer.pause()
        guard allowExportWithDrafts() else { return }
        previewFormats = true
    }

    var verticalInterval: Range<Int64>? {
        guard outputChoice.sequence == sequence.id, outputChoice.marked else { return nil }
        let span = studioCheckInput.span
        return span.isEmpty ? nil : span
    }
}

struct StudioProgressMonitor: ViewModifier {
    @ObservedObject var model: SequenceEditor
    @State private var update = 0

    private struct Request: Equatable {
        var key: StudioProgress.Key
        var update: Int
    }
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .studioDeliveryChanged)) { _ in update &+= 1 }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in update &+= 1 }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in update &+= 1 }
            .task(id: Request(key: model.progressKey, update: update)) {
                // Debounce drag edits. A changed key already suppresses the old badge.
                guard !model.checkingMedia, model.indexed.duration > 0 else { return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                await model.refreshStudioProgress()
            }
    }
}
