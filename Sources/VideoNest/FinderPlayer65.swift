// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct FinderPlayer65: View {
    // Limit choices to playback containers, never a parent type like public.movie.
    // Group extensions by the actual UTType on this Mac, including dynamic types.
    static let video = ["mp4","m4v","mov","qt","avi","mkv","webm","wmv","asf","mpg","mpeg",
                        "vob","ts","mts","m2ts","mpegts","3gp","3g2","divx","insv"]
    static let groups: [String] = {
        var seen = Set<UTType>()
        return video.compactMap { ext in
            guard let t = UTType(filenameExtension:ext), seen.insert(t).inserted else { return nil }
            return video.filter { UTType(filenameExtension:$0) == t }.joined(separator:" / ")
        }
    }()
    static func type(for group:String) -> UTType? {
        guard groups.contains(group), let ext = group.split(separator:" ").first,
              let t = UTType(filenameExtension:String(ext)), !t.conforms(to:.audio),
              t != .item, t != .data, t != .content, t != .audiovisualContent, t != .movie, t != .video,
              MediaQueue.audioExtensions.allSatisfy({ UTType(filenameExtension:$0) != t }) else { return nil }
        return t
    }
    static func canChange(_ bundle:URL) -> Bool {
        bundle.resolvingSymlinksInPath().path == "/Applications/VideoNest.app" &&
        Bundle(url:bundle)?.bundleIdentifier == Bundle.main.bundleIdentifier &&
        Bundle(url:bundle)?.object(forInfoDictionaryKey:"CFBundleVersion") as? String == Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String
    }

    @State private var selection = groups.first ?? ""
    @State private var current: URL?
    @State private var busy = false
    @State private var message = ""
    private let app = Bundle.main.bundleURL
    private func refresh() {
        current = Self.type(for:selection).flatMap { NSWorkspace.shared.urlForApplication(toOpen:$0) }
    }
    // Launch Services may finish the request before the updated handler is visible.
    static func confirmedHandler(for app: URL, cancelled: Bool, lookup: () -> URL?) async -> URL? {
        var result = lookup()
        if cancelled { return result }
        for delay in [120, 300, 650, 950] where result?.path != app.path {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { break }
            result = lookup()
        }
        return result
    }

    private func apply() {
        guard !busy, Self.canChange(app), let type = Self.type(for:selection) else { return }
        busy = true
        message = ""
        NSWorkspace.shared.setDefaultApplication(at:app,toOpen:type) { error in
            let cancelled = (error as NSError?)?.code == NSUserCancelledError ||
                ((error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == -128
            Task { @MainActor in
                current = await Self.confirmedHandler(for: app, cancelled: cancelled) {
                    NSWorkspace.shared.urlForApplication(toOpen: type)
                }
                busy = false
                if current?.path != app.path {
                    message = cancelled ? "Default unchanged." : "Default not confirmed. Check Finder → Get Info → Open with."
                }
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                Picker("File type",selection:$selection) {
                    ForEach(Self.groups,id:\.self) { Text($0.uppercased()).tag($0) }
                }.labelsHidden().frame(width:135).disabled(busy)
                Text(current?.deletingPathExtension().lastPathComponent ?? "No default")
                    .lineLimit(1).truncationMode(.middle).help(current?.path ?? "No default")
                Spacer(minLength:0)
                if current?.path == app.path {
                    Label("Default",systemImage:"checkmark.circle").foregroundStyle(EditSurfaceStyle.accent)
                } else {
                    Button(busy ? "Waiting…" : "Use VideoNest") { apply() }
                        .disabled(busy || !Self.canChange(app) || Self.type(for:selection) == nil)
                }
            }
            if !Self.canChange(app) || !message.isEmpty {
                Text(!Self.canChange(app) ? "Open VideoNest from Applications to change the default." : message)
                    .font(.callout).foregroundStyle(EditSurfaceStyle.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
        .onChange(of:selection,initial:true) { message = ""; refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }
}
