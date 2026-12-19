// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers

extension Playback {
    var repairSummary: RepairSummary? {
        guard hasVideo, itemSource == .recovered, !fileOperation, openError == nil,
              let summary = engine.localMovie?.repairSummary, summary.source == activeFile else { return nil }
        return summary
    }
}

@MainActor
final class RepairUI: NSObject, NSOpenSavePanelDelegate {
    private(set) var isPresenting = false

    // Snapshot the original and its analysis before showing any sheet. A folder
    // refresh or an external Open command may change the playing item meanwhile.
    func present(_ summary: RepairSummary, in window: NSWindow) {
        guard !isPresenting, window.attachedSheet == nil else { return }
        isPresenting = true
        Task {
            defer { isPresenting = false }
            let analysis = NSAlert()
            analysis.messageText = "Save a repaired copy?"
            analysis.informativeText = summary.description
            let details = NSHostingView(rootView: RepairDetails(summary: summary))
            details.setFrameSize(details.fittingSize)
            analysis.accessoryView = details
            analysis.addButton(withTitle: "Save Repaired Copy…")
            analysis.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            guard await analysis.beginSheetModal(for: window) == .alertFirstButtonReturn else { return }

            let panel = NSSavePanel()
            panel.allowedContentTypes = [summary.fileExtension == "mov" ? .quickTimeMovie : .mpeg4Movie]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.directoryURL = summary.source.deletingLastPathComponent()
            panel.nameFieldStringValue = summary.suggestedFilename
            panel.message = "Choose a new name or folder. Existing files cannot be replaced."
            panel.delegate = self
            guard await panel.beginSheetModal(for: window) == .OK, let destination = panel.url else { return }
            await save(summary, to: destination, in: window)
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        // The panel may ask about replacing a file before invoking this delegate.
        // Reject it here too. RepairExport commits exclusively even if the name
        // becomes occupied after the save panel closes.
        var existing = stat()
        guard lstat(url.path, &existing) != 0 else { throw RepairExport.Failure.exists }
        guard errno == ENOENT else { throw RepairExport.Failure.cannotSave }
    }

    private func save(_ summary: RepairSummary, to destination: URL, in window: NSWindow) async {
        let progress = RepairProgress()
        let work = Task {
            try await RepairExport.save(summary, to: destination) { fraction in
                Task { @MainActor in
                    if fraction > progress.fraction { progress.fraction = fraction }
                }
            }
        }
        let view = RepairProgressView(filename: destination.lastPathComponent, progress: progress) {
            progress.cancelling = true
            work.cancel()
        }
        let sheet = NSPanel(contentViewController: NSHostingController(rootView: view))
        sheet.styleMask = [.titled]
        sheet.title = "Save Repaired Copy"
        window.beginSheet(sheet) { _ in }
        let result = await work.result
        window.endSheet(sheet)
        let alert = NSAlert()
        switch result {
        case .success:
            alert.messageText = "Repaired copy saved"
            alert.informativeText = "VideoNest verified “\(destination.lastPathComponent)”. The original is unchanged."
            alert.addButton(withTitle: "Done")
            alert.addButton(withTitle: "Show in Finder")
            if await alert.beginSheetModal(for: window) == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
        case .failure(let error):
            guard !work.isCancelled, !(error is CancellationError) else { return }
            alert.alertStyle = .warning
            alert.messageText = "Could not save the repaired copy"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            _ = await alert.beginSheetModal(for: window)
        }
    }
}

struct RepairDetails: View {
    let summary: RepairSummary

    private var percentage: String {
        let share = Double(summary.recoveredFrames) / Double(max(1, summary.originalFrames))
        // A single lost frame in a long recording must never be shown as 100%.
        return share.formatted(.percent.precision(.fractionLength(0...3)).rounded(rule: .down))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(summary.source.lastPathComponent, systemImage: "film")
                .foregroundStyle(EditSurfaceStyle.text).font(.headline).lineLimit(2).truncationMode(.middle)
                .help(summary.source.path)
            Divider()
            LabeledContent("Original duration", value: Duration.seconds(summary.duration).formatted(.time(pattern: .hourMinuteSecond)))
            LabeledContent("Recoverable frames", value: "\(summary.recoveredFrames.formatted()) of \(summary.originalFrames.formatted()) (\(percentage))")
            LabeledContent("Skipped frames", value: summary.skippedFrames.formatted())
            LabeledContent("Audio timing", value: summary.hasAudio ? (summary.audioTimingRepaired ? "Corrected" : "Unchanged") : "No audio track")
            LabeledContent("Re-encoding", value: "None · Original quality")
            Divider()
            Text("VideoNest verifies the copy and leaves the original unchanged. Missing footage and sound cannot be restored. Pauses or glitches may remain.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .frame(width: 350)
    }
}

@MainActor
private final class RepairProgress: ObservableObject {
    @Published var fraction = 0.0
    @Published var cancelling = false
}

private struct RepairProgressView: View {
    let filename: String
    @ObservedObject var progress: RepairProgress
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(filename).font(.headline).lineLimit(1).truncationMode(.middle)
            ProgressView(value: progress.fraction) {
                Text(progress.cancelling ? "Cancelling…" : progress.fraction < 0.3 ? "Copying media…" : "Verifying copy…")
            } currentValueLabel: {
                Text(progress.fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }
            .amberControl()
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(progress.cancelling)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 400)
    }
}
