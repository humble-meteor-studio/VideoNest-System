// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI

/// A format check is advisory. Import still validates every frame index and
/// original. Do not equate Watch support with a usable Studio source.
struct StudioMediaCheck: Sendable {
    struct Problem: Sendable {
        let url: URL
        let reason: String
    }
    var ready = [URL]()
    var stamps = [URL: [Int64]]()
    var problems = [Problem]()

    @concurrent static func inspect(_ urls: [URL], expected: [URL: String]?) async throws -> Self {
        var result = Self()
        let stamps = try urls.map { url in
            try Task.checkCancellation()
            return NLEImport.identity(url)
        }
        for (url, stamp) in zip(urls, stamps) {
            try Task.checkCancellation()
            do {
                guard let stamp else { throw SequenceImport.Issue("Reconnect the original and check again.") }
                if let expected {
                    guard let id = expected[url], ReviewStore.identity(for: url) == id else {
                        throw NLEImport.Failure.changed
                    }
                }
                let asset = NLEImport.restrictedAsset(url)
                guard let video = try await asset.loadTracks(withMediaType: .video).first,
                      try await video.load(.isDecodable),
                      try await asset.load(.duration).seconds > 0 else {
                    throw SequenceImport.Issue("No readable Studio video track.")
                }
                guard stamp == NLEImport.identity(url) else { throw NLEImport.Failure.changed }
                result.ready.append(url)
                result.stamps[url] = stamp
            } catch {
                try Task.checkCancellation()
                result.problems.append(.init(url: url, reason: error.localizedDescription))
            }
        }
        return result
    }

    @MainActor static func confirm(_ problems: [Problem], remaining: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = "\(problems.count) unavailable for Studio"
        alert.informativeText = "Check the originals or prepare compatible copies. Watch may support additional formats."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 430, height: 156))
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.string = problems.map { $0.url.path + "\n" + $0.reason }.joined(separator: "\n\n")
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        if remaining > 0 { alert.addButton(withTitle: "Add \(remaining) Compatible") }
        return alert.runModal() == .alertSecondButtonReturn && remaining > 0
    }
}

struct StudioMediaIssues: View {
    @ObservedObject var model: ProjectSetupModel
    let report: StudioMediaCheck
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(report.problems.count) unavailable for Studio").font(.headline)
            Text("Watch may play more formats. Reconnect originals or prepare compatible copies. Review decisions stay unchanged.").fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(report.problems.indices, id: \.self) { i in
                        let item = report.problems[i]
                        VStack(alignment: .leading) {
                            Text(item.url.path).fontWeight(.medium).textSelection(.enabled)
                            Text(item.reason).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                }
            }
            HStack {
                Button("Check Again") { model.retryMedia() }
                if !model.fromReview { Button("Clear Media") { model.clearMedia() } }
                Spacer()
                if !report.ready.isEmpty {
                    Button("Use \(report.ready.count) Compatible") { model.useCompatible() }
                }
            }
        }.padding(.vertical, 10)
    }
}
