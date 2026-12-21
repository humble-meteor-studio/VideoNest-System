// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
import Combine

/// Keep disk and codec work off the launch path. Only the current Home task
/// owns previews. It is cancelled on departure and when hiding history.
enum HomeHistory {
    struct Metadata: Sendable {
        var video: URL?
        var still = false
        var position: Int64 = 0
        var description: String?
        var date: Date?
        var resumeAction: String?
        var identity: String?
    }

    @concurrent static func recent(_ store: NLEDocumentStore) async -> [URL] {
        let list = (try? store.recent()) ?? []
        return Array(list.prefix(20))
    }

    private static func local(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty,
              let info = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey,
                                                          .isSymbolicLinkKey, .isUbiquitousItemKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.volumeIsLocal == true,
              info.isUbiquitousItem != true else { return false }
        return true
    }

    @concurrent static func inspect(_ url: URL, store: NLEDocumentStore) async -> Metadata {
        guard !Task.isCancelled, local(url),
              let file = try? store.inspect(url),
              let sequence = file.project.sequences.first(where: { $0.id == file.project.activeSequenceID }) ?? file.project.sequences.first else {
            return Metadata(description: "Preview unavailable")
        }
        let project = file.project
        let date = Date(timeIntervalSince1970: Double(file.revision.stamp.seconds))
        let settings = sequence.settings
        let seconds = sequence.duration / NLETime.scale
        let clock = seconds >= 3600 ? String(format: "%lld:%02lld:%02lld", seconds/3600, seconds/60%60, seconds%60)
                                   : String(format: "%02lld:%02lld", seconds/60, seconds%60)
        let milliseconds = (sequence.duration % NLETime.scale) / (NLETime.scale / 1000)
        let time = seconds < 60 && milliseconds != 0 ? clock + String(format: ".%03lld", milliseconds) : clock
        let action = StudioMemory.resumeTitle(for: project)
        var description = "\(sequence.tracks.filter { $0.kind == .video }.reduce(0) { $0 + $1.clips.count }) clips · \(settings.width)×\(settings.height) · \(settings.frameRateLabel) · \(time)"
        if !Task.isCancelled, let revision = try? NLEExportQueue.editID(project, sequence) {
            let status = await NLEExportQueue.shared.studioStatus(projectID: project.id, sequenceID: sequence.id, revision: revision)
            if let label = status.homeLabel { description = label + " · " + description }
        }
        let clip = sequence.tracks.reversed().lazy.filter { $0.kind == .video && $0.hidden != true }
            .flatMap(\.clips).min { $0.start < $1.start }
        guard let clip, let source = project.sources.first(where: { $0.id == clip.sourceID }) else {
            return Metadata(description: description, date: date, resumeAction: action)
        }
        return Metadata(video: source.url, still: source.isStill == true, position: clip.sourceIn,
                        description: description, date: date, resumeAction: action)
    }

    @concurrent static func image(_ metadata: Metadata, hero: Bool) async -> CGImage? {
        guard !Task.isCancelled, let file = metadata.video, local(file) else { return nil }
        if let identity = metadata.identity, ReviewStore.identity(for: file) != identity { return nil }
        // Never hash a multi-gigabyte source just to display a poster. Avoid
        // presenting media replaced or modified after this project was saved.
        if let date = metadata.date {
            guard let stamp = NLEImport.identity(file), stamp[3] <= Int64(date.timeIntervalSince1970) else { return nil }
        }
        if metadata.still { return await SequenceLibrary.thumbnail(file) }
        let generator = AVAssetImageGenerator(asset: NLEImport.restrictedAsset(file))
        generator.maximumSize = hero ? CGSize(width: 1440, height: 900) : CGSize(width: 320, height: 200)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let time = CMTime(value: metadata.position, timescale: CMTimeScale(NLETime.scale))
        return try? await generator.image(at: time).image
    }
}

extension GraphiteModel {
    func refresh(playback: Playback) async {
        guard !Task.isCancelled else { return }
        guard !previewsHidden else {
            recent = []
            review = nil
            return
        }
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let saved = playback.homeReview
        if let saved {
            let count = "\(saved.reviewed) of \(saved.total) videos reviewed"
            review = HomeItem(url: saved.folder, title: saved.folder.lastPathComponent,
                              detail: saved.finished ? "Pass finished · " + count : count,
                              progress: min(1, Double(saved.reviewed) / Double(max(1, saved.total))))
        } else { review = nil }
        let urls = await HomeHistory.recent(store)
        guard !Task.isCancelled, !previewsHidden else { return }
        recent = urls.map { HomeItem(url: $0, title: $0.deletingPathExtension().lastPathComponent, detail: "") }
        // Avoid starting decoders for Finder opens or immediately dismissed Home.
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        if let saved, let identity = saved.identity, !identity.hasPrefix("pair:"),
           let cg = await HomeHistory.image(.init(video: saved.file, identity: identity), hero: true),
           !Task.isCancelled, !previewsHidden {
            review?.image = NSImage(cgImage: cg, size: .zero)
        }
        // Keep the normal Home launch budget. Only Studio displays a fourth poster.
        for (index, url) in urls.prefix(3).enumerated() {
            guard !Task.isCancelled, !previewsHidden else { return }
            await loadPoster(url, at: index, store: store)
        }
    }

    private func loadPoster(_ url: URL, at index: Int, store: NLEDocumentStore) async {
        let info = await HomeHistory.inspect(url, store: store)
        guard !Task.isCancelled, !previewsHidden, recent.indices.contains(index), recent[index].url == url else { return }
        let dates = DateFormatter()
        dates.doesRelativeDateFormatting = true
        dates.dateStyle = .medium
        dates.timeStyle = .none
        recent[index] = HomeItem(url: url, title: recent[index].title, detail: info.description ?? "",
                                 modified: info.date.map(dates.string(from:)), resumeAction: info.resumeAction)
        if let cg = await HomeHistory.image(info, hero: index == 0),
           !Task.isCancelled, !previewsHidden, recent.indices.contains(index), recent[index].url == url {
            recent[index].image = NSImage(cgImage: cg, size: .zero)
        }
    }

    // Only request the additional card while Studio is visible. The URL changes
    // to nil as soon as the user hides history, opens a file or leaves Studio.
    var studioPoster: URL? {
        guard section == .studio, !previewsHidden, !busy, recent.count >= 4,
              recent[3].image == nil else { return nil }
        return recent[3].url
    }

    func loadStudioPoster() async {
        guard let url = studioPoster else { return }
        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        guard !Task.isCancelled, studioPoster == url else { return }
        await loadPoster(url, at: 3, store: NLEDocumentStore(directory: ReviewStore.storageDirectory))
    }

    func clearPreviews() {
        recent = []
        review = nil
        resumeTitle = nil
    }
}

struct HomePresentation: View {
    @ObservedObject var model: GraphiteModel
    @ObservedObject var playback: Playback
    @AppStorage("resumeFolder") private var rememberReview = false
    @AppStorage("homeHidePreviews") private var hidePreviews = false
    let targeted: Bool
    let perform: (HomeAction) -> Void

    private struct Refresh: Equatable {
        let hidden: Bool
        let remember: Bool
        let id: UUID
    }

    var body: some View {
        VStack(spacing: 0) {
            GraphiteHome(model: model, targeted: targeted, perform: perform)
            if playback.canUndoTrash {
                Button(playback.undoTitle, action: playback.undoTrash)
                    .buttonStyle(.borderless).padding(.vertical, 4)
            }
        }
        .background(EditSurfaceStyle.base)
        .environment(\.colorScheme, .dark)
        .onChange(of: hidePreviews, initial: true) {
            if model.previewsHidden != hidePreviews { model.previewsHidden = hidePreviews }
        }
        .onChange(of: playback.openingFromHome, initial: true) { model.busy = playback.openingFromHome }
        .onReceive(NotificationCenter.default.publisher(for: .studioDeliveryChanged)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)) { _ in
            if !model.previewsHidden && playback.homePresented { model.refreshID = UUID() }
        }
        .task(id: Refresh(hidden: model.previewsHidden, remember: rememberReview,
                          id: model.refreshID)) {
            model.resumeTitle = playback.homePresented ? playback.activeFile?.lastPathComponent ?? "" : nil
            await model.refresh(playback: playback)
        }
        .task(id: model.studioPoster) { await model.loadStudioPoster() }
        .sheet(isPresented: $model.showManager) {
            ProjectManager(store: NLEDocumentStore(directory: ReviewStore.storageDirectory),
                           newProject: { perform(.newProject) }, openProject: { perform(.openProject) }) {
                playback.beginProject($0)
            }.guideSection("projects-organize-and-verify-projects")
        }
        .onDisappear { model.clearPreviews() }
    }
}
