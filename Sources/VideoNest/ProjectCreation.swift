// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Snapshot taken when the user confirms New Project. The UI can offer
/// cancellation until the exclusive publication of the file or folder.
nonisolated struct ProjectCreation: Sendable {
    static let defaultDelivery = NLEExportOptions.Mode.render.rawValue
    let name: String
    let location: URL
    let settings: NLESettings
    let videoTracks: Int
    let audioTracks: Int
    let autoSave: Bool
    let proxies: Bool
    let automatic: Bool
    let copyMedia: Bool
    let media: [URL]
    let expectedIDs: [URL: String]?
    var previewIdentity: [Int64]? = nil
    var production: ProductionPlan? = nil
    var intervals: SceneCollection? = nil
    var selectionIssue: @MainActor @Sendable () -> String? = { nil }

    var checkedStamps: [URL: [Int64]]? = nil

    private func checkSelection() async throws {
        if let issue = await selectionIssue() { throw SequenceImport.Issue(issue) }
        try Task.checkCancellation()
    }

    // A one-shot blank project and a project with imported clips share the
    // same track layout. Never replace the imported source or its link IDs.
    static func applyLayout(to project: inout NLEProject, video: Int, audio: Int, plan: ProductionPlan?) {
        let layout = plan?.resized(videoTracks: video, audioTracks: audio)
        let tracks = project.sequences[0].tracks
        let picture = tracks.first { $0.kind == .video }?.clips ?? []
        let sound = tracks.first { $0.kind == .audio }?.clips ?? []
        let videoRows = (0..<video).map { i in
            NLETrack(name: layout?.videoNames[i] ?? "V\(i + 1)", kind: .video, clips: i == 0 ? picture : [])
        }
        let audioRows = (0..<audio).map { i in
            NLETrack(name: layout?.audioNames[i] ?? "A\(i + 1)", kind: .audio, clips: i == 0 ? sound : [])
        }
        project.sequences[0].tracks = videoRows + audioRows
        project.openingWorkspace = layout?.workspace
        // The default Edit layout has no ProductionPlan. Persist what New
        // Project showed even then, without changing how older files open.
        project.preferredDelivery = layout?.delivery ?? defaultDelivery
    }

    static func validation(name: String, settings: NLESettings, videoTracks: Int, audioTracks: Int) -> String? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "Enter a project name." }
        guard !title.hasPrefix("."), !title.contains("/"), !title.contains(":"),
              title.rangeOfCharacter(from: .controlCharacters) == nil,
              !title.lowercased().hasSuffix("." + NLEDocument.ext) else {
            return "Use a visible project name without slashes, colons or the .vnedit extension."
        }
        guard title.utf8.count <= 240 else { return "Choose a shorter project name." }
        guard (1...8).contains(videoTracks), (1...8).contains(audioTracks) else {
            return "Choose between 1 and 8 tracks of each type."
        }
        guard [settings.width, settings.height].allSatisfy({ (16...8192).contains($0) && $0.isMultiple(of: 2) }) else {
            return "Choose even dimensions between 16 and 8192 pixels."
        }
        guard ([8, 10].contains(settings.bitDepth) && settings.colorSpace == "Rec.709") || (settings.isHLG && settings.bitDepth == 10) else {
            return "Choose a Rec.709 or 10-bit HLG timeline."
        }
        if let bg = settings.background, ![bg.red, bg.green, bg.blue].allSatisfy({ (0...1).contains($0) }) {
            return "Choose a valid timeline background color."
        }
        guard settings.frameDuration != nil,
              ProjectFormat.rates.contains(where: { $0 == (settings.fpsNumerator, settings.fpsDenominator) }) else {
            return "Choose a supported frame rate."
        }
        guard [44_100, 48_000, 96_000].contains(settings.sampleRate), (1...8).contains(settings.channels) else {
            return "Choose 1–8 channels at 44.1, 48 or 96 kHz."
        }
        guard settings.validAudioLayout else {
            return "Use six or eight channels for surround and enter a name for every custom output."
        }
        return nil
    }

    @concurrent func create(store: NLEDocumentStore) async throws -> NLEDocument {
        try Task.checkCancellation()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let message = Self.validation(name: title, settings: settings, videoTracks: videoTracks, audioTracks: audioTracks) {
            throw SequenceImport.Issue(message)
        }
        guard location.isFileURL, location.baseURL == nil, !location.path.utf8.contains(0),
              location.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true,
              location.query == nil, location.fragment == nil else {
            throw SequenceImport.Issue("Choose a local folder for the project.")
        }
        let copy = copyMedia && !media.isEmpty
        let leaf = title + "." + NLEDocument.ext
        let destination = location.appendingPathComponent(copy ? title : leaf, isDirectory: copy)
        var info = stat()
        if lstat(location.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw SequenceImport.Issue("Choose a folder for the project instead of a file or symbolic link.")
            }
        } else if errno != ENOENT {
            throw SequenceImport.Issue("The project location is unavailable. Choose another folder.")
        }
        if lstat(destination.path, &info) == 0 {
            throw SequenceImport.Issue("“\(destination.lastPathComponent)” is already in use. Choose another name or location.")
        } else if errno != ENOENT {
            throw SequenceImport.Issue("The project location is unavailable. Choose another folder.")
        }

        // Capture every identity before awaiting the first asset. The review
        // path also checks the stored identity behind each Keep decision.
        guard media.count <= NLEDocument.clipLimit else { throw NLEDocument.Failure.capacity }
        let identities = try media.map { url in
            try Task.checkCancellation()
            guard url.isFileURL, let stamp = NLEImport.identity(url) else { throw NLEImport.Failure.changed }
            if let checkedStamps, checkedStamps[url] != stamp { throw NLEImport.Failure.changed }
            return stamp
        }
        if let previewIdentity, identities.first != previewIdentity {
            throw NLEImport.Failure.changed
        }
        var format = settings
        if automatic, let first = media.first {
            try await ProjectFormat.apply(ProjectFormat.detect(first), to: &format)
            if let message = Self.validation(name: title, settings: format, videoTracks: videoTracks, audioTracks: audioTracks) {
                throw SequenceImport.Issue(message)
            }
        }
        var project: NLEProject
        if let intervals {
            guard !intervals.scenes.isEmpty, media == intervals.sourceURLs else { throw SceneCollection.Failure.invalid }
            project = try await intervals.makeProject()
        } else {
            project = media.isEmpty ? ProjectLaunch.emptyProject() :
                try await ProjectLaunch.selection(media, expectedIDs: expectedIDs)
        }
        var sequence = project.sequences[0]
        sequence.name = title
        sequence.settings = format
        sequence.matchFirstVideo = media.isEmpty ? automatic : nil
        project.sequences[0] = sequence
        Self.applyLayout(to: &project, video: videoTracks, audio: audioTracks, plan: production)
        project.activeSequenceID = sequence.id
        project.autoSave = autoSave
        project.automaticBackup = autoSave
        project.autoProxies = proxies

        try Task.checkCancellation()
        for (url, stamp) in zip(media, identities) {
            try Task.checkCancellation()
            guard NLEImport.identity(url) == stamp else { throw NLEImport.Failure.changed }
        }
        try await checkSelection()
        // Only create a missing last component, e.g. Movies/VideoNest.
        // Never reconstruct an offline volume's directory tree.
        if lstat(location.path, &info) != 0 {
            guard errno == ENOENT, mkdir(location.path, 0o700) == 0 else {
                throw SequenceImport.Issue("The project location is unavailable. Choose another folder.")
            }
        }
        try Task.checkCancellation()
        guard copy else { return try store.save(project, to: destination) }
        return try await publishCopy(project, to: destination, leaf: leaf, store: store)
    }

    /// Build a complete editable document with final paths before staging.
    /// The existing collector uses unique names, verifies each copy against
    /// the source fingerprint and publishes the directory in one rename.
    @concurrent private func publishCopy(_ original: NLEProject, to folder: URL, leaf: String,
                                         store: NLEDocumentStore) async throws -> NLEDocument {
        let files = try await NLEPortable.inventory(original)
        var project = original
        let mediaFolder = folder.appendingPathComponent("Media", isDirectory: true)
        var total: Int128 = 0
        guard files.count == project.sources.count else { throw NLEDocument.Failure.invalid }
        for (index, item) in files.enumerated() {
            guard item.available, let size = item.bytes, item.id == project.sources[index].id else {
                throw NLEImport.Failure.changed
            }
            project.sources[index].url = mediaFolder.appendingPathComponent(item.name, isDirectory: false)
            total += Int128(size)
        }
        let snapshot = NLEDocument.Snapshot(id: UUID(), project: project)
        let manifest = try NLEDocument.encode(snapshot, previous: nil)
        guard let bytes = Int64(exactly: total + Int128(manifest.count)) else { throw NLEDocument.Failure.capacity }
        let plan = NLEPortable.Plan(files: files, manifest: manifest, bytes: bytes, documentName: leaf)
        try await checkSelection()
        let url = try await NLEPortable.collect(plan, to: folder, beforeCommit: checkSelection)
        // The exclusive rename committed the project. Cancellation here must
        // still return the document and its revision to the editor.
        let saved = try store.open(url, remember: true)
        guard saved.revision.id == snapshot.id else { throw NLEDocument.Failure.interrupted }
        return store.backedUp(saved)
    }
}
