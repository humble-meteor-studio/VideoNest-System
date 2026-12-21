// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The project browser shares Home's existing metadata and privacy boundary.
/// Hover animates the in-memory poster only. It never opens a file or starts a player.
struct StudioLanding81: View {
    @ObservedObject var model: GraphiteModel
    let layout: HomeLayout
    let size: CGSize
    let motionAllowed: Bool
    let perform: (HomeAction) -> Void

    private var projects: [HomeItem] { model.previewsHidden ? [] : model.recent }
    private var inset: CGFloat { layout.small ? 8 : layout.inset * 1.25 }
    private var headerHeight: CGFloat { layout.small ? 26 : 34 * layout.scale }
    private var compact: Bool { layout.small || size.width < 535 }
    private var scale: CGFloat { layout.scale }

    var body: some View {
        let row = Array(projects.dropFirst().prefix(3))
        let usable = max(0, size.width - 2 * inset)
        let cardWidth = max(0, (usable - 2 * layout.gap) / 3)
        let picture = min(cardWidth * 9 / 16, max(36, size.height * 0.235))
        let rowHeight = layout.headerHeight + layout.gap + picture + (layout.small ? 20 : 37 * scale)
        let space = size.height - 2 * inset - headerHeight - layout.gap
        let showRow = !row.isEmpty && space - rowHeight - layout.gap >= (layout.small ? 80 : 112)
        let height = max(layout.small ? 84 : 112, space - (showRow ? rowHeight + layout.gap : 0))
        VStack(alignment: .leading, spacing: layout.gap) {
            header.frame(height: headerHeight)
            if let project = projects.first {
                cover(project, height: height).id(project.id)
            } else {
                StudioDemo82(height: height, compact: compact, motionAllowed: motionAllowed, perform: perform)
                    .frame(width: usable, height: height)
            }
            if showRow {
                VStack(alignment: .leading, spacing: layout.gap) {
                    Text("Recent Projects")
                        .font(.system(size: 17 * scale, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                        .frame(height: layout.headerHeight)
                    HStack(alignment: .top, spacing: layout.gap) {
                        ForEach(row) { item in
                            card(item, height: picture)
                                .frame(width: cardWidth)
                        }
                    }
                }
            }
        }
        .frame(width: usable, alignment: .leading)
        .padding(inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: compact ? 6 : layout.gap) {
            if size.width >= 395 {
                Text("Studio")
                    .font(.system(size: compact ? 19 : 27 * scale, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            Button(compact ? "Projects…" : "Project Manager…") { model.showManager = true }
                .accessibilityLabel("Project Manager")
            Menu("Templates") {
                Button("Browse Project Presets…") { perform(.browsePresets) }
                Button("Use Layout from Project…") { perform(.template) }
            }
            .fixedSize()
            if model.previewsHidden || !projects.isEmpty {
                let title = model.previewsHidden ? "Show history" : "Hide history"
                Button { model.previewsHidden.toggle() } label: {
                    Image(systemName: model.previewsHidden ? "eye.slash" : "eye")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .help(title)
            }
            Menu {
                if let latest = projects.first {
                    Menu("All recent projects") {
                        ForEach(projects) { item in
                            Button(item.title) { perform(.project(item.url)) }
                        }
                    }
                    forget(latest)
                    Button("Clear Recent Projects") { perform(.clearRecent) }
                    Divider()
                }
                Button("Recover Edit…") { perform(.recover) }
                Button("Scene Collection…") { perform(.scenes) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More options")
            .help("More options")
        }
        .controlSize(compact ? .regular : .large)
        .lineLimit(1)
    }

    private func cover(_ item: HomeItem, height: CGFloat) -> some View {
        let title = item.title
        let subtitle = details(item)
        let resume = item.resumeAction ?? "Resume Project"
        let dense = height < 158 || layout.small
        return Button {
            perform(.project(item.url))
        } label: {
            StudioPoster81(image: item.image,
                           motionAllowed: motionAllowed, radius: 10) {
                LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [.black.opacity(0.51), .clear], startPoint: .leading, endPoint: .trailing)
                VStack(alignment: .leading, spacing: dense ? 4 : 7 * scale) {
                    if !dense {
                        Text("LAST PROJECT")
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .tracking(1.2)
                    }
                    Text(title)
                        .font(.system(size: dense ? 16 : 24 * scale, weight: .bold))
                        .truncationMode(.middle)
                        .minimumScaleFactor(0.85)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: dense ? 11 : 12 * scale))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill").foregroundStyle(EditSurfaceStyle.overlayAccent)
                        Text(resume)
                    }
                    .font(.system(size: dense ? 12 : 14 * scale, weight: .medium))
                }
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(dense ? 10 : 20 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .frame(height: height)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(resume)
        .accessibilityValue([title, subtitle].joined(separator: " "))
        .contextMenu { forget(item) }
    }

    private func card(_ item: HomeItem, height: CGFloat) -> some View {
        Button { perform(.project(item.url)) } label: {
            VStack(alignment: .leading, spacing: 3) {
                StudioPoster81(image: item.image, motionAllowed: motionAllowed, radius: 7) {
                    EmptyView()
                }
                .frame(height: height)
                Text(item.title).font(.system(size: 13 * scale, weight: .medium))
                if !layout.small {
                    Text(details(item)).font(.system(size: 11 * scale)).foregroundStyle(EditSurfaceStyle.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { forget(item) }
        .help([item.url.path, details(item)].joined(separator: "\n"))
    }

    private func details(_ item: HomeItem) -> String {
        [item.detail, item.modified ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func forget(_ item: HomeItem) -> some View {
        Button("Remove from Recent Projects") { perform(.forget(item.url)) }
    }
}

private struct StudioPoster81<Overlay: View>: View {
    let image: NSImage?
    let motionAllowed: Bool
    let radius: CGFloat
    @ViewBuilder let overlay: () -> Overlay
    @State private var hovering = false

    var body: some View {
        let zoom = hovering && motionAllowed
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        EditSurfaceStyle.monitor
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(zoom ? 1.055 : 1)
                        .animation(motionAllowed ? .easeInOut(duration: zoom ? 1.3 : 0.24) : nil, value: zoom)
                } else {
                    Image(systemName: "film")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }
            .overlay(alignment: .bottomLeading, content: overlay)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(hovering ? EditSurfaceStyle.overlayAccent.opacity(0.85) : .white.opacity(0.1))
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
