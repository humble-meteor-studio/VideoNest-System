// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Observation

enum DuplicateText {
    // The English count labels in Clean Up all use regular plurals.
    static func count(_ n: Int, _ singular: String) -> String {
        "\(n) \(singular)" + (n == 1 ? "" : "s")
    }
}

/// An optional local checkpoint. Never persist an executable move plan, an
/// in-progress operation, or undo receipts. Validate paths again on resume.
private struct DuplicateCheckpoint: Codable, Sendable {
    let scan: DuplicateScan
    let scope: String
    let choices: [Int: DuplicateDecision]
    let protected: [String]
    let index: Int
    let selected: URL?
    let partner: URL?
    // Older v1 checkpoints have no recheck markers.
    let recheck: Set<Int>?
}

private actor DuplicateStore {
    let path: URL
    private var revision = 0
    init(_ directory: URL) { path = directory.appendingPathComponent("DuplicateReview-v1.plist") }

    func read() throws -> DuplicateCheckpoint? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try PropertyListDecoder().decode(DuplicateCheckpoint.self, from: Data(contentsOf: path))
    }

    func write(_ value: DuplicateCheckpoint?, revision next: Int) throws {
        guard next > revision else { return }
        revision = next
        let fm = FileManager.default
        if let value {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(value).write(to: path, options: .atomic)
        } else if fm.fileExists(atPath: path.path) {
            try fm.removeItem(at: path)
        }
    }
}

@Observable @MainActor
final class DuplicateReview {
    enum Page { case setup, groups, confirm, report }
    private(set) var scan: DuplicateScan?
    private(set) var groups: [DuplicateGroup] = []
    private(set) var scope = ""
    private(set) var decisions = DuplicateDecisions()
    private(set) var choices = [Int: DuplicateDecision]()
    private(set) var recheck = Set<Int>()
    private(set) var index = 0
    private(set) var selected: URL?
    private(set) var partner: URL?
    private(set) var remembered = false
    private(set) var work: String?
    private(set) var receipt: UUID?
    private(set) var restored = Set<URL>()
    private(set) var report = [DuplicateCleanup.Result]()
    private(set) var moving = false
    private(set) var hasCheckpoint: Bool
    var returning = false
    var page = Page.setup
    var notice: String?
    var saveError: String?
    var shortcut: ((NSEvent) -> Bool)?
    private struct Removal {
        let receipt: UUID
        let url: URL
        let partner: URL?
        let previous: [Int: DuplicateGroup]
    }
    private struct Undo {
        var removal: Removal? = nil
        let index: Int
        let choices: [Int: DuplicateDecision]
        let recheck: Set<Int>
    }
    private var history = [Undo]()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private let store: DuplicateStore

    init(directory: URL = ReviewStore.storageDirectory) {
        store = DuplicateStore(directory)
        hasCheckpoint = FileManager.default.fileExists(atPath: directory.appendingPathComponent("DuplicateReview-v1.plist").path)
    }

    var exactCount: Int { scan?.verified.count ?? 0 }
    var exact: Bool { index < exactCount }
    var group: DuplicateGroup? { groups.indices.contains(index) ? groups[index] : nil }
    var needsRescan: Bool { group.map { decisions.needsRescan($0) } ?? false }
    static let rescanMessage = "A file changed or is unavailable. Scan again before moving files in this group."
    var choice: DuplicateDecision { choices[index] ?? .init() }
    var reviewed: Int { choices.values.count { $0.state == .reviewed } }
    var canUndo: Bool { !history.isEmpty }
    var pendingTrashUndo: UUID? { history.last?.removal?.receipt }
    var available: Bool { scan != nil || hasCheckpoint }
    var plan: [DuplicateCleanup.Item] { decisions.plan(groups, exactCount: exactCount, choices: choices) }

    var comparison: [DuplicateFile] {
        guard let files = group?.files, let first = files.first else { return [] }
        // Keep A stable for both match types. Only a sole survivor has no B.
        guard files.count > 1 else { return [first] }
        let second = files.dropFirst().first { $0.url == partner } ?? files[1]
        return [first, second]
    }

    func start(scope newScope: DuplicateScope, recursive: Bool, visual: Bool, deep: Bool = false, reviews: ReviewStore) {
        guard work == nil, !moving else { return }
        let label = newScope.root?.path ?? "Selected files"
        work = "Starting scan…"
        notice = nil
        worker = Task {
            defer { work = nil; worker = nil }
            do {
                let found = try await newScope.scan(includeSubfolders: recursive, visual: visual, deep: deep) { [weak self] value in
                    await MainActor.run { if !Task.isCancelled { self?.work = value } }
                }
                let description = label + (recursive && newScope.root != nil ? " · Including subfolders" : "")
                try await install(found, title: description, reviews: reviews)
            } catch {
                notice = Task.isCancelled ? "Scan canceled." : "Could not read the search folder. Check access and try again."
            }
        }
    }

    func resume(reviews: ReviewStore) {
        guard work == nil, !moving, hasCheckpoint else { return }
        work = "Checking saved results…"
        worker = Task {
            defer { work = nil; worker = nil }
            do {
                guard let saved = try await store.read() else { hasCheckpoint = false; return }
                try await install(saved.scan, title: saved.scope, reviews: reviews, saved: saved)
            } catch {
                notice = Task.isCancelled ? "Resume canceled." : "This session cannot be read. Clear it or start a new scan."
            }
        }
    }

    func cancel() { worker?.cancel() }

    private func install(_ result: DuplicateScan, title: String, reviews: ReviewStore,
                         saved: DuplicateCheckpoint? = nil) async throws {
        let list = result.verified + result.suggestions
        guard list.allSatisfy({ !$0.files.isEmpty && $0.files.allSatisfy { $0.url.isFileURL } }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        work = "Checking ratings, paths and subtitles…"
        let facts = try await DuplicateFact.read(list)
        try Task.checkCancellation()
        groups = list
        decisions.facts = facts
        decisions.exactMembers = Set(result.verified.flatMap { $0.files.map(\.url) })
        if let saved { decisions.protected = saved.protected }
        scan = result
        scope = title
        history.removeAll()
        receipt = nil
        restored.removeAll()
        report.removeAll()
        choices = saved?.choices.filter { list.indices.contains($0.key) } ?? [:]
        recheck = (saved?.recheck ?? []).filter {
            list.indices.contains($0) && list[$0].files.count > 1 && (choices[$0]?.state ?? .pending) == .pending
        }
        for i in list.indices where list[i].files.count == 1 {
            choices[i] = .init(state: .reviewed, keep: [list[i].files[0].url])
        }
        if saved == nil && hasCheckpoint && !remembered { checkpoint(force: true) }
        remembered = saved != nil || remembered
        page = .groups
        refreshRatings(reviews)
        let stale = facts.values.count { !$0.current }
        if stale > 0 {
            notice = (stale == 1 ? "1 file changed or is unavailable." : "\(stale) files changed or are unavailable.")
                + " Scan again for current results."
        }
        returning = false
        show(saved?.index ?? 0)
        if let partner = saved?.partner { select(partner) }
        if let selected = saved?.selected { select(selected) }
        checkpoint()
    }

    func refreshRatings(_ reviews: ReviewStore) {
        let paths = Array(decisions.facts.keys)
        for url in paths {
            guard let identity = decisions.facts[url]?.identity else { continue }
            decisions.facts[url]?.rating = reviews.duplicateRating(identity)
        }
        invalidateUnsafeChoices()
    }

    // Keep is a safety constraint even on a pending decision. A new
    // representative must never inherit the old one's marks or approval.
    private func resetForRecheck(_ i: Int) {
        guard let previous = choices[i] else { return }
        let kept = Set(groups[i].files.compactMap { file in
            previous.keep.contains(file.url) && decisions.facts[file.url]?.current == true ? file.url : nil
        })
        choices[i] = kept.isEmpty ? nil : DuplicateDecision(keep: kept)
        if page != .report && groups[i].files.count > 1 { recheck.insert(i) }
    }

    private func invalidateUnsafeChoices() {
        var reset = false
        for (i, decision) in choices where !decision.remove.isEmpty {
            let files = groups[i].files
            if decisions.needsRescan(groups[i]) ||
                files.contains(where: { decision.remove.contains($0.url) && decisions.lock($0, exact: i < exactCount) != nil }) {
                resetForRecheck(i)
                reset = true
            }
        }
        if reset { history.removeAll { $0.removal == nil } }
    }

    func nextRecheck() {
        guard page == .groups, !moving, work == nil, !recheck.isEmpty else { return }
        if let next = recheck.filter({ $0 > index }).min() ?? recheck.min() { show(next) }
    }

    func show(_ number: Int) {
        index = groups.indices.contains(number) ? number : 0
        selected = group?.files.first?.url
        partner = group?.files.dropFirst().first?.url
        checkpoint()
    }

    func select(_ url: URL) {
        guard group?.files.contains(where: { $0.url == url }) == true else { return }
        selected = url
        if url != group?.files.first?.url { partner = url }
        checkpoint()
    }

    func nextPending() {
        guard !groups.isEmpty else { return }
        for step in 1...groups.count {
            let next = (index + step) % groups.count
            if (choices[next]?.state ?? .pending) == .pending { show(next); return }
        }
        notice = "No unreviewed groups left. Check skipped groups or review your cleanup."
    }

    func protect(_ folder: URL?) {
        if let folder {
            let path = DuplicateFact.canonical(folder)
            guard !decisions.protected.contains(path) else { return }
            decisions.protected.append(path)
        } else { decisions.protected.removeAll() }
        history.removeAll { $0.removal == nil }
        invalidateUnsafeChoices()
        checkpoint()
    }

    private func record(_ removal: Removal? = nil) {
        history.append(Undo(removal: removal, index: index, choices: choices, recheck: recheck))
        if history.count > 32 { history.removeFirst() }
        notice = nil
    }

    func undo(_ playback: Playback? = nil) {
        guard work == nil, !moving, playback?.fileOperation != true, let saved = history.last else { return }
        if let removal = saved.removal {
            guard let playback, removal.receipt == playback.duplicateUndoID else {
                notice = "Undo the more recent file move in the player first."
                return
            }
            playback.undoTrash()
            return
        }
        history.removeLast()
        choices = saved.choices
        recheck = saved.recheck
        invalidateUnsafeChoices()
        show(saved.index)
        notice = "Last decision undone."
    }

    func choose(_ url: URL, keep: Bool) {
        guard let file = group?.files.first(where: { $0.url == url }) else { return }
        var decision = choice
        if !keep, !decision.remove.contains(url), let reason = removalLock(file) { notice = reason; return }
        record()
        let clear = keep ? decision.keep.contains(url) : decision.remove.contains(url)
        decision.keep.remove(url)
        decision.remove.remove(url)
        if !clear {
            if keep { decision.keep.insert(url) } else { decision.remove.insert(url) }
        }
        decision.state = .pending
        decision.reason = nil
        choices[index] = decision
        select(url)
    }

    func keepAll(advance: Bool) {
        guard let group else { return }
        set(.init(state: .reviewed, keep: Set(group.files.map(\.url))), advance: advance)
    }

    func keepThis(advance: Bool) {
        guard exact, let selected, let files = group?.files else { return }
        guard !needsRescan else { notice = Self.rescanMessage; return }
        guard var decision = decisions.suggestion(.redundant, files: files, preferred: choice.keep.union([selected])) else {
            notice = "No other eligible copies. Check protected files, subtitles and links."
            return
        }
        decision.reason = "Keep this copy and protected files"
        set(decision, advance: advance)
    }

    func skip(advance: Bool) { set(.init(state: .skipped), advance: advance) }

    func confirm(advance: Bool) {
        guard let files = group?.files else { return }
        guard !needsRescan else { notice = Self.rescanMessage; return }
        var decision = choice
        guard !decision.keep.isEmpty else { notice = "Choose at least one video to keep, or skip this group."; return }
        if !decision.remove.isEmpty, !files.contains(where: { decision.keep.contains($0.url) && decisions.eligibleKeeper($0) }) {
            notice = "Choose a separate, available file to keep."; return
        }
        // Unmarked files stay in place. Never infer removal from a Keep.
        decision.state = .reviewed
        set(decision, advance: advance)
    }

    private func set(_ decision: DuplicateDecision, advance: Bool) {
        record()
        choices[index] = decision
        recheck.remove(index)
        if advance { nextPending() }
        checkpoint()
    }

    func apply(_ rule: DuplicateRule, folder: URL? = nil) {
        let directory = folder.map(DuplicateFact.canonical)
        record()
        var affected = 0
        for i in 0..<exactCount where choices[i] == nil && !recheck.contains(i) {
            if let suggestion = decisions.suggestion(rule, files: groups[i].files, folder: directory) {
                choices[i] = suggestion
                affected += 1
            }
        }
        if affected == 0 { history.removeLast() }
        notice = "\(DuplicateText.count(affected, "untouched exact group")) marked. Review the selection before moving files."
        checkpoint()
    }

    func reviewPlan(_ reviews: ReviewStore) {
        let before = recheck
        refreshRatings(reviews)
        if let reset = recheck.subtracting(before).min() {
            show(reset)
            notice = needsRescan ? Self.rescanMessage : "File protection changed. Review this group before continuing."
            return
        }
        guard !plan.isEmpty else { notice = "No confirmed moves. Check your Keep choices and protected files."; return }
        page = .confirm
    }

    func move(_ playback: Playback, archive: String?) {
        guard page == .confirm, !moving, !playback.fileOperation else { return }
        let items = plan
        guard !items.isEmpty else { return }
        moving = true
        work = "Checking files…"
        playback.cleanDuplicates(items, archiveFolder: archive, progress: { [weak self] in self?.work = $0 }) { [weak self] results in
            guard let self else { return }
            self.moving = false
            self.work = nil
            self.restored.removeAll()
            self.report = results
            self.receipt = results.contains(where: \.canUndo) ? playback.duplicateUndoID : nil
            self.page = .report
            let moved = Set(results.filter(\.moved).map(\.url))
            for url in moved { self.decisions.facts[url] = nil }
            self.history.removeAll()
            self.invalidateUnsafeChoices()
            self.checkpoint()
        }
    }

    func didRestore(_ moves: [MediaMove], batch: UUID) {
        if let position = history.lastIndex(where: { $0.removal?.receipt == batch }) {
            if let move = moves.first {
                restoreComparison(move, position: position)
            } else {
                notice = "Could not restore the video. Check its original location, then retry Undo."
            }
            return
        }
        guard receipt == batch else { return }
        restored.formUnion(moves.map(\.source))
        notice = "Restored \(restored.count) of \(DuplicateText.count(report.count(where: \.canUndo), "video")). Scan again for current results."
    }

    var excludedMarks: Int {
        let marked = Set(choices.values.filter { $0.state == .reviewed }.flatMap(\.remove))
        return marked.subtracting(plan.map(\.file.url)).count
    }

    func canUndoCleanup(_ playback: Playback) -> Bool {
        receipt != nil && receipt == playback.duplicateUndoID
    }

    func clear() {
        guard !moving, work == nil else { return }
        remembered = false
        hasCheckpoint = false
        returning = false
        choices = [:]
        recheck.removeAll()
        groups = []
        scan = nil
        index = 0
        scope = ""
        decisions = .init()
        history.removeAll()
        receipt = nil
        restored.removeAll()
        report = []
        selected = nil
        partner = nil
        page = .setup
        notice = nil
        checkpoint(force: true)
    }

    func remember(_ enabled: Bool) {
        remembered = enabled
        checkpoint(force: true)
    }

    private func checkpoint(force: Bool = false) {
        guard remembered || force else { return }
        revision += 1
        let next = revision
        writer?.cancel()
        let snapshot = remembered ? scan.map {
            DuplicateCheckpoint(scan: $0, scope: scope, choices: choices, protected: decisions.protected,
                                index: index, selected: selected, partner: partner, recheck: recheck)
        } : nil
        let store = self.store
        writer = Task { [weak self] in
            if !force { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            do {
                try await store.write(snapshot, revision: next)
                if self?.revision == next {
                    self?.hasCheckpoint = snapshot != nil
                    self?.saveError = nil
                }
            } catch { self?.saveError = "Could not save or clear the local session. Check folder permissions." }
        }
    }

    func shutdown() async {
        cancel()
        await worker?.value
        if remembered { checkpoint(force: true) }
        await writer?.value
    }
}

extension DuplicateReview {
    /// Quick Picks stages a batch. A deliberate Remove uses only this one
    /// row and a separate surviving file, never the existing cleanup plan.
    func removalLock(_ file: DuplicateFile) -> String? {
        guard let group, group.files.count > 1 else { return "Last remaining copy" }
        if let reason = decisions.lock(file, exact: exact) { return reason }
        if needsRescan { return "Scan again before moving files" }
        if choice.keep.contains(file.url) { return "Uncheck Keep before removing" }
        if choices.values.contains(where: { $0.keep.contains(file.url) }) {
            return "Kept in another group"
        }
        return nil
    }

    func remove(_ url: URL, playback: Playback) {
        guard page == .groups, !moving, work == nil, !playback.fileOperation,
              let group, let file = group.files.first(where: { $0.url == url }) else { return }
        if let reason = removalLock(file) { notice = reason; return }
        let candidates = group.files.filter { $0.url != url && decisions.eligibleKeeper($0) }
        guard let keeper = candidates.first(where: { choice.keep.contains($0.url) })
                ?? candidates.first(where: { !choice.remove.contains($0.url) }) ?? candidates.first else {
            notice = "No separate available copy to keep. Scan again."
            return
        }
        let current = index
        let previousPartner = partner
        notice = nil
        moving = true
        work = "Checking the remaining copy…"
        playback.cleanDuplicates([(file, keeper, exact)], archiveFolder: nil,
                                 progress: { [weak self] in self?.work = $0 }) { [weak self] results in
            guard let self else { return }
            self.moving = false
            self.work = nil
            guard let result = results.first, result.moved, result.canUndo,
                  let receipt = playback.duplicateUndoID else {
                self.notice = results.first?.message ?? "Could not move this video to Trash."
                if results.first?.moved == true {
                    self.decisions.facts[url] = nil
                    self.invalidateUnsafeChoices()
                    self.checkpoint()
                }
                return
            }
            self.finishRemoval(at: current, url: url, keeper: keeper, partner: previousPartner, receipt: receipt)
        }
    }

    private func replaceGroup(_ group: DuplicateGroup, at i: Int) {
        groups[i] = group
        let count = exactCount
        if i < count { scan?.verified[i] = group }
        else { scan?.suggestions[i - count] = group }
    }

    private func finishRemoval(at current: Int, url: URL, keeper: DuplicateFile, partner: URL?, receipt: UUID) {
        var previous = [current: groups[current]]
        if current < exactCount {
            // The visual scan uses only one representative per exact group.
            for i in exactCount..<groups.count where groups[i].files.contains(where: { $0.url == url }) {
                previous[i] = groups[i]
            }
        }
        record(Removal(receipt: receipt, url: url, partner: partner, previous: previous))
        for (i, old) in previous where i != current {
            var updated = DuplicateGroup(files: old.files.map { $0.url == url ? keeper : $0 },
                                         evidence: old.evidence, relativeOffsets: old.relativeOffsets)
            updated.evidence[keeper.url] = updated.evidence.removeValue(forKey: url)
            if let offset = updated.relativeOffsets?.removeValue(forKey: url) {
                updated.relativeOffsets?[keeper.url] = offset
            }
            replaceGroup(updated, at: i)
            resetForRecheck(i)
        }
        let old = groups[current]
        let remaining = old.files.filter { $0.url != url }
        var updated = DuplicateGroup(files: remaining, evidence: old.evidence, relativeOffsets: old.relativeOffsets)
        updated.evidence[url] = nil
        updated.relativeOffsets?[url] = nil
        if current >= exactCount, old.files.first?.url == url {
            let offsets = old.offsets
            let origin = offsets[remaining[0].url] ?? 0
            updated.evidence = [:]
            updated.relativeOffsets = offsets.filter { $0.key != url }.mapValues { $0 - origin }
        }
        replaceGroup(updated, at: current)
        if current < exactCount { decisions.exactMembers.remove(url) }
        var decision = choices[current] ?? DuplicateDecision()
        decision.remove.remove(url)
        decision.reason = nil
        decision.state = remaining.count == 1 ? .reviewed : .pending
        if remaining.count == 1 {
            decision.keep = [keeper.url]
            recheck.remove(current)
        }
        choices[current] = decision
        show(current)
        if remaining.count == 1 {
            nextPending()
        } else {
            let removedIndex = old.files.firstIndex(where: { $0.url == url }) ?? 0
            let next = min(max(current < exactCount ? 0 : 1, removedIndex), remaining.count - 1)
            select(remaining[next].url)
        }
        let done = !choices.isEmpty && !groups.indices.contains { (choices[$0]?.state ?? .pending) == .pending }
        notice = "Moved \(url.lastPathComponent) to Trash. " + (done ? "No unreviewed groups left. " : "") + "Undo with ⌘Z."
        checkpoint()
    }

    private func restoreComparison(_ move: MediaMove, position: Int) {
        let saved = history[position]
        guard let removal = saved.removal, removal.url == move.source else { return }
        history.removeSubrange(position...)
        // A rename updates ctime. Only refresh the restored row. Other paths
        // must retain their scan stamps, including previous successful undos.
        let restoredFile = removal.previous[saved.index]?.files.first { $0.url == move.source }?.afterRestore()
        if restoredFile == nil { decisions.facts[move.source] = nil }
        for (i, old) in removal.previous {
            let live = Dictionary(groups[i].files.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            let files = old.files.map { file in
                file.url == move.source ? (restoredFile ?? file) : (live[file.url] ?? file)
            }
            replaceGroup(DuplicateGroup(files: files, evidence: old.evidence, relativeOffsets: old.relativeOffsets), at: i)
        }
        if saved.index < exactCount { decisions.exactMembers.insert(move.source) }
        choices = saved.choices
        recheck = saved.recheck
        invalidateUnsafeChoices()
        page = .groups
        show(saved.index)
        if let partner = removal.partner { select(partner) }
        select(move.source)
        notice = restoredFile == nil ? "The restored file changed. Scan again." : "Restored \(move.source.lastPathComponent)."
        checkpoint()
    }
}
