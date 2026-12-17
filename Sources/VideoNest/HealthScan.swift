// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Observation

enum HealthFilter: String, CaseIterable {
    case all = "All videos", issues = "Needs attention", repairable = "Can repair"
    case healthy = "Healthy", recovered = "Recoverable", partial = "Partially recoverable"
    case damaged = "Damaged", unsupported = "Unsupported", unchecked = "Unchecked"

    func matches(_ result: VideoHealthResult?) -> Bool {
        let status = result?.status ?? .unchecked
        switch self {
        case .all: return true
        case .issues: return [.damaged, .recoverable, .partiallyRecoverable].contains(status)
        case .repairable: return result?.repair != nil
        case .healthy: return status == .healthy
        case .recovered: return status == .recoverable
        case .partial: return status == .partiallyRecoverable
        case .damaged: return status == .damaged
        case .unsupported: return status == .unsupported
        case .unchecked: return status == .unchecked
        }
    }
}

@MainActor @Observable
final class HealthScan {
    struct Finding: Sendable {
        let stamp: CacheStamp?
        let result: VideoHealthResult
    }

    private(set) var files = [URL]()
    private(set) var findings = [URL: Finding]()
    private(set) var saved = [URL: URL]()
    private(set) var failures = [URL: String]()
    private(set) var current: URL?
    private(set) var fraction: Double = 0
    private(set) var message = "Choose a video, the current list or a folder to check."
    private(set) var running = false
    private(set) var cancelling = false
    private(set) var isRepairing = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var validating: Task<Void, Never>?

    func result(_ url: URL) -> VideoHealthResult? { findings[url]?.result }

    func clear() {
        guard !running else { return }
        clearForScan()
        message = "Choose a video, the current list or a folder to check."
    }

    func cancel() {
        guard running else { return }
        cancelling = true
        job?.cancel()
    }

    func stop() async {
        validating?.cancel()
        cancel()
        await job?.value
    }

    // Treat any change to a checked item as a new, unchecked file. Never
    // reuse an analysis for a repair solely because a pathname matches.
    func revalidate() {
        guard !running, !findings.isEmpty else { return }
        validating?.cancel()
        let known = findings
        validating = Task(priority: .utility) { [weak self] in
            let changed = await Self.changedFiles(known)
            guard !Task.isCancelled, let self else { return }
            for url in changed where self.findings[url]?.stamp == known[url]?.stamp {
                self.findings[url] = nil
                self.saved[url] = nil
                if self.failures[url] == nil { self.failures[url] = "File changed. Check it again." }
            }
        }
    }

    @concurrent private static func changedFiles(_ known: [URL: Finding]) async -> [URL] {
        var changed = [URL]()
        for (url, finding) in known {
            if Task.isCancelled { break }
            if CacheStamp(url) != finding.stamp { changed.append(url) }
        }
        return changed
    }

    func checkCurrent(_ url: URL) {
        guard !running, !MediaQueue.isCamera(url), !MediaQueue.isAudio(url) else { return }
        begin(repair: false, keepResults: true)
        files.removeAll { $0 == url }
        files.insert(url, at: 0)
        findings[url] = nil
        failures[url] = nil
        saved[url] = nil
        job = Task(priority: .utility) {
            await scan([url], skipped: 0)
            finish()
        }
    }

    func check(_ input: [URL]) {
        guard !running else { return }
        let videos = input.filter { !MediaQueue.isAudio($0) && !MediaQueue.isCamera($0) }
        guard !videos.isEmpty else { message = "No regular videos in this selection."; return }
        begin(repair: false)
        var seen = Set<URL>()
        files = videos.filter { seen.insert($0).inserted }
        job = Task(priority: .utility) {
            await scan(files, skipped: 0)
            finish()
        }
    }

    func checkFolder(_ folder: URL, recursive: Bool) {
        guard !running else { return }
        begin(repair: false)
        message = "Finding videos…"
        var options = FolderOptions.current
        options.recursive = recursive
        job = Task(priority: .utility) {
            do {
                let listing = try await Self.enumerate(folder, options)
                try Task.checkCancellation()
                files = listing.media?.files ?? []
                await scan(files, skipped: listing.skipped)
            } catch {
                message = Task.isCancelled ? "Folder check canceled." : "Could not read the folder. Check access and try again."
            }
            finish()
        }
    }

    @concurrent private static func enumerate(_ folder: URL, _ options: FolderOptions) async throws -> FolderListing {
        try FolderListing.read(folder, options: options, order: .name, audioOnly: false)
    }

    private func begin(repair: Bool, keepResults: Bool = false) {
        validating?.cancel()
        revision = UUID()
        running = true
        cancelling = false
        isRepairing = repair
        fraction = 0
        if !repair && !keepResults { clearForScan() }
    }

    private func clearForScan() {
        validating?.cancel()
        files = []
        findings = [:]
        saved = [:]
        failures = [:]
    }

    private func finish() {
        revision = UUID()
        current = nil
        job = nil
        running = false
        cancelling = false
        isRepairing = false
        revalidate()
    }

    private func progress(_ url: URL, _ position: Int, _ total: Int) -> @Sendable (Double) -> Void {
        current = url
        fraction = Double(position) / Double(total)
        let token = revision
        return { [weak self] value in
            Task { @MainActor in
                guard let self, self.revision == token, self.current == url, value.isFinite else { return }
                let next = (Double(position) + min(1, max(0, value))) / Double(total)
                if next > self.fraction { self.fraction = next }
            }
        }
    }

    private func scan(_ videos: [URL], skipped: Int) async {
        var completed = 0
        for (i, url) in videos.enumerated() {
            if Task.isCancelled { break }
            message = "Checking \(i + 1) of \(videos.count)"
            do {
                let finding = try await Self.inspect(url, progress: progress(url, i, videos.count))
                try Task.checkCancellation()
                findings[url] = finding
                completed += 1
            } catch is CancellationError { break }
            catch { failures[url] = error.localizedDescription }
        }
        let end = Task.isCancelled ? "Canceled." : "Check complete."
        message = videos.isEmpty ? "No regular videos found." : "\(end) \(completed) of \(videos.count) processed."
        if skipped > 0 { message += " \(skipped) folders unavailable." }
    }

    @concurrent private static func inspect(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Finding {
        let before = CacheStamp(url)
        let analysis = try await VideoHealth.check(url, progress: progress)
        guard before == CacheStamp(url) else { throw RepairExport.Failure.changed }
        return Finding(stamp: before, result: analysis)
    }

    func repair(_ selection: [URL], to folder: URL) {
        guard !running else { return }
        let selected = Set(selection)
        let inputs = files.filter { selected.contains($0) }.compactMap { result($0)?.repair }
        guard !inputs.isEmpty else { return }
        begin(repair: true)
        for input in inputs {
            saved[input.source] = nil
            failures[input.source] = nil
        }
        job = Task(priority: .utility) {
            var completed = 0, failed = 0
            for (i, input) in inputs.enumerated() {
                if Task.isCancelled { break }
                message = "Repairing \(i + 1) of \(inputs.count)"
                let url = input.source
                do {
                    let output = try await Self.save(input, folder, progress: progress(url, i, inputs.count))
                    saved[url] = output
                    completed += 1
                } catch is CancellationError { break }
                catch {
                    failed += 1
                    failures[url] = error.localizedDescription
                }
            }
            let prefix = Task.isCancelled ? "Canceled. " : ""
            message = "\(prefix)\(completed) of \(inputs.count) copies saved. \(failed) failed."
            finish()
        }
    }

    @concurrent private static func save(_ input: RepairSummary, _ folder: URL,
                                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let first = folder.appendingPathComponent(input.suggestedFilename)
        let stem = first.deletingPathExtension().lastPathComponent
        // Preserve existing copies, even when two subfolders use identical names.
        for n in 1...10_000 {
            try Task.checkCancellation()
            let output = n == 1 ? first : folder.appendingPathComponent("\(stem) \(n).\(input.fileExtension)")
            do {
                try await RepairExport.save(input, to: output, progress: progress)
                return output
            } catch RepairExport.Failure.exists { continue }
        }
        throw RepairExport.Failure.exists
    }
}
