// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

@MainActor enum SettingsData65 {
    static func rows(_ playback: Playback) -> [Setting65] {
        let defaults = UserDefaults.standard
        return [
            Setting65("protect.current", .protection, "Before moving or deleting files", "Current projects",
                      "VideoNest checks open Studio projects, registered references and queued exports before moving originals. Unregistered projects need a folder below.",
                      keywords:"archive clean up trash duplicates", scope:"This profile") {
                Label("Always checked",systemImage:"shield.checkered").foregroundStyle(.secondary)
            },
            Setting65("protect.previous", .protection, "Before moving or deleting files", "Protect media used in older projects",
                      "Also check registered Studio projects and queued exports in earlier profiles, including 9.0, 10.0, 10.1 and 10.2 test profiles. Nothing is imported or changed in those profiles.",
                      keywords:"previous profiles legacy indexes", scope:"This Mac") {
                EarlierProfileControl65()
            },
            Setting65("protect.folders", .protection, "Other projects", "Project folders",
                      "Add folders containing Studio, Quick Edit or portable projects. Only files directly inside each folder are checked. Add subfolders separately and reconnect offline drives before cleanup.",
                      keywords:"additional project directories vnedit external disk", scope:"This profile", stacked:true) {
                ProtectedFolders65()
            },
            Setting65("storage.hidden", .storage, "Privacy", "Hide history on Home",
                      "Hide recent projects and review previews on Home, plus thumbnails in Project Manager. Your history stays saved.",
                      keywords:"recent projects thumbnails previews", scope:"This profile",
                      reset:{ defaults.set(false, forKey:"homeHidePreviews") },
                      isDefault:{ !defaults.bool(forKey:"homeHidePreviews") }) {
                HomePrivacy65()
            },
            Setting65("storage.usage", .storage, "Disk usage", "Cache and temporary files",
                      "Library and proxy sizes cover this profile. Temporary playback copies can include other VideoNest sessions on this Mac account. Refresh to measure again.",
                      keywords:"space disk storage cache proxy previews compatibility remux free", stacked:true) {
                DiskUsage65()
            },
            Setting65("storage.history", .storage, "Review data", "Folder history",
                      "Clear saved positions and filters for all folders and turn off Resume. Ratings and recent projects stay in place.",
                      keywords:"clear history reset review session", scope:"All folders") {
                ClearReviewData65(playback:playback,history:true)
            },
            Setting65("storage.ratings", .storage, "Review data", "Video ratings",
                      "Clear Keep, Review Again and Remove Later across all folders. This leaves your videos in place.",
                      keywords:"clear ratings remove marks", scope:"All folders") {
                ClearReviewData65(playback:playback,history:false)
            },
            Setting65("advanced.proxyLimit", .advanced, "Studio storage", "Preview proxy limit",
                      "Limit disk space for lightweight editing copies. Lowering the limit keeps existing copies. Wait for any proxy task to finish before changing it.",
                      keywords:"preview cache storage quota disk limit", scope:"This profile", recommended:"10 GiB",
                      reset:{ SequenceProxyController.shared.setLimit(NLEProxyCache.defaultLimit) },
                      isDefault:{ SequenceProxyController.shared.limit == NLEProxyCache.defaultLimit || SequenceProxyController.shared.activity != nil }) {
                ProxyLimit65()
            },
            Setting65("advanced.diagnostics", .advanced, "Troubleshooting", "System information",
                      "Copy these details when reporting a problem. The report excludes file names, paths, project data and hardware identifiers.",
                      keywords:"version build system macOS diagnostics support report clipboard decoder hardware", stacked:true) {
                Diagnostics65()
            }
        ]
    }
}

private struct HomePrivacy65: View {
    @AppStorage("homeHidePreviews") private var hidden = false
    var body: some View {
        Toggle("Hide history on Home", isOn:$hidden).labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl()
    }
}

private struct EarlierProfileControl65: View {
    @AppStorage(SequenceDependencies.legacyKey) private var previous = false
    @State private var confirm = false
    var body: some View {
        Toggle("Protect media used in older projects",isOn:Binding(
            get:{ previous }, set:{ value in
                if value { previous = true } else { confirm = true }
            }
        )).labelsHidden().toggleStyle(.switch).controlSize(.small).amberControl()
        .alert("Stop checking older projects?",isPresented:$confirm) {
            Button("Cancel",role:.cancel) {}
            Button("Stop Checking",role:.destructive) { previous = false }
        } message:{
            Text("Files used only in earlier profiles could be moved or deleted during cleanup. No files will change now.")
        }
    }
}

private struct ProtectedFolders65: View {
    @State private var folders = UserDefaults.standard.stringArray(forKey:SequenceDependencies.foldersKey) ?? []
    @State private var pending: String?
    @State private var unavailable = Set<String>()
    @State private var refresh = UUID()
    private func update(_ paths:[String]) {
        folders = paths
        UserDefaults.standard.set(paths,forKey:SequenceDependencies.foldersKey)
    }
    private func add() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = "Add Folders"
        guard picker.runModal() == .OK else { return }
        let paths = picker.urls.map { $0.resolvingSymlinksInPath().path }
        update(Set(folders + paths).sorted())
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            ForEach(folders,id:\.self) { path in
                HStack {
                    let missing = unavailable.contains(path)
                    Image(systemName:missing ? "exclamationmark.triangle" : "folder")
                        .foregroundStyle(missing ? Color.orange : Color.secondary)
                    VStack(alignment:.leading) {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        if missing { Text("Unavailable · reconnect before cleanup").font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                    Button("Stop Checking…") { pending = path }
                }
            }
            HStack {
                Button("Add Project Folders…",action:add)
                if !folders.isEmpty { Button("Check Access") { refresh = UUID() } }
            }
        }
        .task(id:folders) { refresh = UUID() }
        .task(id:refresh) {
            let paths = folders
            let problem = await Self.inaccessible(paths)
            if !Task.isCancelled { unavailable = problem }
        }
        .alert("Stop checking this folder?",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),
               presenting:pending) { path in
            Button("Cancel",role:.cancel) {}
            Button("Stop Checking",role:.destructive) { update(folders.filter { $0 != path }) }
        } message:{ path in
            Text("Projects in \(path) may lose protection during cleanup. This does not move or delete files.")
        }
    }
    @concurrent static func inaccessible(_ paths:[String]) async -> Set<String> {
        var unavailable = Set<String>()
        for path in paths {
            guard !Task.isCancelled else { break }
            var st = stat()
            if lstat(path,&st) != 0 || st.st_mode & S_IFMT != S_IFDIR || access(path,R_OK | X_OK) != 0 {
                unavailable.insert(path)
            }
        }
        return unavailable
    }
}

private struct ClearReviewData65: View {
    let playback: Playback
    let history: Bool
    @State private var confirm = false
    private var title: String { history ? "Clear History" : "Clear Ratings" }
    var body: some View {
        Button(title + "…") { confirm = true }
            .alert(history ? "Clear folder history for all folders?" : "Clear ratings for all folders?",isPresented:$confirm) {
                Button("Cancel", role:.cancel) {}
                Button(title,role:.destructive) {
                    if history {
                        playback.reviews.clearHistory { UserDefaults.standard.set(false,forKey:"resumeFolder") }
                    } else { playback.clearRatings() }
                }
            } message:{
                Text(history
                     ? "Saved folder positions and filters will be lost. Resume will turn off. Videos, ratings and projects stay unchanged."
                     : "All review ratings in this profile will be lost. This cannot be undone. Videos and projects stay unchanged.")
            }
    }
}

private struct DiskUsage65: View {
    @State private var request = UUID()
    @State private var stats: SettingsStorage65?
    private func value(_ bytes:Int64?) -> String {
        guard let bytes else { return "Unavailable" }
        return bytes == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            if let stats {
                LabeledContent("Library index and thumbnails",value:value(stats.library))
                LabeledContent("Preview proxies",value:value(stats.proxies))
                LabeledContent("Temporary playback copies",value:value(stats.playback))
                Divider()
                LabeledContent("Free on the temporary drive",value:value(stats.free))
                Button("Refresh",systemImage:"arrow.clockwise") { request = UUID() }
            } else { ProgressView("Measuring disk usage…").controlSize(.small) }
        }
        .monospacedDigit()
        .task(id:request) {
            stats = nil
            let result = try? await SettingsStorage65.measure()
            if !Task.isCancelled { stats = result }
        }
    }
}

private struct ProxyLimit65: View {
    @ObservedObject private var worker = SequenceProxyController.shared
    @State private var failed = false
    var body: some View {
        VStack(alignment:.trailing,spacing:4) {
            Stepper("\(worker.limit) GiB",value:Binding(get:{ worker.limit },set:{ value in
                worker.setLimit(value)
                failed = worker.limit != value
            }),in:1...1024).monospacedDigit().disabled(worker.activity != nil)
            if let activity = worker.activity {
                Text(activity).font(.caption).foregroundStyle(.secondary)
            } else if failed {
                Text("Could not save this limit.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

private struct Diagnostics65: View {
    @State private var report = ""
    @State private var status = ""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text(report).textSelection(.enabled).font(.system(.callout, design:.monospaced))
            HStack {
                Button("Copy Details", systemImage:"doc.on.doc") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    status = board.setString(report,forType:.string) ? "Copied" : "Could not copy"
                }.disabled(report.isEmpty)
                Text(status).foregroundStyle(.secondary)
            }
        }
        .task {
            let bundle = Bundle.main
            let version = bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
            let build = bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "—"
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let tool = bundle.bundleURL.appending(path:"Contents/Helpers/AVIDecoder")
            let helper = FileManager.default.isExecutableFile(atPath:tool.path) ? "Installed" : "Unavailable"
            report = ["VideoNest \(version) (\(build))", "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                      "Playback engine · AVFoundation", "AVI helper · \(helper)"].joined(separator:"\n")
        }
    }
}
