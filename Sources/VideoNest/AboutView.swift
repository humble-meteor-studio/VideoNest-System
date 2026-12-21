// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

@MainActor
final class VideoNestAboutWindow: NSWindowController, NSWindowDelegate {
    private var idealHeight: CGFloat = 405
    private let state = AboutState()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 436, height: 405),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "About VideoNest"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let host = NSHostingView(rootView: AboutViewport(state: state) { [weak self] height in
            self?.idealHeight = ceil(height)
            self?.fit()
        }.guideSection("settings-check-your-version-and-licenses"))
        host.sizingOptions = []
        host.safeAreaRegions = []
        window.contentView = host
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Preserve the top edge when possible. A short display scrolls instead of clipping the links.
    private func fit() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        var frame = window.frame
        let top = min(bounds.maxY, frame.maxY)
        frame.size.height = min(idealHeight, bounds.height)
        frame.origin.y = max(bounds.minY, top - frame.height)
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    func windowDidChangeScreen(_ notification: Notification) { fit() }
    func windowDidBecomeKey(_ notification: Notification) { fit() }
    func windowWillClose(_ notification: Notification) { state.expanded = false }
}

private final class AboutState: ObservableObject {
    @Published var expanded = false
}

private struct AboutViewport: View {
    @ObservedObject var state: AboutState
    let resize: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            VideoNestAboutView(state: state)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(EditSurfaceStyle.panel)
    }
}

private enum AboutDocument: String, CaseIterable {
    case app = "VideoNest-GPL.txt"
    case decoder = "FFmpeg-LGPL-2.1.txt"
    case notices = "Notices.md"

    var title: String {
        switch self {
        case .app: "VideoNest License"
        case .decoder: "Playback & FFmpeg"
        case .notices: "Third-Party Notices"
        }
    }

    var symbol: String {
        switch self {
        case .app: "doc.text"
        case .decoder: "film"
        case .notices: "square.3.layers.3d"
        }
    }
}

struct VideoNestAboutView: View {
    @ObservedObject fileprivate var state: AboutState
    @State private var failedDocument: AboutDocument?
    @Environment(\.colorSchemeContrast) private var contrast
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    private let channel = Bundle.main.object(forInfoDictionaryKey: "VideoNestReleaseChannel") as? String
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    private let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
    private let picture = Bundle.main.url(forResource: "cinema-skargard", withExtension: "jpg")
        .flatMap { NSImage(contentsOf: $0) }

    init() { self.init(state: AboutState()) }
    fileprivate init(state: AboutState) { self.state = state }

    private var banner: some View {
        ZStack(alignment: .top) {
            if let picture {
                Image(nsImage: picture)
                    .resizable().scaledToFill()
                    .frame(width: 436, height: 154)
                    .clipped()
                    .overlay(LinearGradient(stops: [
                        .init(color: EditSurfaceStyle.panel.opacity(0), location: 0.62),
                        .init(color: EditSurfaceStyle.panel, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
            }
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit()
                .frame(width: 94, height: 94)
                .shadow(color: .black.opacity(0.26), radius: 8, y: 5)
                .padding(.top, 92)
        }
        .accessibilityHidden(true)
    }

    private var metadata: some View {
        let label = Text(verbatim: ["Version " + version, channel].compactMap { $0 }.joined(separator: " "))
            .fontWeight(.medium).foregroundStyle(EditSurfaceStyle.accent)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) {
                label
                if let build {
                    Rectangle().fill(Color.primary.opacity(0.24)).frame(width: 1, height: 10)
                    Text(verbatim: "Build " + build)
                }
            }
            .fixedSize()
            VStack(spacing: 3) {
                label
                if let build { Text(verbatim: "Build " + build) }
            }
        }
        .font(EditSurfaceStyle.metadata.monospacedDigit())
        .foregroundStyle(EditSurfaceStyle.aboutMetadata)
        .textSelection(.enabled)
        .padding(.horizontal, 24)
    }

    private func open(_ document: AboutDocument) {
        guard let file = Bundle.main.url(forResource: document.rawValue, withExtension: nil, subdirectory: "Licenses"),
              FileManager.default.isReadableFile(atPath: file.path),
              NSWorkspace.shared.open(file) else {
            failedDocument = document
            return
        }
    }

    private var licenses: some View {
        VStack(spacing: 0) {
            Button {
                state.expanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "book").frame(width: 16)
                    Text("Licenses & Notices").font(EditSurfaceStyle.command)
                    Spacer(minLength: 4)
                    Text("GPL-3.0-or-later").font(.system(size: 11.5))
                        .foregroundStyle(EditSurfaceStyle.aboutMetadata)
                    Image(systemName: state.expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(EditSurfaceStyle.aboutMetadata)
                }
                .foregroundStyle(state.expanded ? EditSurfaceStyle.accent : EditSurfaceStyle.aboutTitle)
                .padding(.horizontal, 13).frame(minHeight: 42)
                .background(EditSurfaceStyle.aboutDisclosure, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(contrast == .increased ? 0.7 : 0.08)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("l", modifiers: .command)
            .help("Show or hide license documents (⌘L)")
            .accessibilityLabel("Licenses & Notices")
            .accessibilityValue(state.expanded ? "Expanded, GPL-3.0-or-later" : "Collapsed, GPL-3.0-or-later")
            .accessibilityHint("Show or hide license documents")
            .accessibilityIdentifier("about.disclosure")

            if state.expanded {
                ForEach(AboutDocument.allCases, id: \.self) { document in
                    Button { open(document) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: document.symbol).frame(width: 16)
                            Text(verbatim: document.title)
                                .foregroundStyle(EditSurfaceStyle.aboutTitle)
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.system(size: 11))
                        }
                        .font(EditSurfaceStyle.command)
                        .foregroundStyle(EditSurfaceStyle.aboutMetadata)
                        .padding(.horizontal, 13).frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: document.title))
                    .accessibilityHint("Open the local document")
                    .accessibilityIdentifier("about." + document.rawValue)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("You may share and modify VideoNest under GNU GPL version 3 or later. No warranty.")
                    Text("VideoNest uses AVFoundation and FFmpeg libraries © the FFmpeg developers, licensed under LGPL 2.1 or later.")
                }
                .font(EditSurfaceStyle.metadata)
                .foregroundStyle(EditSurfaceStyle.aboutMetadata)
                .textSelection(.enabled)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 12)
            }
        }
        .padding(.horizontal, 24)
        .alert("Couldn’t open document", isPresented: Binding(
            get: { failedDocument != nil }, set: { if !$0 { failedDocument = nil } }
        ), presenting: failedDocument) { _ in
            Button("OK", role: .cancel) {}
        } message: { document in
            Text("Check that \(document.rawValue) is in VideoNest’s Licenses folder and that an app is available to open it.")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            banner
            Text("VideoNest").font(.system(size: 34, weight: .semibold))
                .foregroundStyle(EditSurfaceStyle.aboutTitle)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 6)
            metadata.padding(.top, 7)
            Text("Video playback, media management & multitrack editing")
                .font(.system(size: 13)).foregroundStyle(EditSurfaceStyle.aboutSubtitle)
                .padding(.horizontal, 16).padding(.top, 14)
            licenses.padding(.top, 21)
            Text(verbatim: copyright ?? "Humble Meteor Studio")
                .font(.system(size: 11.5)).foregroundStyle(EditSurfaceStyle.aboutMetadata)
                .textSelection(.enabled)
                .padding(.horizontal, 16).padding(.top, 17).padding(.bottom, 20)
        }
        .multilineTextAlignment(.center)
        .frame(width: 436)
        .fixedSize(horizontal: false, vertical: true)
        .background(EditSurfaceStyle.panel)
    }
}
