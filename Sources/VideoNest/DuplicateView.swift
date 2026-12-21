// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

extension Playback {
    var canFindDuplicates: Bool {
        !fileOperation && !browser.loading && filterProgress == nil &&
            (browser.root != nil || visibleVideoCount > 1 || duplicates.available)
    }

    var duplicateScope: DuplicateScope {
        if let folder = homeDuplicateFolder {
            return DuplicateScope(root: folder.root, visible: folder.media?.files ?? [], options: folder.options)
        }
        var options = browser.preview?.options ?? FolderOptions.current
        if browser.preview == nil { options.recursive = reviewRecursive }
        return DuplicateScope(root: browser.root,
                              visible: browser.preview == nil ? visibleFiles : browser.matches.files,
                              options: options)
    }

    func openDuplicate(_ url: URL) {
        if homePresented { open([url]); return }
        if browser.preview != nil && browser.matches.files.contains(url) {
            chooseSidebarFile(url)
        } else if browser.preview == nil && visibleFiles.contains(url) {
            select(url)
        } else {
            // A recursive scan may have found a match outside the loaded queue.
            open([url])
        }
    }
}

struct DuplicateView: View {
    @ObservedObject var playback: Playback
    @State private var comparison = DuplicateComparisonPlayer()
    @State private var includeSimilar = false
    @State private var deepVisual = false
    @State private var includeSubfolders: Bool
    @State private var expanded = false
    @State private var prompt: Prompt?
    @State private var inspected: DuplicateFile?
    @AppStorage("duplicateAdvance") private var advance = true
    private var review: DuplicateReview { playback.duplicates }
    private var currentScope: DuplicateScope { playback.duplicateScope }

    enum Prompt: String, Identifiable {
        case clear = "Clear duplicate review?"
        case trash = "Move the selected videos to Trash?"
        case archive = "Move the selected videos to the archive?"
        case scan = "Replace the previous results?"
        var id: String { rawValue }
    }

    init(playback: Playback) {
        self.playback = playback
        _includeSubfolders = State(initialValue: playback.duplicateScope.recursiveList)
    }

    var body: some View {
        VStack(spacing: 10) {
            if !expanded {
                header
                if let error = review.saveError { Text(error).foregroundStyle(.orange) }
                if let note = review.notice {
                    HStack {
                        Text(note).lineLimit(2).help(note)
                        Spacer()
                        Button { review.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss message")
                    }.font(.callout).padding(8).background(.quaternary, in: .rect(cornerRadius: 9))
                }
            }
            if let message = review.work {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(message).lineLimit(3).truncationMode(.middle)
                    Button("Cancel") { cancelWork() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch review.page {
                case .setup: setup
                case .groups:
                    if review.groups.isEmpty { empty } else { workspace.disabled(playback.fileOperation) }
                case .confirm: cleanup
                case .report: report
                }
            }
        }
        .padding(expanded ? 8 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .onAppear {
            VideoDisplays.shared.comparison = comparison
            review.returning = false
            review.refreshRatings(playback.reviews)
            review.shortcut = handle
        }
        .onDisappear {
            VideoDisplays.shared.comparison = nil
            review.shortcut = nil
            comparison.stop()
        }
        .onChange(of: review.index) {
            // Different groups can share the same reference file.
            comparison.show(nil)
        }
        .onChange(of: playback.phase, initial: true) {
            if playback.phase == .ready, !playback.isPaused { playback.togglePlaying() }
        }
        .onChange(of: playback.browser.root) {
            includeSubfolders = playback.duplicateScope.recursiveList
        }
        .sheet(item: $inspected) { file in
            FileInspector(playback: playback, duplicate: file).guideSection("health-check-the-format-first")
        }
        .guideOverlay(prompt == .scan || prompt == .clear ? "duplicates-scan-a-folder-for-duplicates" : "")
        .alert(item: $prompt) { request in
            let count = review.plan.count
            let text: String
            let title: String
            switch request {
            case .clear:
                text = "Remove these results, local checkpoint and duplicate decisions. Files and Review ratings are unchanged."
                title = "Clear Review"
            case .scan:
                text = "A successful scan will replace the previous results and decisions. No files will be moved."
                title = "Scan Again"
            case .archive, .trash:
                let location = request == .trash ? "the Trash" : "the “\(FolderOptions.current.archive)” folder next to each original"
                text = "Move \(DuplicateText.count(count, "selected video")) to \(location). Separate subtitles stay in place. Canceling during cleanup keeps completed moves."
                title = request == .trash ? "Move to Trash" : "Archive"
            }
            return Alert(title: Text(request.rawValue), message: Text(text),
                         primaryButton: .destructive(Text(title)) {
                             switch request {
                             case .clear:
                                 review.clear()
                                 Task { await DuplicateFingerprintCache.shared.clear() }
                             case .scan: scan()
                             case .archive: review.move(playback, archive: FolderOptions.current.archive)
                             case .trash: review.move(playback, archive: nil)
                             }
                         }, secondaryButton: .cancel())
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Label("Duplicate Review", systemImage: "square.on.square").font(.title2.bold())
            if review.page == .groups {
                Text("\(review.reviewed) of \(review.groups.count) reviewed").monospacedDigit().foregroundStyle(.secondary)
                if !review.groups.isEmpty {
                    ProgressView(value: Double(review.reviewed), total: Double(review.groups.count)).frame(maxWidth: 105)
                }
            }
            Spacer()
            if review.work == nil {
                if review.page == .groups {
                    Menu {
                        Toggle("Advance after group decisions", isOn: $advance).help("Move to Trash always advances when only one copy remains.")
                        Toggle("Resume after restart", isOn: Binding(get: { review.remembered }, set: review.remember))
                        Divider()
                        Button("New Scan…") { review.page = .setup }
                        Button("Clear Review…", role: .destructive) { prompt = .clear }
                    } label: { Label("Options", systemImage: "ellipsis.circle") }
                    .fixedSize().disabled(playback.fileOperation)
                }
                if review.page == .confirm {
                    Button("Back to Groups") { review.page = .groups }
                }
                Button("Done") { close() }.disabled(playback.fileOperation)
            }
        }
    }

    private var scopeDescription: String {
        if currentScope.root == nil { return "Only visible videos from the current selection." }
        if !includeSubfolders { return "Only visible videos at this folder level." }
        if currentScope.recursiveList { return "Visible videos in this folder and its subfolders. List filters apply." }
        return "All videos in this folder and its subfolders. List filters do not apply. " +
            (currentScope.options.showArchive ? "Archives included." : "Archive folders excluded.")
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            if review.available {
                HStack {
                    Label(review.scan == nil ? "Saved review on this Mac" : "Review in progress", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Button("Clear…") { prompt = .clear }
                    Button("Resume Review") {
                        if review.scan != nil { review.page = .groups } else { review.resume(reviews: playback.reviews) }
                    }.amberPrimary()
                }
                Divider()
            }
            Text("Find Duplicates").font(.title.bold())
            Label(currentScope.root?.path ?? "Current selection", systemImage: "folder")
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Toggle("Include Subfolders", isOn: $includeSubfolders).amberControl().disabled(currentScope.root == nil)
            Text(scopeDescription).font(.callout).foregroundStyle(.secondary)
            Toggle("Suggest similar videos", isOn: $includeSimilar).amberControl()
            if includeSimilar {
                Toggle("Deep Visual Scan", isOn: $deepVisual).amberControl()
                Text(deepVisual ? "Search all sampled groups using temporary disk space. Slower, especially on large folders." :
                    "Fast scan compares against the latest 4,096 sampled groups. Use Deep for large archives.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Exact copies are checked byte by byte. Optional visual matching compares samples and may miss clips. Audio is supporting evidence only.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("360° recordings are excluded. Scanning never moves files.").font(.callout)
                Spacer()
                Button("Scan") {
                    if review.available { prompt = .scan } else { scan() }
                }
                    .amberPrimary(emphasized: !review.available)
                    .disabled(currentScope.root == nil && playback.visibleVideoCount < 2)
            }
            Text("Mark (X) selects a video for later review. Move to Trash acts immediately.")
                .font(.callout)
            Text("Enable Resume after restart in Options to save results, paths and decisions locally.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(24).frame(maxWidth: 620)
        .background { RoundedRectangle(cornerRadius: 24).fill(.clear).glassEffect(.regular, in: .rect(cornerRadius: 24)) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scan() {
        review.start(scope: currentScope, recursive: includeSubfolders, visual: includeSimilar, deep: includeSimilar && deepVisual, reviews: playback.reviews)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.on.square").font(.largeTitle).foregroundStyle(.secondary)
            Text("No matches found").font(.title2.bold())
            scanInfo
            Button("New Scan…") { review.page = .setup }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanInfo: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(review.scope).lineLimit(1).truncationMode(.middle).help(review.scope)
            if let result = review.scan {
                Text("\(DuplicateText.count(result.videoCount, "video")) checked")
                if result.skippedFolders > 0 { Text(DuplicateText.count(result.skippedFolders, "unavailable folder")) }
                if result.skipped > 0 { Text("\(DuplicateText.count(result.skipped, "file")) skipped") }
                if let count = result.visualCandidates {
                    Text("\(count - result.unavailableSamples) of \(DuplicateText.count(count, "visual sample")) · \(result.deepVisual == true ? "Deep" : "Fast")")
                        .help(result.deepVisual == true ? "All sampled groups indexed. The best 24 candidates per orientation are checked." :
                            "Latest 4,096 sampled groups. Up to 48 hits per band and 12 candidates per orientation.")
                }
                if result.unavailableSamples > 0 { Text(DuplicateText.count(result.unavailableSamples, "inconclusive sample")) }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var workspace: some View {
        HStack(spacing: 12) {
            if !expanded { navigation }
            VStack(spacing: 9) {
                if !expanded { groupTitle }
                DuplicateComparisonView(player: comparison, files: review.comparison,
                                        offsets: review.group?.offsets ?? [:],
                                        selected: Binding(get: { review.selected }, set: { if let url = $0 { review.select(url) } }),
                                        health: playback.health, expanded: expanded,
                                        paneActions: DuplicatePaneActions(playback: playback, player: comparison,
                                            inspect: { inspected = $0 }, open: open, collapse: { expanded = false })
                ) { expanded.toggle() }
                    .frame(minHeight: 185, maxHeight: .infinity)
                if !expanded {
                    rows
                    decisions
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 10) {
            scanInfo
            if !review.recheck.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Decisions reset", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline).foregroundStyle(.orange)
                    Text("A copy changed or is now protected. Check the remaining files.")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button("Recheck \(DuplicateText.count(review.recheck.count, "group"))") {
                        review.nextRecheck()
                    }.help("Go to the next group with a reset decision.")
                }
            }
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(review.groups.indices, id: \.self) { i in
                            if i == 0 || i == review.exactCount {
                                Text(i < review.exactCount ? "Exact copies" : "Visual suggestions")
                                    .font(.headline).padding(.vertical, 4)
                            }
                            groupButton(i).id(i)
                        }
                    }
                }
                .onChange(of: review.index, initial: true) { reader.scrollTo(review.index, anchor: .center) }
            }
            Button("Next Unreviewed") { review.nextPending() }.frame(maxWidth: .infinity)
            Divider()
            rules
            Button("Review Cleanup (\(review.plan.count))") { review.reviewPlan(playback.reviews) }
                .amberPrimary(emphasized: !review.groups.isEmpty && review.group?.files.count == 1)
                .disabled(review.plan.isEmpty)
                .frame(maxWidth: .infinity)
        }
        .padding(12).frame(width: 218)
        .background { RoundedRectangle(cornerRadius: 18).fill(.clear).glassEffect(.regular, in: .rect(cornerRadius: 18)) }
    }

    private func groupButton(_ i: Int) -> some View {
        let group = review.groups[i]
        let state = review.choices[i]?.state ?? .pending
        let reset = review.recheck.contains(i)
        let amount = ByteCountFormatter.string(fromByteCount: group.possibleSavings, countStyle: .file)
        return Button { review.show(i) } label: {
            HStack {
                Image(systemName: reset ? "exclamationmark.triangle.fill" :
                        state == .reviewed ? "checkmark.circle.fill" : state == .skipped ? "forward.circle" : "circle")
                    .foregroundStyle(reset ? Color.orange : state == .reviewed ? Color.green : .secondary)
                    .accessibilityLabel(reset ? "Decision reset" : state.rawValue)
                if let file = group.files.first { DuplicateThumbnail(file: file) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.files.first?.url.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle)
                    Text(group.files.count == 1 ? "\(i + 1) · 1 kept" :
                        "\(i + 1) · \(group.files.count) files" + (i < review.exactCount ? " · ≤ \(amount)" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }.padding(7).background(review.index == i ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeControlFill) : .clear, in: .rect(cornerRadius: 10))
                .overlay { if review.index == i { RoundedRectangle(cornerRadius: 10).strokeBorder(EditSurfaceStyle.accent, lineWidth: 2) } }
                .accessibilityAddTraits(review.index == i ? .isSelected : [])
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var rules: some View {
        Menu {
            Section("Untouched exact groups only") {
                ForEach(DuplicateRule.allCases, id: \.rawValue) { rule in
                    Button(rule.rawValue) {
                        if rule == .folder {
                            if let folder = chooseFolder("Keep copies in this folder and its subfolders.") { review.apply(rule, folder: folder) }
                        } else { review.apply(rule) }
                    }
                }.disabled(review.exactCount == 0)
            }
            Divider()
            Button("Protect Folder…") {
                if let folder = chooseFolder("Never mark videos in this folder or its subfolders.") { review.protect(folder) }
            }
            if !review.decisions.protected.isEmpty {
                ForEach(review.decisions.protected, id: \.self) { path in Text(path) }
                Button("Clear Folder Protection") { review.protect(nil) }
            }
            Divider()
            Text("Quick Picks preserves Keep ratings, hard links and external subtitles.")
            Text("Unknown drives are grouped by volume.")
        } label: { Label("Quick Picks", systemImage: "wand.and.stars") }
    }

    private func chooseFolder(_ message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private var groupTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if review.group?.files.count == 1 {
                    Label("Review complete", systemImage: "checkmark.circle.fill").font(.headline)
                } else {
                    Label(review.exact ? "Identical files" : "Compare visually", systemImage: review.exact ? "equal.circle" : "eye")
                        .font(.headline)
                }
                Spacer()
                if let file = review.selected {
                    if playback.health.running {
                        ProgressView().controlSize(.small).help(playback.health.message)
                    } else {
                        Button { playback.health.checkCurrent(file) } label: { Image(systemName: "waveform.path.ecg") }
                            .accessibilityLabel("Check selected video").help("Check the selected video for damage")
                    }
                }
                Button("Open in Player") { open() }.disabled(review.selected == nil)
                if let receipt = review.pendingTrashUndo, playback.duplicateUndoID == receipt {
                    Button("Undo Move to Trash", systemImage: "arrow.uturn.backward") {
                        guard review.pendingTrashUndo == receipt else { return }
                        review.undo(playback)
                    }
                    .fixedSize().amberPrimary().help("Restore the last video moved to Trash (⌘Z).")
                } else {
                    Button { review.undo(playback) } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(!review.canUndo).help("Undo last action (⌘Z)").accessibilityLabel("Undo last action")
                }
            }
            if review.needsRescan && review.group?.files.count != 1 {
                HStack {
                    Label("File changed or unavailable. Scan again to move files.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).help(DuplicateReview.rescanMessage)
                    Spacer()
                    Button("Scan Again…") { review.page = .setup }
                        .fixedSize().help("Check the search location and options before replacing these results.")
                }
            } else if review.group?.files.count == 1 {
                Text("One video remains in this group.")
            } else if review.exact {
                Text(review.choice.reason ?? "Same file contents. Compare the locations and separate subtitles before choosing.")
            } else if let partner = review.partner, let evidence = review.group?.evidence[partner] {
                Text(evidence.summary).help(evidence.summary)
                DuplicateAdvice(player: comparison, health: playback.health)
            } else {
                Text("Visual suggestion only. Compare the picture, sound and subtitles.")
            }
        }.font(.callout).lineLimit(1)
    }

    private var rows: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(review.group?.files ?? []) { file in
                        DuplicateChoiceRow(file: file, review: review, playback: playback) {
                            comparison.presents(file.url, in: review.comparison)
                        }.id(file.url)
                    }
                }
            }
            .onChange(of: review.selected, initial: true) {
                if let url = review.selected { reader.scrollTo(url, anchor: .center) }
            }
        }.frame(minHeight: 116, idealHeight: 140, maxHeight: 205)
    }

    private var decisions: some View {
        HStack(spacing: 8) {
            Button { review.show(review.index - 1) } label: { Image(systemName: "chevron.up") }
                .disabled(review.index == 0).accessibilityLabel("Previous group")
            Text("\(review.index + 1) / \(review.groups.count)").monospacedDigit()
            Button { review.show(review.index + 1) } label: { Image(systemName: "chevron.down") }
                .disabled(review.index + 1 == review.groups.count).accessibilityLabel("Next group")
            Spacer()
            if review.group?.files.count != 1 {
                Button("Skip") { review.skip(advance: advance) }.help("Skip this group (S)")
                Button("Keep All") { review.keepAll(advance: advance) }
                if review.exact {
                    Button("Keep This Copy") { review.keepThis(advance: advance) }
                        .disabled(review.needsRescan)
                        .help(review.needsRescan ? DuplicateReview.rescanMessage : "Keep the selected copy and protected files. Mark other copies for cleanup.")
                }
                Button("Confirm Group") { review.confirm(advance: advance) }
                    .amberPrimary().disabled(review.needsRescan)
                    .help(review.needsRescan ? DuplicateReview.rescanMessage : "Confirm marks without moving files (Return)")
            }
        }.controlSize(.regular)
    }

    private var cleanup: some View {
        let items = review.plan
        let space = items.reduce(Int64(0)) { $0 + $1.file.allocated }
        let visual = items.count { !$0.exact }
        return VStack(alignment: .leading, spacing: 14) {
            Text("Review Cleanup").font(.title.bold())
            HStack(spacing: 20) {
                Text("\(review.scan?.videoCount ?? 0) checked")
                Text(DuplicateText.count(Set(items.map(\.keeper.url)).count, "protected keeper"))
                Text("\(DuplicateText.count(review.groups.count - review.reviewed, "group")) outstanding")
                Text("\(items.count) selected · \(visual) visual")
                Text("Up to \(ByteCountFormatter.string(fromByteCount: space, countStyle: .file))").bold()
            }.monospacedDigit()
            Text("Only the selected videos below will move. Separate subtitles stay in place. Archiving saves no space. Shared storage can reduce savings to zero.")
                .font(.callout).foregroundStyle(.secondary)
            if review.excludedMarks > 0 {
                Text("\(DuplicateText.count(review.excludedMarks, "additional mark")) excluded by Keep choices or file protection.")
                    .foregroundStyle(.secondary)
            }
            if visual > 0 {
                Label("Visual suggestions can contain different footage. Check each selection.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            List(items.indices, id: \.self) { i in
                let item = items[i]
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(item.file.url.path, systemImage: item.exact ? "minus.circle" : "eye")
                        Label(item.keeper.url.path, systemImage: "checkmark.circle").foregroundStyle(.green)
                        if let subs = review.decisions.facts[item.file.url]?.sidecars, !subs.isEmpty {
                            Text("Subtitles left in place · " + subs.joined(separator: ", ")).foregroundStyle(.orange)
                        }
                    }.textSelection(.enabled).font(.callout).padding(.vertical, 4)
                    Spacer()
                    Button("Review") {
                        if let i = review.groups.indices.first(where: { review.choices[$0]?.remove.contains(item.file.url) == true }) {
                            review.show(i)
                            review.select(item.file.url)
                            review.page = .groups
                        }
                    }
                }
            }
            HStack {
                Button("Cancel") { review.page = .groups }
                Spacer()
                Button("Archive…") { prompt = .archive }
                Button("Move to Trash…", role: .destructive) { prompt = .trash }
            }.disabled(items.isEmpty)
        }
    }

    private var report: some View {
        let results = review.report
        let skipped = results.count(where: \.skipped)
        let moved = results.count(where: \.moved)
        let remaining = results.count(where: \.notProcessed)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Cleanup results").font(.title.bold())
            Text("\(moved - review.restored.count) moved · \(review.restored.count) restored · \(skipped) skipped · \(results.count - skipped - moved - remaining) failed · \(remaining) not processed")
            List(results.indices, id: \.self) { i in
                let result = results[i]
                VStack(alignment: .leading, spacing: 4) {
                    Text(result.url.path).textSelection(.enabled)
                    Label(review.restored.contains(result.url) ? "Restored to original location." : result.message,
                          systemImage: result.canUndo ? "checkmark.circle" : "info.circle")
                        .foregroundStyle(result.canUndo ? Color.green : .orange)
                }.padding(.vertical, 3)
            }
            HStack {
                Text(playback.fileOperation ? "Restoring videos…" : "Scan again for current results.").foregroundStyle(.secondary)
                Spacer()
                if review.canUndoCleanup(playback) && results.contains(where: \.canUndo) {
                    Button("Undo Cleanup") { playback.undoTrash() }
                }
                Button("New Scan…") { review.page = .setup }
            }.disabled(playback.fileOperation)
        }
    }

    private func cancelWork() {
        if review.moving { playback.cancelDuplicateCleanup() } else { review.cancel() }
    }

    private func open() {
        guard let file = review.group?.files.first(where: { $0.url == review.selected }) else { return }
        guard file.unchanged else { review.notice = "File changed. Scan again."; return }
        review.returning = true
        close()
        playback.openDuplicate(file.url)
    }

    private func close() {
        comparison.stop()
        playback.showsDuplicates = false
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard prompt == nil, inspected == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, event.charactersIgnoringModifiers == "z" {
            if !event.isARepeat, review.work == nil, !playback.fileOperation {
                if review.page == .groups { review.undo(playback) }
                else if review.page == .report && review.canUndoCleanup(playback) { playback.undoTrash() }
            }
            return true
        }
        guard flags.isEmpty || flags == .shift else { return false }
        if playback.fileOperation && review.work == nil { return true }
        if event.keyCode == 53 {
            if event.isARepeat { return true }
            if review.work != nil { cancelWork() }
            else if playback.fileOperation { return true }
            else if expanded { expanded = false }
            else if review.page == .confirm { review.page = .groups }
            else { close() }
            return true
        }
        guard review.work == nil, review.page == .groups, !review.groups.isEmpty else { return false }
        if event.isARepeat && !(123...126).contains(event.keyCode) { return true }
        switch event.keyCode {
        case 49: comparison.togglePlayback()
        case 123, 124:
            let delta = event.keyCode == 123 ? -1 : 1
            if comparison.playing || flags == .shift { comparison.skip(Double(delta * PlayerPreferences.skipSeconds)) }
            else { comparison.step(delta) }
        case 125, 126:
            let value = review.index + (event.keyCode == 125 ? 1 : -1)
            if review.groups.indices.contains(value) { review.show(value) }
        case 48:
            if let files = review.group?.files {
                let current = files.firstIndex { $0.url == review.selected } ?? 0
                let next = (current + (flags == .shift ? files.count - 1 : 1)) % files.count
                review.select(files[next].url)
                if expanded || comparison.solo { comparison.show(files[next].url) }
            }
        case 36, 76: if review.group?.files.count != 1 { review.confirm(advance: advance) }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "x":
                if flags.isEmpty, let url = review.selected, review.group?.files.count != 1,
                   comparison.presents(url, in: review.comparison),
                   let file = review.comparison.first(where: { $0.url == url }) {
                    if !review.choice.remove.contains(url), let reason = review.removalLock(file) {
                        review.notice = reason
                    } else {
                        review.choose(url, keep: false)
                    }
                }
            case "k":
                if review.group?.files.count != 1, let url = review.selected { review.choose(url, keep: true) }
            case "s": if review.group?.files.count != 1 { review.skip(advance: advance) }
            default: return false
            }
        }
        return true
    }
}

private struct DuplicateChoiceRow: View {
    let file: DuplicateFile
    let review: DuplicateReview
    let playback: Playback
    let presented: () -> Bool
    private var selected: Bool { review.selected == file.url }
    private var locked: String? { review.removalLock(file) }
    private var detail: String {
        var parts = [ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file),
                     file.modified.formatted(date: .abbreviated, time: .shortened)]
        if let locked { parts.append(locked) }
        if let rating = review.decisions.facts[file.url]?.rating, rating != .unreviewed && rating != .keep {
            parts.append(rating.rawValue)
        }
        if let fact = review.decisions.facts[file.url], !fact.sidecars.isEmpty {
            parts.append(DuplicateText.count(fact.sidecars.count, "separate subtitle"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { review.select(file.url) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.url.lastPathComponent).fontWeight(.medium).truncationMode(.middle)
                    Text(file.url.deletingLastPathComponent().path).truncationMode(.head)
                        .font(.caption).foregroundStyle(.secondary)
                    Text(detail).font(.caption2).foregroundStyle(locked == nil ? Color.secondary : .orange)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help(file.url.path + "\n" + detail)
            if review.group?.files.count == 1 {
                Label("Kept", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Toggle("Keep", isOn: toggle(true)).tint(.green).foregroundStyle(.green).help("Keep this file (K)")
                Toggle(isOn: toggle(false)) {
                    Label("Mark", systemImage: review.choice.remove.contains(file.url) ? "checkmark.square.fill" : "square")
                }
                .tint(.orange).disabled(locked != nil && !review.choice.remove.contains(file.url))
                .accessibilityLabel("Mark for batch cleanup")
                .help("Mark for Review Cleanup without moving this file (X).")
                Button(role: .destructive) {
                    if NSApp.currentEvent?.type == .leftMouseUp, (NSApp.currentEvent?.clickCount ?? 0) > 1 { return }
                    guard presented() else {
                        review.select(file.url)
                        review.notice = "Check this file in the comparison before removing it."
                        return
                    }
                    review.remove(file.url, playback: playback)
                } label: {
                    Label("Move to Trash", systemImage: "trash").foregroundStyle(locked == nil ? Color.red : Color.secondary)
                }
                .fixedSize()
                .disabled(locked != nil)
                .help(locked ?? "Move this video to Trash immediately. Undo with ⌘Z.")
            }
        }
        .toggleStyle(.button).padding(.horizontal, 10).padding(.vertical, 5)
        .background(selected ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeControlFill) : .secondary.opacity(0.07), in: .rect(cornerRadius: 10))
        .overlay { if selected { RoundedRectangle(cornerRadius: 10).strokeBorder(EditSurfaceStyle.accent, lineWidth: 2) } }
    }

    private func toggle(_ keep: Bool) -> Binding<Bool> {
        Binding(get: { (keep ? review.choice.keep : review.choice.remove).contains(file.url) },
                set: { _ in review.choose(file.url, keep: keep) })
    }
}

private struct DuplicateThumbnail: View {
    let file: DuplicateFile
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 30).clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: file.url) {
            image = nil
            guard file.unchanged else { return }
            let thumbnail = await ThumbnailLoader.shared.image(for: file.url)
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

private struct DuplicateAdvice: View {
    @ObservedObject var player: DuplicateComparisonPlayer
    let health: HealthScan

    var body: some View {
        Text(advice).foregroundStyle(.secondary).help(advice)
    }

    private func status(_ side: DuplicateComparisonPlayer.Side) -> VideoHealthStatus {
        guard let finding = health.findings[side.url], finding.stamp == side.stamp else { return .unchecked }
        return finding.result.status
    }

    private var advice: String {
        guard player.sides.count == 2 else { return "Check both copies in the player before choosing." }
        let a = player.sides[0], b = player.sides[1]
        let issues: Set<VideoHealthStatus> = [.damaged, .partiallyRecoverable, .recoverable]
        if issues.contains(status(a)) || issues.contains(status(b)) {
            return "Damage detected. Check for missing scenes before choosing."
        }
        if abs(a.duration - b.duration) > 0.75 {
            return "Lengths differ. Check the beginning and end in the full player."
        }
        if a.info.audioTracks.count != b.info.audioTracks.count ||
            a.info.subtitleTracks.count != b.info.subtitleTracks.count {
            return "Track counts differ. Check languages, sound and subtitles."
        }
        if let av = a.info.videoTracks.first, let bv = b.info.videoTracks.first,
           let aw = av.width, let ah = av.height, let bw = bv.width, let bh = bv.height {
            let pixelsA = Double(aw) * Double(ah), pixelsB = Double(bw) * Double(bh)
            if pixelsA != pixelsB {
                return (pixelsA > pixelsB ? "A" : "B") + " has more pixels. Compare fine detail before choosing."
            }
        }
        return "Check detail, motion, sound and subtitles before choosing."
    }
}
