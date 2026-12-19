// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Deliberately read-only. Uses the same scanner and A/B transport as Player.
struct SequenceDuplicateReview: View {
    let urls: [URL]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = DuplicateComparisonPlayer()
    @State private var health = HealthScan()
    @State private var status = "Checking media…"
    @State private var scan: DuplicateScan?
    @State private var group: DuplicateGroup?
    @State private var selected: URL?
    @State private var partner: URL?
    @State private var expanded = false
    @State private var rejected = Set<URL>()

    var body: some View {
        VStack {
            HStack {
                Text("Duplicate Review").font(.title2.bold())
                Text("Read only · No files will be moved").foregroundStyle(.secondary)
                Spacer()
                Button(scan == nil ? "Cancel" : "Done") { dismiss() }
            }
            if let scan {
                Text("\(scan.videoCount) videos · \(scan.verified.count) exact groups · \(scan.suggestions.count) visual suggestions · \(scan.unavailableSamples) inconclusive samples")
                HStack {
                    if !expanded {
                        List {
                            section("Exact copies", scan.verified)
                            section("Visual suggestions", scan.suggestions)
                        }.frame(width: 210)
                    }
                    if let group, let first = group.files.first,
                       let second = group.files.dropFirst().first(where: { $0.url == partner }) ?? group.files.dropFirst().first {
                        VStack(alignment: .leading) {
                            Text(group.evidence[second.url]?.summary ?? "Same file contents, verified byte by byte.")
                            if group.files.count > 2 {
                                Picker("Compare with", selection: $partner) {
                                    ForEach(group.files.dropFirst()) { file in Text(file.url.path).tag(Optional(file.url)) }
                                }
                            }
                            DuplicateComparisonView(player: player, files: [first, second], offsets: group.offsets,
                                selected: $selected, health: health, expanded: expanded) { expanded.toggle() }
                            ForEach([first, second]) { file in
                                Text(file.url.path).lineLimit(1).truncationMode(.middle).help(file.url.path)
                            }
                            if !group.evidence.isEmpty {
                                Button("Dismiss Suggestion") {
                                    player.stop()
                                    rejected.insert(group.id)
                                    self.group = nil
                                    expanded = false
                                }
                            }
                        }
                    } else {
                        ContentUnavailableView("No comparison selected", systemImage: "square.on.square")
                    }
                }
            } else {
                Spacer()
                Text(status)
                Spacer()
            }
        }
        .padding().frame(width: 940, height: 610)
        .onDisappear { player.stop() }
        .task {
            do {
                let found = try await DuplicateScan.scan(urls, visual: true) { message in
                    await MainActor.run { status = message }
                }
                try Task.checkCancellation()
                scan = found
                if let first = found.verified.first ?? found.suggestions.first { choose(first) }
            } catch is CancellationError {} catch { status = error.localizedDescription }
        }
    }

    private func section(_ title: String, _ groups: [DuplicateGroup]) -> some View {
        Section(title) {
            ForEach(groups.filter { !rejected.contains($0.id) }) { item in
                Button { choose(item) } label: {
                    Text(item.id.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(group?.id == item.id ? EditSurfaceStyle.accent : Color.primary)
                }.buttonStyle(.plain)
            }
        }
    }

    private func choose(_ item: DuplicateGroup) {
        group = item
        selected = item.files.first?.url
        partner = item.files.dropFirst().first?.url
    }
}
