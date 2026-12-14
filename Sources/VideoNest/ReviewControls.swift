// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

enum ReviewKey: String, CaseIterable {
    case keep = "Keep", again = "Review Again", remove = "Remove Later", reset = "Unreviewed"
    case skip = "Skip", trash = "Move to Trash", undo = "Undo"
    var setting: String { "reviewKey." + rawValue }
    var key: String {
        rawKey == ArchiveShortcut.current ? "" : rawKey
    }
    private var rawKey: String {
        if let saved = UserDefaults.standard.string(forKey: setting) { return saved }
        switch self {
        case .keep: return "k"
        case .again: return "r"
        case .skip: return "s"
        default: return ""
        }
    }

    @MainActor func run(_ playback: Playback) {
        switch self {
        case .keep: playback.rate(.keep)
        case .again: playback.rate(.again)
        case .reset: playback.rate(.unreviewed)
        case .remove: playback.rate(.removeLater)
        case .skip: playback.move(1)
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
}

struct ReviewSummary: View {
    @ObservedObject var playback: Playback
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Review", selection: Binding(get: { playback.reviewFilter }, set: playback.setReviewFilter)) {
                Text("All statuses").tag(ReviewStatus?.none)
                ForEach(ReviewStatus.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.labelsHidden().disabled(playback.preparingReviews)
            let remaining = playback.totalVideoCount - playback.reviewed
            if playback.reviews.storageError != nil { Text("Reviews are read-only").foregroundStyle(.secondary) }
            if playback.preparingReviews { Text("Loading reviews…") }
            else if remaining == 0 && playback.reviewed > 0 { Text("Review complete · \(playback.reviewed)") }
            else { Text("\(playback.reviewed) reviewed · \(remaining) left") }
        }.font(.caption).padding(.horizontal, 10).padding(.bottom, 6)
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
                Toggle("Review Mode", isOn: Binding(get: { playback.reviewing }, set: playback.setReviewMode))
                Toggle("Advance after rating", isOn: $advance)
                Toggle("Resume folders paused at the last position", isOn: $resume)
            }
            Section("Review shortcuts") {
                ForEach(ReviewKey.allCases, id: \.self) { action in
                    LabeledContent(action.rawValue) {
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
