// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

@MainActor
final class VideoNestAboutWindow: NSWindowController {
    init() {
        let content = NSHostingController(rootView: VideoNestAboutView())
        let window = NSWindow(contentViewController: content)
        window.title = "About VideoNest System"
        window.styleMask = [.titled, .closable]
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

struct VideoNestAboutView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    private let channel = Bundle.main.object(forInfoDictionaryKey: "VideoNestReleaseChannel") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    private let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
    private let licenses = Bundle.main.resourceURL?.appendingPathComponent("Licenses", isDirectory: true)

    private var versionLabel: String {
        var label = "Version " + version
        if let channel { label += " " + channel }
        if let build { label += " (Build " + build + ")" }
        return label
    }

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                Text("VideoNest System").foregroundStyle(EditSurfaceStyle.text)
                    .font(.system(size: 30, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Video playback, 360° viewing & Quick Review").font(.callout)
                Text("Humble Meteor Studio")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(versionLabel)
                    .font(EditSurfaceStyle.clock)
                    .foregroundStyle(EditSurfaceStyle.secondary)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Open Source Software")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("You may share and modify VideoNest System under GNU GPL version 3 or later. No warranty.")
                    .foregroundStyle(.secondary)
                Button("Read the VideoNest License") {
                    if let licenses {
                        NSWorkspace.shared.open(licenses.appendingPathComponent("VideoNest-GPL.txt"))
                    }
                }
                Divider()
                Text("Playback")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("VideoNest uses AVFoundation and FFmpeg libraries © the FFmpeg developers, licensed under LGPL 2.1 or later.")
                    .foregroundStyle(.secondary)
                Button("Read the FFmpeg License") {
                    if let licenses { NSWorkspace.shared.open(licenses.appendingPathComponent("FFmpeg-LGPL-2.1.txt")) }
                }
                Button("Third-Party Notices") {
                    if let licenses { NSWorkspace.shared.open(licenses.appendingPathComponent("Notices.md")) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))

            if let copyright {
                Text(verbatim: copyright)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
        }
        .padding(24)
        .background(EditSurfaceStyle.panel)
        .frame(width: 392)
        .fixedSize(horizontal: false, vertical: true)
    }
}
