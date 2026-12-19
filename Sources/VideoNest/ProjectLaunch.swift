// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

/// These are new projects. None inherits a revision authorizing writes to
/// the template, original media, or the user's saved Scene Collection.
enum ProjectLaunch: Sendable {
    case blank
    case template(URL)
    case kept([URL])

    static func emptyProject() -> NLEProject {
        let sequence = NLESequence(name: "Sequence 1", tracks: [
            NLETrack(name: "V1", kind: .video), NLETrack(name: "V2", kind: .video),
            NLETrack(name: "A1", kind: .audio), NLETrack(name: "A2", kind: .audio)
        ])
        return NLEProject(sources: [], sequences: [sequence], activeSequenceID: sequence.id)
    }

    @concurrent static func layout(from url: URL, store: NLEDocumentStore) async throws -> NLEProject {
        if let source = try await NLEPortable.open(url) { return source.blankLayout() }
        return try store.inspect(url).project.blankLayout()
    }

    /// Capture every identity before starting the first asynchronous media
    /// read. Missing or unsupported files abort the entire transfer.
    @concurrent static func selection(_ urls: [URL], expectedIDs: [URL: String]? = nil) async throws -> NLEProject {
        guard !urls.isEmpty else { throw SequenceImport.Issue("Mark at least one video Keep to create a project.") }
        guard urls.count <= NLEDocument.clipLimit else { throw NLEDocument.Failure.capacity }
        let selections = try urls.map { url in
            try Task.checkCancellation()
            guard url.isFileURL, let identity = NLEImport.identity(url) else {
                throw SceneCollection.Failure.changed(url.lastPathComponent)
            }
            if let expectedIDs {
                guard let expected = expectedIDs[url], ReviewStore.identity(for: url) == expected else {
                    throw SceneCollection.Failure.changed(url.lastPathComponent)
                }
            }
            return (url, identity)
        }
        var collection = SceneCollection()
        collection.name = "Kept Videos"
        for (url, identity) in selections {
            try Task.checkCancellation()
            let asset = NLEImport.restrictedAsset(url)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first,
                      try await track.load(.isDecodable) else { throw NLEImport.Failure.invalidMedia }
                let duration = try await asset.load(.duration).seconds
                guard NLEImport.identity(url) == identity else { throw NLEImport.Failure.changed }
                try collection.add(url: url, start: 0, end: duration, name: url.lastPathComponent)
            } catch {
                try Task.checkCancellation()
                throw SequenceImport.Issue("Cannot add “\(url.lastPathComponent)” to Studio. \(error.localizedDescription) No files were added. Your ratings are unchanged.")
            }
        }
        let project = try await collection.makeProject()
        try Task.checkCancellation()
        // Check the autosave payload before presenting an editable timeline.
        _ = try NLEDocument.encode(.init(id: UUID(), project: project), previous: nil)
        for (url, identity) in selections where NLEImport.identity(url) != identity {
            throw SceneCollection.Failure.changed(url.lastPathComponent)
        }
        return project
    }
}
