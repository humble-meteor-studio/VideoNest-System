// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

enum ReviewKey: String, CaseIterable {
    case keep = "Keep", again = "Review Again", remove = "Remove Later", reset = "Unreviewed"
    case skip = "Skip", trash = "Move to Trash", undo = "Undo"
    var setting: String { "reviewKey." + rawValue }
    var title: String { self == .reset ? "Clear Rating" : rawValue }
    var key: String {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: setting) {
            return saved == ArchiveShortcut.current ? "" : saved
        }
        let candidate: String
        switch self {
        case .keep: candidate = "k"
        case .again: candidate = "r"
        case .skip: candidate = "s"
        case .remove: candidate = "x"
        case .reset: candidate = "u"
        default: return ""
        }
        // New defaults must not take over a shortcut already assigned in an older version.
        guard candidate != ArchiveShortcut.current,
              !Self.allCases.contains(where: { defaults.string(forKey: $0.setting) == candidate }) else { return "" }
        return candidate
    }

    var shortcutLabel: String {
        let assigned = key
        if !assigned.isEmpty { return ArchiveShortcut.label(for: assigned) }
        switch self {
        case .undo: return "⌘Z"
        case .trash: return "⌘Delete"
        default: return ""
        }
    }

    @MainActor func isEnabled(_ playback: Playback) -> Bool {
        switch self {
        case .skip: playback.canSkipReview
        case .undo: playback.canUndoTrash
        case .trash: playback.canTrash
        case .reset: playback.canRate && playback.activeFile.map { playback.reviews.status(for: $0) != .unreviewed } == true
        default: playback.canRate
        }
    }

    @MainActor func run(_ playback: Playback) {
        switch self {
        case .keep: playback.rate(.keep)
        case .again: playback.rate(.again)
        case .reset: playback.rate(.unreviewed)
        case .remove: playback.rate(.removeLater)
        case .skip: playback.skipReview()
        case .trash: playback.trashCurrent()
        case .undo: playback.undoTrash()
        }
    }
}

extension ReviewStatus {
    var symbol: String {
        switch self {
        case .unreviewed: "circle"
        case .keep: "checkmark.circle.fill"
        case .again: "arrow.clockwise.circle.fill"
        case .removeLater: "minus.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .unreviewed: .white.opacity(0.8)
        case .keep: Color(red: 0.39, green: 0.93, blue: 0.84)
        case .again: Color(red: 1.0, green: 0.67, blue: 0.26)
        case .removeLater: Color(red: 1, green: 0.58, blue: 0.55)
        }
    }
}

// Keep the folder and search controls available at any window height. In small
// windows the same actions open beside the sidebar instead of hiding the list.
struct SidebarReview: View {
    @ObservedObject var playback: Playback
    @Binding var presenting: Bool
    let compact: Bool
    let releaseFocus: () -> Void
    @State private var collapsed = false
    @State private var recursive = false

    private var active: Bool { playback.reviewing && playback.browser.preview == nil }

    var body: some View {
        VStack(spacing: 5) {
            if active {
                HStack(spacing: 6) {
                    Button {
                        releaseFocus()
                        if compact { presenting.toggle() } else { collapsed.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: compact || collapsed ? "chevron.right" : "chevron.down")
                                .font(.caption2.weight(.bold)).foregroundStyle(EditSurfaceStyle.accent)
                            Text(playback.reviewRecursive ? "Review + Subfolders" : "Review")
                                .font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(compact || collapsed ? "Show Review Controls" : "Hide Review Controls")
                    .popover(isPresented: $presenting, arrowEdge: .trailing) {
                        ReviewSummary(playback: playback, releaseFocus: releaseFocus)
                            .frame(width: 224).padding(12)
                    }
                    Spacer(minLength: 0)
                    Button(playback.reviewPassEnded ? "Done" : "End Review") {
                        releaseFocus()
                        playback.endReview()
                    }.buttonStyle(.borderless).font(.caption)
                }
                if compact || collapsed {
                    ReviewProgressRow(playback: playback)
                } else {
                    ReviewSummary(playback: playback, releaseFocus: releaseFocus)
                }
            } else {
                Button {
                    releaseFocus()
                    recursive = FolderOptions.current.recursive
                    presenting.toggle()
                } label: {
                    HStack {
                        Image(systemName: "checkmark.circle").foregroundStyle(EditSurfaceStyle.icon)
                        Text(playback.reviewing ? "Start Review Here" : "Start Review")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .font(.callout.weight(.medium)).padding(.horizontal, 8).frame(height: 26)
                    .background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(playback.browser.loading)
                .popover(isPresented: $presenting, arrowEdge: .trailing) { startOptions }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .onChange(of: active) { presenting = false; collapsed = false }
        .onChange(of: compact) { presenting = false }
        .onChange(of: playback.reviewPassEnded) { if playback.reviewPassEnded { collapsed = false } }
    }

    private var canStart: Bool {
        if playback.browser.preview != nil { return recursive || playback.browser.matches.totalVideoCount > 0 }
        return playback.totalVideoCount > 0 || (recursive && playback.browser.root != nil)
    }

    private var startOptions: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let root = playback.browser.root {
                Label(root.lastPathComponent, systemImage: "folder").fontWeight(.semibold)
                    .lineLimit(1).truncationMode(.middle).help(root.path)
                Toggle("Include subfolders", isOn: $recursive).amberControl()
                Divider()
            }
            Group {
                startChoice("Review All Videos", "film", nil)
                startChoice("Continue Unreviewed", "circle", .unreviewed)
                startChoice("Review Again", "arrow.clockwise.circle", .again)
            }.disabled(!canStart)
            if playback.browser.root != nil {
                Divider()
                Button {
                    presenting = false
                    playback.resumeReview()
                } label: {
                    Label(playback.resumeReviewTitle, systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .disabled(!playback.canResumeReview)
                .help(playback.canResumeReview ? playback.resumeReviewTitle : "No saved review here. Enable folder resume in Settings → Review.")
            }
            Divider()
            Text("Ratings stay on this Mac. They never move or delete files.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain).padding(14).frame(width: 246)
    }

    private func startChoice(_ title: String, _ symbol: String, _ status: ReviewStatus?) -> some View {
        Button {
            presenting = false
            playback.startReview(status, recursive: playback.browser.root == nil ? nil : recursive)
        } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
    }
}

private struct ReviewProgressRow: View {
    @ObservedObject var playback: Playback

    var body: some View {
        let total = playback.totalVideoCount
        let rated = min(playback.reviewed, total)
        VStack(spacing: 4) {
            HStack {
                if playback.preparingReviews {
                    Text("Loading reviews…")
                } else {
                    Text("\(rated.formatted()) of \(total.formatted()) rated").fontWeight(.medium)
                    Spacer(minLength: 4)
                    Text("\((total - rated).formatted()) left").foregroundStyle(.secondary)
                }
            }.font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.14))
                    .overlay(alignment: .leading) {
                        Capsule().fill(rated == total ? ReviewStatus.keep.tint : EditSurfaceStyle.accent)
                            .frame(width: proxy.size.width * CGFloat(rated) / CGFloat(max(1, total)))
                    }
            }.frame(height: 4).accessibilityHidden(true)
        }
    }
}

private struct ReviewSummary: View {
    @ObservedObject var playback: Playback
    let releaseFocus: () -> Void
    @AppStorage("reviewAdvance") private var advance = true
    private static var keyLabels: [ReviewKey: String] {
        Dictionary(uniqueKeysWithValues: ReviewKey.allCases.map { ($0, $0.shortcutLabel) })
    }

    @State private var keys = ReviewSummary.keyLabels

    private var currentStatus: ReviewStatus {
        guard let file = playback.activeFile else { return .unreviewed }
        return playback.reviews.status(for: file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ReviewProgressRow(playback: playback)
            if playback.reviews.storageError != nil {
                Label("Reviews are read-only", systemImage: "exclamationmark.triangle")
            }
            if playback.reviewPassEnded {
                HStack {
                    Text(playback.reviewEndTitle).font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                    newVideos
                }
                ReviewGroups(playback: playback, releaseFocus: releaseFocus)
                if playback.canUndoTrash {
                    Button("Undo  ⌘Z") { releaseFocus(); playback.undoTrash() }
                        .buttonStyle(.borderless).help(playback.undoTitle)
                }
            } else {
                scope
                if let file = playback.activeFile {
                    HStack(spacing: 5) {
                        Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
                        Spacer(minLength: 0)
                        Text(currentStatus.rawValue).foregroundStyle(currentStatus.tint).fixedSize()
                    }
                }
                VStack(spacing: 4) {
                    decision(.keep, .keep)
                    decision(.again, .again)
                    decision(.remove, .removeLater)
                    decision(.skip, nil)
                }
                HStack {
                    Toggle("Advance after rating", isOn: $advance).amberControl()
                    Spacer(minLength: 0)
                    Button("Undo  ⌘Z") { releaseFocus(); playback.undoTrash() }
                        .buttonStyle(.borderless).disabled(!playback.canUndoTrash)
                        .opacity(playback.canUndoTrash ? 1 : 0.5).help(playback.undoTitle)
                }
                HStack {
                    Toggle("Play samples", isOn: Binding(get: { playback.reviewSamples }, set: playback.setReviewSamples)).amberControl()
                        .help("Play short clips and pause for a decision")
                    Spacer(minLength: 0)
                    Button {
                        releaseFocus()
                        ReviewKey.reset.run(playback)
                    } label: {
                        Text("Clear Rating" + hint(.reset))
                    }
                    .buttonStyle(.borderless).disabled(!ReviewKey.reset.isEnabled(playback))
                    .opacity(ReviewKey.reset.isEnabled(playback) ? 1 : 0.5)
                }
            }
            Text("Ratings never move or delete files.").foregroundStyle(.secondary)
        }
        .toggleStyle(.checkbox).controlSize(.small).font(.caption)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let updated = Self.keyLabels
            if keys != updated { keys = updated }
        }
    }

    private var scope: some View {
        HStack {
            Menu {
                ReviewGroups(playback: playback, releaseFocus: releaseFocus, menu: true)
            } label: {
                Label(playback.showingSkipped ? "Skipped" : playback.reviewFilter?.rawValue ?? "All Videos",
                      systemImage: playback.showingSkipped || playback.reviewFilter != nil
                        ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .foregroundStyle(playback.showingSkipped || playback.reviewFilter != nil
                                     ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(playback.preparingReviews)
            Spacer(minLength: 0)
            newVideos
        }
    }

    @ViewBuilder private var newVideos: some View {
        if playback.newVideoCount > 0 {
            Text("\(playback.newVideoCount) new").foregroundStyle(EditSurfaceStyle.secondary)
                .fixedSize().help("New videos since the previous session")
        }
    }

    private func shortcut(_ action: ReviewKey) -> String {
        keys[action, default: ""]
    }

    private func hint(_ action: ReviewKey) -> String {
        let key = shortcut(action)
        return key.isEmpty ? "" : "  " + key
    }

    private func decision(_ action: ReviewKey, _ status: ReviewStatus?) -> some View {
        let key = shortcut(action)
        let enabled = action.isEnabled(playback)
        return Button {
            releaseFocus()
            action.run(playback)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: status?.symbol ?? "forward.end.fill")
                    .font(.system(size: 13)).foregroundStyle(status?.tint ?? .white.opacity(0.8))
                    .frame(width: 16)
                Text(action.title).font(.callout.weight(.medium))
                Spacer()
                if !key.isEmpty {
                    Text(key).font(.caption.weight(.medium)).padding(.horizontal, 5)
                        .frame(minWidth: 20, minHeight: 18)
                        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .padding(.horizontal, 9).frame(height: 27)
            .background(status == currentStatus ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeControlFill) : .white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if status == currentStatus { RoundedRectangle(cornerRadius: 8).strokeBorder(EditSurfaceStyle.accent, lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.6)
        .help(action == .skip ? "Set aside without changing the rating" : action.title + hint(action))
    }
}

// Shared by the status menu and the end-of-pass summary.
struct ReviewGroups: View {
    @ObservedObject var playback: Playback
    let releaseFocus: () -> Void
    var menu = false

    @ViewBuilder var body: some View {
        if menu {
            groups
        } else {
            VStack(spacing: 4) {
                groups
                if !playback.sidebarQuery.isEmpty || !playback.filter.isEmpty {
                    Button("Clear All Filters") { releaseFocus(); playback.clearAllFilters() }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private var groups: some View {
        Group {
            ForEach(ReviewStatus.allCases, id: \.self) { status in
                group(status.rawValue, status.symbol, status.tint, playback.reviewCount(status)) {
                    playback.setReviewFilter(status)
                }
            }
            if playback.reviewing && playback.reviewCount(.keep) > 0 {
                KeptProjectButton(playback: playback).font(.callout)
            }
            if playback.skippedCount > 0 {
                group("Skipped", "forward.end.fill", .white, playback.skippedCount) { playback.showSkipped() }
            }
            group("All Videos", "square.stack", .white, playback.totalVideoCount) { playback.setReviewFilter(nil) }
        }
    }

    private func group(_ title: String, _ symbol: String, _ color: Color, _ count: Int,
                       action: @escaping () -> Void) -> some View {
        Button {
            releaseFocus()
            action()
        } label: {
            if menu {
                Label("\(title) (\(count.formatted()))", systemImage: symbol)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: symbol).frame(width: 16).foregroundStyle(color)
                    Text(title)
                    Spacer(minLength: 3)
                    Text(count.formatted()).monospacedDigit().fontWeight(.semibold)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }.font(.callout).padding(.horizontal, 9).frame(height: 27)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .disabled(count == 0 || playback.preparingReviews)
    }
}

struct ReviewSettings: View {
    @ObservedObject var playback: Playback
    @AppStorage("reviewAdvance") private var advance = true
    @AppStorage("resumeFolder") private var resume = false
    @State private var warning = false
    @State private var confirm: String?
    @State private var revision = 0

    var body: some View {
        Form {
            Section {
                Toggle("Review Mode", isOn: Binding(get: { playback.reviewing }, set: playback.setReviewMode)).amberControl()
                Toggle("Advance after rating", isOn: $advance).amberControl()
                Toggle("Play samples during review", isOn: Binding(get: { playback.reviewSamples }, set: playback.setReviewSamples)).amberControl()
                    .disabled(!playback.reviewing)
                Text("Play short clips and pause for a decision. Adjust the clips in Quick Review below.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Resume folders paused at the last position", isOn: $resume).amberControl()
            }
            Section("Review shortcuts") {
                ForEach(ReviewKey.allCases, id: \.self) { action in
                    LabeledContent(action.title) {
                        ArchiveKeyRecorder(key: Binding(get: { action.key.isEmpty ? "–" : action.key }, set: { value in
                            if value == ArchiveShortcut.current || ReviewKey.allCases.contains(where: { $0 != action && $0.key == value }) {
                                warning = true
                            } else {
                                UserDefaults.standard.set(value, forKey: action.setting)
                            }
                            revision += 1
                        })).frame(width: 108)
                        Button {
                            UserDefaults.standard.set("", forKey: action.setting)
                            revision += 1
                        } label: { Image(systemName: "xmark.circle") }.buttonStyle(.borderless).help("Unassign")
                    }
                }.id(revision)
                Text("⌘Delete and ⌘Z remain available. Change the archive key in General.").font(.caption)
            }
            QuickReviewSettings()
            Section("Local data") {
                HStack {
                    Button("Clear History…") { confirm = "History" }
                    Button("Clear Ratings…") { confirm = "Ratings" }
                }
            }
        }.formStyle(.grouped)
        .alert("This shortcut is already in use.", isPresented: $warning) {}
        .confirmationDialog("Clear saved \(confirm ?? "") for all folders?", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible, presenting: confirm) { target in
                Button("Clear \(target)", role: .destructive) {
                    if target == "History" {
                        playback.reviews.clearHistory { resume = false }
                    } else {
                        playback.clearRatings()
                    }
                }
        }
    }
}
