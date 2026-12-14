// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct DuplicateView: View {
    let files: [URL]
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var includeSimilar = false
    @State private var result: DuplicateScan?
    @State private var progress = "Checking file sizes…"
    @State private var scanID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Find Duplicates").font(.title2.bold())
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text("Checking videos in the current list. Nothing will be moved or deleted.")
                .foregroundStyle(.secondary)
            if let result {
                HStack {
                    Toggle("Suggest similar videos", isOn: $includeSimilar)
                    Spacer()
                    Button("Scan Again") { scanID = UUID() }
                }
                Text("Optional visual comparison samples three frames in videos supported by AVFoundation. It can take longer and may miss matches.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text("Byte-for-byte matches · \(result.verified.count) \(result.verified.count == 1 ? "group" : "groups")").font(.headline)
                        Text("Estimated space per group excludes hard links. Shared storage and snapshots can reduce savings to zero.")
                            .foregroundStyle(.secondary).font(.caption)
                        if result.verified.isEmpty { Text("No identical videos found.") }
                        ForEach(result.verified) { group in section(group, verified: true) }
                        if !result.suggestions.isEmpty {
                            Divider()
                            Text("Visual suggestions · Review manually").font(.headline)
                            Text("These videos may look alike. Their contents have not been verified as identical.")
                                .foregroundStyle(.secondary)
                            ForEach(result.suggestions) { group in section(group, verified: false) }
                        }
                    }
                    .padding(.trailing, 10)
                }
                if result.skipped > 0 {
                    Text("Skipped empty, unavailable or changed files · \(result.skipped)").font(.caption)
                }
                if result.unavailableSamples > 0 {
                    Text("Unavailable or inconclusive visual samples · \(result.unavailableSamples)").font(.caption)
                }
            } else {
                Spacer()
                ProgressView(progress).frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(22)
        .frame(width: 710, height: 525)
        .task(id: scanID) {
            result = nil
            progress = "Checking file sizes…"
            do {
                let found = try await DuplicateScan.scan(files, visual: includeSimilar) { text in
                    await MainActor.run { if !Task.isCancelled { progress = text } }
                }
                if !Task.isCancelled { result = found }
            } catch {
                if !Task.isCancelled { progress = "Unable to complete the scan." }
            }
        }
    }

    private func section(_ group: DuplicateGroup, verified: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if verified {
                Text("\(group.files.count) files · Potential savings up to \(ByteCountFormatter.string(fromByteCount: group.possibleSavings, countStyle: .file))")
                    .font(.subheadline.weight(.semibold))
            }
            ForEach(group.files) { file in
                DuplicateRow(file: file) {
                    dismiss()
                    open(file.url)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct DuplicateRow: View {
    let file: DuplicateFile
    let open: () -> Void
    @State private var image: NSImage?
    @State private var metadata: ArchiveMetadata?
    @State private var changed = false

    private var details: String {
        var items = [ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)]
        if let duration = metadata?.duration, duration.isFinite, (0...31_536_000).contains(duration) {
            items.append(Duration.seconds(duration).formatted(.time(pattern: .hourMinuteSecond)))
        }
        if let width = metadata?.width, let height = metadata?.height { items.append("\(width) × \(height)") }
        items.append(file.modified.formatted(date: .abbreviated, time: .shortened))
        if file.linked { items.append("Hard link") }
        return items.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 76, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.url.lastPathComponent).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(file.url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Text(changed ? "File changed. Scan again." : details).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open") {
                if file.unchanged { open() } else { changed = true }
            }.disabled(changed)
        }
        .task(id: file.url) {
            image = await ThumbnailLoader.shared.image(for: file.url)
            guard !Task.isCancelled else { return }
            metadata = await ArchiveIndex.shared.metadata(for: file.url)
        }
    }
}
