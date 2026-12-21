// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import AVFoundation
import UniformTypeIdentifiers

extension SequenceExchange {
    static func checkedLocalFile(_ url: URL) throws {
        _ = try local(url.absoluteString)
        let info = try url.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.volumeIsLocal == true, info.isRegularFile == true, info.isSymbolicLink != true
        else { throw Issue("Choose a local regular file on this Mac.") }
    }

    @concurrent static func load(_ url: URL) async throws -> Draft {
        guard let format = Self(rawValue: url.pathExtension.lowercased()) else { throw Issue("Choose an .otio or .fcpxml file.") }
        try checkedLocalFile(url)
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Issue("Could not open this timeline.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try file.read(upToCount: limit+1), data.count == info.st_size
        else { throw Issue("Choose an intact local timeline of up to 32 MiB.") }
        return try format.read(data)
    }

    @concurrent static func resolve(_ shell: NLESource, at url: URL, tracks: [NLETrack]) async throws -> NLESource {
        try checkedLocalFile(url)
        let source = try await NLEImport.scan(url, id: shell.id)
        guard source.duration >= shell.duration else { throw Issue("This file is shorter than the timeline requires.") }
        let kinds = Set(tracks.filter { row in row.clips.contains { $0.sourceID == shell.id } }.map(\.kind))
        if kinds.contains(.video) && source.audioOnly == true { throw Issue("This cut needs picture.") }
        if kinds.contains(.audio) {
            let sound = try await NLEImport.restrictedAsset(url).loadTracks(withMediaType: .audio)
            guard let first = sound.first, try await first.load(.isDecodable) else { throw Issue("This cut needs playable sound.") }
        }
        return source
    }

    @concurrent func export(_ result: Output, snapshot: NLEProject, sequenceID: UUID, to url: URL, movie: Bool) async throws {
        guard result.segments.isEmpty else { throw Issue("Rendered segments require a transfer folder.") }
        let folder = url.deletingLastPathComponent()
        guard url.pathExtension.lowercased() == rawValue, try folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true,
              !FileManager.default.fileExists(atPath: url.path) else { throw Issue("Choose an unused local .\(rawValue) filename.") }
        let ids = Set(snapshot.sequences.first { $0.id == sequenceID }?.tracks.flatMap { $0.clips.map(\.sourceID) } ?? [])
        for source in snapshot.sources where ids.contains(source.id) {
            try Task.checkCancellation()
            try await NLEMedia.verify(source)
        }
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).exchange", isDirectory: false)
        try result.data.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let reference = url.deletingPathExtension().appendingPathExtension("reference.mov")
        try Task.checkCancellation()
        if movie { try await NLEWriter.write(snapshot, sequenceID: sequenceID, to: reference) }
        guard !Task.isCancelled, renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw Issue("Timeline was not written. " + (movie ? "The reference movie was saved separately as \(reference.lastPathComponent)." : "Choose another filename."))
        }
    }

    @MainActor static func confirm(_ title: String, _ details: String, action: String, movie: Bool = false,
                                   alternative: String? = nil, guide: String = "exchange-send-a-multitrack-timeline") -> (Bool,Bool,Bool) {
        let prompt = NSAlert()
        prompt.messageText = title
        prompt.addButton(withTitle: action)
        prompt.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        if let alternative { prompt.addButton(withTitle: alternative) }
        let include = NSButton(checkboxWithTitle: "Include reference movie with applied edits (.mov)", target: nil, action: nil)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        if details.count > 650 || details.filter({ $0 == "\n" }).count > 9 {
            let scroll = NSTextView.scrollableTextView()
            let width = min(540, (NSScreen.main?.visibleFrame.width ?? 800) - 200)
            scroll.frame.size = NSSize(width: width, height: 245)
            scroll.widthAnchor.constraint(equalToConstant: width).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: 245).isActive = true
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.isSelectable = true
                text.textContainerInset = NSSize(width: 8, height: 8)
                text.string = details
                text.font = NSFont.systemFont(ofSize: 13)
                text.textColor = .labelColor
                text.scrollToBeginningOfDocument(nil)
            }
            stack.addArrangedSubview(scroll)
        } else { prompt.informativeText = details }
        if movie { stack.addArrangedSubview(include) }
        if !stack.arrangedSubviews.isEmpty {
            stack.frame.size = stack.fittingSize
            prompt.accessoryView = stack
        }
        let marker = GuideSectionView()
        marker.anchor = guide
        prompt.window.contentView?.addSubview(marker)
        let result = prompt.runModal()
        return (result == .alertFirstButtonReturn, movie && include.state == .on, result == .alertThirdButtonReturn)
    }
}

extension SequenceEditor {
    func saveExchange(_ format: SequenceExchange) {
        guard ready, !closed, running == nil else { return }
        guard audioDrafts.count == 0 else { message = "Apply or discard audio previews before timeline exchange."; return }
        player.pause()
        viewer.pause()
        let snapshot = project, id = sequence.id
        busy = "Timeline exchange · Checking cuts…"
        work = Task {
            defer { busy = nil }
            do {
                let clock = sequence.settings
                let end = sequence.duration
                let canSimplify = sequence.tracks.contains { track in
                    track.clips.contains { $0.end == end && SequenceExchange.reasons($0).isEmpty }
                }
                var output: SequenceExchange.Output
                do { output = try await format.review(snapshot, sequenceID: id, render: true) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    // A rendered transfer can exceed the source count even
                    // when the original simplified list is still valid.
                    guard canSimplify, let gaps = try? await format.review(snapshot, sequenceID: id) else { throw error }
                    output = gaps
                    output.report = "Rendering unavailable. " + error.localizedDescription + "\nReview any gaps before exporting.\n\n" + gaps.report
                }
                try Task.checkCancellation()
                let title = "\(format.title) · Transfer Report"
                let alternative = output.segments.isEmpty || !canSimplify ? nil : "Review Gaps…"
                var choice = SequenceExchange.confirm(title, output.report,
                    action: output.segments.isEmpty ? "Export Simplified Copy…" : "Render & Export…",
                    movie: !clock.isHLG, alternative: alternative)
                if choice.2 {
                    output = try await format.review(snapshot, sequenceID: id)
                    try Task.checkCancellation()
                    choice = SequenceExchange.confirm(title, output.report, action: "Export With Gaps…", movie: !clock.isHLG)
                }
                guard choice.0, !closed else { return }
                let movie = choice.1
                let panel = NSSavePanel()
                panel.title = "Export Multitrack Cuts · \(format.title)"
                if !output.segments.isEmpty {
                    panel.message = "Choose a new local folder name for Timeline.\(format.rawValue), Transfer.txt and the rendered media." +
                        (movie ? " A reference movie will also be included." : "")
                    panel.nameFieldStringValue = "VideoNest Transfer"
                    guard panel.runModal() == .OK, let url = panel.url, !closed else { return }
                    busy = "Timeline exchange · Rendering clips (\(output.segments.count))…"
                    try await format.exportRendered(snapshot, sequenceID: id, to: url, movie: movie)
                    notice = "Exported Timeline.\(format.rawValue) and rendered media in \(url.lastPathComponent)."
                } else {
                    panel.message = movie ? "Also renders a full-length H.264 MOV beside the cut list. Choose unused names for both files." : "Choose an unused filename."
                    panel.nameFieldStringValue = "Timeline." + format.rawValue
                    guard panel.runModal() == .OK, let url = panel.url, !closed else { return }
                    busy = movie ? "Timeline exchange · Rendering reference…" : "Timeline exchange · Writing cuts…"
                    try await format.export(output, snapshot: snapshot, sequenceID: id, to: url, movie: movie)
                    notice = "Exported \(url.lastPathComponent)" + (movie ? " and reference movie." : ".")
                }
            } catch is CancellationError {} catch { report(error) }
        }
    }
}

extension SequenceExchange {
    @concurrent func review(_ snapshot: NLEProject, sequenceID: UUID, render: Bool = false) async throws -> Output {
        try prepare(snapshot, sequenceID: sequenceID, renderFolder: render ? URL(fileURLWithPath: "/Transfer", isDirectory: true) : nil)
    }
}

extension ClipEditor {
    func importExchange() {
        guard let current = sequenceEditor, current.busy == nil, !openingProject else { return }
        current.player.pause()
        current.viewer.pause()
        let panel = NSOpenPanel()
        panel.title = "Import OTIO or FCPXML as New Project"
        panel.allowedContentTypes = ["otio","fcpxml"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openingProject = true
        current.busy = "Timeline exchange · Reading cuts…"
        current.work = Task {
            defer { openingProject = false; current.busy = nil }
            do {
                let draft = try await SequenceExchange.load(url)
                var project = try draft.project()
                try Task.checkCancellation()
                let report = "\(draft.count) cuts · \(draft.sequence.tracks.count) tracks · \(draft.sequence.settings.frameRateLabel)\n" +
                    "\(project.sources.count) local media files to locate. Select the originals in the next step. VideoNest only reads files you choose. Verify the content of each file, especially when relinking.\n\n" +
                    "Creates a separate project with picture and audio cuts, gaps and audio roles. Effects, titles, markers and audio mixes stay in the original. Imported sequences start in Rec.709 SDR. Reapply HLG if needed. Check channels and sync before saving.\n" +
                    draft.warnings.sorted().joined(separator: "\n")
                guard SequenceExchange.confirm("Import · Transfer Report", report, action: "Choose Originals…", guide: "exchange-import-as-a-separate-project").0 else { return }
                let media = NSOpenPanel()
                media.title = "Select Original Media"
                media.message = "Select one or more original files. You can relink missing files individually.\n" +
                    project.sources.prefix(4).map { $0.url.lastPathComponent }.joined(separator: " · ")
                media.allowsMultipleSelection = true
                guard media.runModal() == .OK else { return }
                let byURL = Set(media.urls)
                var budget = NLEDocument.payloadLimit
                for index in project.sources.indices {
                    let source = project.sources[index]
                    current.busy = "Timeline exchange · Checking media \(index+1) of \(project.sources.count)…"
                    var chosen = byURL.first { $0 == source.url }
                    var note = ""
                    while true {
                        try Task.checkCancellation()
                        if chosen == nil {
                            let relink = NSOpenPanel()
                            relink.title = "Relink Original · \(index+1) of \(project.sources.count)"
                            relink.message = "\(note)Choose the correct original for\n\(source.url.path)"
                            relink.prompt = "Relink"
                            guard relink.runModal() == .OK else { return }
                            chosen = relink.url
                        }
                        guard let selected = chosen else { return }
                        do {
                            project.sources[index] = try await SequenceExchange.resolve(source, at: selected, tracks: draft.sequence.tracks)
                            break
                        } catch is CancellationError { return }
                        catch { note = error.localizedDescription + "\n"; chosen = nil }
                    }
                    budget -= try JSONEncoder().encode(project.sources[index]).count
                    guard budget > 0 else { throw NLEDocument.Failure.capacity }
                }
                try Task.checkCancellation()
                guard sequenceEditor === current, !current.closed else { return }
                let tab = try SequenceEditor(project, store: sequenceStore)
                tab.notice = "Imported as a new project · Check media, then Save As."
                activateProject(tab)
            } catch is CancellationError {} catch { current.report(error) }
        }
    }
}
