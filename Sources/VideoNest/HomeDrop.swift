// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The same plan describes the drag, any explicit choice and the final dispatch.
/// Inspect file kinds only. A drag never starts a decoder or an archive scan.
struct HomeDropPlan: Equatable {
    enum Action: Equatable {
        case project(URL), play([URL]), setup([URL]), quickEdit(URL), review(URL), duplicates(URL)

        var title: String {
            switch self {
            case .project(let url): return "Open \(url.lastPathComponent)"
            case .play(let urls):
                let video = urls.allSatisfy { !$0.hasDirectoryPath && !MediaQueue.isAudio($0) }
                if video { return "Play \(urls.count) Video" + (urls.count == 1 ? "" : "s") }
                return "Open \(urls.count) Item" + (urls.count == 1 ? "" : "s") + " in Watch"
            case .setup(let urls): return "Create Project with \(urls.count) Video" + (urls.count == 1 ? "" : "s") + "…"
            case .quickEdit: return "Quick Edit 1 Video"
            case .review: return "Review 1 Folder"
            case .duplicates: return "Check 1 Folder for Duplicates"
            }
        }
    }

    let actions: [Action]
    let rejected: [URL]
    let reason: String

    init(_ files: [URL], section: HomeSection?) {
        var seen = Set<URL>(), refused = [URL](), regular = [URL](), projects = [URL]()
        let target = section ?? .watch
        for url in files {
            guard url.isFileURL, seen.insert(url.standardizedFileURL).inserted else { refused.append(url); continue }
            let ext = url.pathExtension.lowercased()
            if !url.hasDirectoryPath && ext == EditProject.ext { projects.append(url); continue }
            let ok: Bool
            switch target {
            case .studio: ok = !url.hasDirectoryPath && MediaQueue.videoExtensions.contains(ext)
            case .quickEdit: ok = EditMedia.accepts(url)
            case .cleanUp, .review: ok = url.hasDirectoryPath
            case .watch: ok = url.hasDirectoryPath || MediaQueue.supportedExtensions.contains(ext) || MediaQueue.isCamera(url)
            }
            if ok { regular.append(url) } else { refused.append(url) }
        }
        var options = [Action]()
        if projects.count == 1 { options.append(.project(projects[0])) }
        else { refused += projects }
        if !regular.isEmpty {
            switch target {
            case .watch: options.append(.play(regular))
            case .studio: options.append(.setup(regular))
            case .quickEdit, .cleanUp, .review:
                if regular.count == 1 {
                    let file = regular[0]
                    options.append(target == .quickEdit ? .quickEdit(file) : target == .review ? .review(file) : .duplicates(file))
                } else { refused += regular }
            }
        }
        actions = options
        rejected = refused
        switch target {
        case .watch: reason = "Drop videos, audio, folders or one project."
        case .studio: reason = "Drop videos for a new project or one .vnedit project."
        case .quickEdit: reason = "Drop one supported video for Quick Edit, or choose Watch to open a list."
        case .review, .cleanUp: reason = "Drop one folder or one project."
        }
    }

    var preview: String {
        let title = actions.isEmpty ? "0 accepted · " + reason : actions.map(\.title).joined(separator: " or ")
        return rejected.isEmpty ? title : title + " · \(rejected.count) incompatible"
    }

    var explanation: String {
        if rejected.isEmpty { return "Choose one action. Other items will stay in place." }
        return "Cannot include \(rejected.count) item(s) · " + rejected.prefix(5).map(\.lastPathComponent).joined(separator: ", ")
            + (rejected.count > 5 ? " …" : "") + "\n" + reason
    }

    @MainActor static func dragPreview(in section: HomeSection?) -> String {
        let drag = NSPasteboard(name: .drag)
        let urls = drag.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.isEmpty ? "Drop to check local files" : HomeDropPlan(urls, section: section).preview
    }
}

extension Playback {
    private var canReceiveFiles: Bool {
        workspace == .player && !showsDuplicates && !fileOperation && !showsHealth && !showsSceneShelf &&
        !showsLibrary && !showsExportQueue && !showsInspector && projectSetup == nil && openError == nil && pendingDrop == nil
    }

    @discardableResult
    func receiveFiles(_ files: [URL], droppedIn section: HomeSection? = nil) -> Bool {
        guard !files.isEmpty, canReceiveFiles else { return false }
        let plan = HomeDropPlan(files, section: isHome ? section : nil)
        guard let action = plan.actions.first else { openError = plan.explanation; return false }
        if !plan.rejected.isEmpty || plan.actions.count > 1 {
            pendingDrop = plan
            return true
        }
        return performDrop(action)
    }

    @discardableResult
    func performDrop(_ action: HomeDropPlan.Action) -> Bool {
        guard canReceiveFiles else { return false }
        switch action {
        case .project(let url):
            guard canStartProject else { return false }
            beginProject(url)
        case .play(let urls): open(urls)
        case .setup(let urls):
            guard isHome, canStartProject else { return false }
            requestProject(dropped: urls)
        case .quickEdit(let url):
            guard isHome, canStartProject else { return false }
            openFromHome(url, action: .quickEdit)
        case .review(let folder), .duplicates(let folder):
            guard isHome else { return false }
            openFromHome(folder, action: action == .review(folder) ? .review : .duplicates)
        }
        return true
    }
}

struct HomeDropChoice: ViewModifier {
    @ObservedObject var playback: Playback
    func body(content: Content) -> some View {
        content.alert("Choose what to open", isPresented: Binding(
            get: { playback.pendingDrop != nil },
            set: { if !$0 { playback.pendingDrop = nil } }
        ), presenting: playback.pendingDrop) { plan in
            ForEach(plan.actions.indices, id: \.self) { i in
                Button(plan.actions[i].title) {
                    DispatchQueue.main.async { playback.performDrop(plan.actions[i]) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { plan in Text(plan.explanation) }
    }
}
