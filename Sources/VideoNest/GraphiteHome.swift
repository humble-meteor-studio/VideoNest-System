// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The home view only presents state. All file actions go through the same
/// dispatcher as the menu and keyboard shortcuts.
struct GraphiteHome: View {
    @ObservedObject var model: GraphiteModel
    let targeted: Bool
    let perform: (HomeAction) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let layout = HomeLayout(proxy.size)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    sidebar(layout)
                    Divider()
                    VStack(spacing: 0) {
                        if let title = model.resumeTitle {
                            Button { perform(.back) } label: {
                                Label("Back to Player", systemImage: "chevron.left")
                                if !model.previewsHidden {
                                    Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(EditSurfaceStyle.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, layout.inset)
                            .frame(height: layout.small ? 30 : 36)
                            Divider()
                        }
                        GeometryReader { pane in
                            contents(layout, size: pane.size)
                        }
                    }
                }
                Divider()
                footer(layout)
            }
            .font(.system(size: 14 * layout.scale))
            .foregroundStyle(EditSurfaceStyle.text)
            .background(EditSurfaceStyle.base)
            .disabled(model.busy)
            .accessibilityHidden(model.busy)
            .overlay {
                if model.busy {
                    Color.black.opacity(0.35).accessibilityHidden(true)
                    VStack(spacing: 12) {
                        ProgressView("Opening…")
                        Button("Cancel") { perform(.cancelOpen) }
                    }
                    .padding(20)
                    .background(EditSurfaceStyle.panel, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .modifier(EditSystemAppearance())
    }

    private func sidebar(_ layout: HomeLayout) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: layout.small ? 5 : 10) {
                if !layout.small {
                    Image(systemName: "play.rectangle.on.rectangle")
                        .font(.system(size: 23 * layout.scale, weight: .light))
                        .accessibilityHidden(true)
                }
                Text("VideoNest").lineLimit(1).minimumScaleFactor(0.8)
                    .font(.system(size: 16 * layout.scale, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { perform(.settings) } label: {
                    Image(systemName: "gearshape").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(EditSurfaceStyle.secondary)
                .accessibilityLabel("Settings")
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, layout.small ? 8 : layout.inset + 3)
            .frame(height: layout.small ? 38 : 74 * layout.scale)

            ForEach(HomeSection.allCases, id: \.self) { section in
                let selected = model.section == section
                Button {
                    model.section = section
                } label: {
                    HStack(spacing: layout.small ? 8 : 16 * layout.scale) {
                        symbol(section, size: layout.small ? 15 : 21 * layout.scale)
                            .frame(width: layout.small ? 17 : 26 * layout.scale)
                            .foregroundStyle(selected ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.title)
                                .font(.system(size: layout.small ? 12 : 15 * layout.scale, weight: .semibold))
                            if !layout.small {
                                Text(section.subtitle).font(.system(size: 12 * layout.scale)).foregroundStyle(EditSurfaceStyle.secondary)
                            }
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, layout.small ? 7 : layout.inset)
                    .frame(height: layout.rowHeight)
                    .overlay(alignment: .leading) {
                        if selected { Capsule().fill(EditSurfaceStyle.accent).frame(width: 3).padding(.vertical, 6) }
                    }
                    .background(EditSurfaceStyle.accent.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.title)
                .accessibilityHint(section.subtitle)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(section.subtitle)
                .padding(.horizontal, layout.small ? 5 : layout.inset)
                .padding(.vertical, layout.small ? 1 : 5 * layout.scale)
            }
            Spacer(minLength: 0)
        }
        .frame(width: layout.sidebar)
        .background(EditSurfaceStyle.panel)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: model.section)
    }

    private func footer(_ layout: HomeLayout) -> some View {
        HStack(spacing: layout.small ? 6 : layout.inset) {
            shortcut("Open Files…", "film", .files, layout, primary: model.section == .watch)
            shortcut("Open Folder…", "folder", .folder, layout)
            shortcut("Open Project…", "doc", .openProject, layout)
            shortcut("New Project…", "plus", .newProject, layout, primary: model.section == .studio && firstProject == nil)
        }
        .padding(.horizontal, layout.inset)
        .padding(.vertical, layout.small ? 7 : 16 * layout.scale)
        .background(EditSurfaceStyle.nav)
    }

    private func shortcut(_ title: String, _ symbol: String, _ action: HomeAction,
                          _ layout: HomeLayout, primary: Bool = false) -> some View {
        Button {
            perform(action)
        } label: {
            HStack(spacing: 8) {
                if !layout.small {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(title).lineLimit(1)
            }
            .font(.system(size: layout.small ? 12 : 14 * layout.scale, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: layout.small ? 29 : 33 * layout.scale)
            .contentShape(Rectangle())
        }
        .amberPrimary(emphasized: primary, inset: false)
    }

    private var firstProject: HomeItem? {
        model.previewsHidden ? nil : model.recent.first
    }

    private var current: HomeItem? {
        guard !model.previewsHidden else { return nil }
        switch model.section {
        case .review: return model.review
        case .studio: return firstProject
        default: return nil
        }
    }

    private var others: [HomeItem] {
        guard !model.previewsHidden else { return [] }
        return model.section == .studio ? Array(model.recent.dropFirst()) : model.recent
    }

    private func contents(_ layout: HomeLayout, size: CGSize) -> some View {
        let inset = layout.inset
        let available = size.height - 2 * inset
        let history = model.previewsHidden || !model.recent.isEmpty || current != nil
        let height = available - (history ? layout.historyHeight(showItems: !others.isEmpty) + inset : 0)
        return ScrollView(.vertical) {
            VStack(spacing: inset) {
                Group {
                    if let item = current {
                        feature(item, layout)
                    } else {
                        landing(layout)
                    }
                }
                .frame(height: max(layout.small ? 104 : 164, height))
                .id(model.section)
                .transition(.opacity)
                if history {
                    recent(layout)
                }
            }
            .padding(inset)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: model.section)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private func symbol(_ section: HomeSection, size: CGFloat, hero: Bool = false) -> some View {
        if section == .studio {
            // A pair of staggered clips and the playhead, like the track area in Studio.
            Path { p in
                for origin in [CGPoint(x: 0, y: 0.23 * size), CGPoint(x: 0.28 * size, y: 0.57 * size)] {
                    p.addRoundedRect(in: CGRect(origin: origin, size: CGSize(width: 0.72 * size, height: 0.2 * size)),
                                     cornerSize: CGSize(width: 1, height: 1))
                }
                p.move(to: CGPoint(x: size / 2, y: 0))
                p.addLine(to: CGPoint(x: size / 2, y: size))
            }
            .stroke(lineWidth: size * 0.075)
            .frame(width: size, height: size)
        } else {
            Image(systemName: hero && section == .watch ? "tray.and.arrow.down" : section.symbol)
                .font(.system(size: size, weight: hero ? .light : .regular))
        }
    }

    @ViewBuilder private func landing(_ layout: HomeLayout) -> some View {
        if model.section == .watch {
            Button { perform(.files) } label: {
                message(layout).contentShape(Rectangle())
            }
            .buttonStyle(DropButtonStyle(targeted: targeted))
            .accessibilityLabel("Open files or drop videos, folders or projects here")
            .help("Open files (⌘O)")
        } else {
            message(layout)
        }
    }

    private struct DropButtonStyle: ButtonStyle {
        let targeted: Bool
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let active = hovered || targeted
            let shape = RoundedRectangle(cornerRadius: 10)
            configuration.label
                .background(shape.fill(EditSurfaceStyle.accent.opacity(configuration.isPressed ? 0.13 : (active ? 0.06 : 0))))
                .overlay {
                    shape.strokeBorder(active ? EditSurfaceStyle.accent : EditSurfaceStyle.icon.opacity(0.65),
                                       style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6, 5]))
                        .allowsHitTesting(false)
                }
                .onHover { hovered = $0 }
        }
    }

    private func message(_ layout: HomeLayout) -> some View {
        let section = model.section
        return VStack(spacing: layout.small ? 7 : 12 * layout.scale) {
            symbol(section, size: layout.small ? 25 : 43 * layout.scale, hero: true)
                .foregroundStyle(targeted ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
                .accessibilityHidden(true)
            Text(section.prompt)
                .font(.system(size: layout.small ? 14 : 18 * layout.scale, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if !layout.small || section == .watch {
                Text(section.explanation).foregroundStyle(EditSurfaceStyle.secondary)
            }
            Group {
                switch section {
                case .watch: EmptyView()
                case .studio:
                    HStack {
                        Button("Project Manager…") { model.showManager = true }
                        Button("From Template…") { perform(.template) }
                        options()
                    }
                case .cleanUp:
                    HStack {
                        Button("Find Duplicates…") { perform(.duplicates) }.amberPrimary()
                        Button("Video Health…") { perform(.health) }
                    }
                    Button("Archive Library…") { perform(.library) }
                        .buttonStyle(.plain).foregroundStyle(EditSurfaceStyle.icon).underline()
                case .review:
                    HStack {
                        Button("Choose Folder…") { perform(.startReview) }.amberPrimary()
                        Button("Scene Collection…") { perform(.scenes) }
                    }
                case .quickEdit:
                    Button("Choose Video…") { perform(.quickEdit) }.amberPrimary()
                }
            }
            .controlSize(layout.small ? .regular : .large)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, layout.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func feature(_ item: HomeItem, _ layout: HomeLayout) -> some View {
        let reviewing = model.section == .review
        return VStack(spacing: 0) {
            preview(item)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.system(size: layout.small ? 13 : 18 * layout.scale, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if !item.detail.isEmpty {
                        Text([item.detail, item.modified].compactMap { $0 }.joined(separator: " · ")).font(.system(size: layout.small ? 11 : 13 * layout.scale)).foregroundStyle(EditSurfaceStyle.secondary)
                    }
                    if let progress = item.progress {
                        ProgressView(value: progress, total: 1).tint(EditSurfaceStyle.accent)
                            .accessibilityLabel("Review progress")
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    perform(model.primaryAction)
                } label: {
                    if layout.small {
                        Text("Resume")
                    } else {
                        HStack(spacing: 7) {
                            if reviewing { Image(systemName: "play.fill") }
                            else { symbol(.studio, size: 15) }
                            Text(reviewing ? "Resume Review" : "Resume Project")
                        }
                    }
                }
                .accessibilityLabel(reviewing ? "Resume Review" : "Resume Project")
                .amberPrimary()
                .controlSize(layout.small ? .regular : .large)
                options()
            }
            .padding(layout.inset)
        }
        .background(EditSurfaceStyle.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            if !reviewing { forget(item) }
        }
    }

    private func options() -> some View {
        Menu {
            if model.section == .review {
                Button("Review Another Folder…") { perform(.startReview) }
                Button("Scene Collection…") { perform(.scenes) }
            } else {
                if let firstProject {
                    Button("New from Template…") { perform(.template) }
                    forget(firstProject)
                    Divider()
                }
                Button("Project Manager…") { model.showManager = true }
                Button("Recover Edit…") { perform(.recover) }
                Button("Scene Collection…") { perform(.scenes) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("More options")
        .help("More options")
    }

    private func preview(_ item: HomeItem) -> some View {
        Rectangle()
            .fill(EditSurfaceStyle.monitor)
            .overlay {
                if let image = item.image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").font(.title2).foregroundStyle(.white.opacity(0.75))
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func recent(_ layout: HomeLayout) -> some View {
        let items = others
        let privacy = model.previewsHidden ? "Show history" : "Hide history"
        return VStack(alignment: .leading, spacing: layout.gap) {
            HStack(spacing: 8) {
                if !items.isEmpty {
                    Text("Recent Projects")
                        .font(.system(size: layout.small ? 13 : 17 * layout.scale, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                if !model.previewsHidden && !model.recent.isEmpty {
                    Menu {
                        ForEach(model.recent) { item in
                            Button(item.title) { perform(.project(item.url)) }
                        }
                        Divider()
                        Button("Clear Recent Projects") { perform(.clearRecent) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("All recent projects")
                    .help("All recent projects")
                }
                Button {
                    model.previewsHidden.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.previewsHidden ? "eye.slash" : "eye")
                        if items.isEmpty { Text(privacy) }
                    }
                    .frame(minWidth: 24, minHeight: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(EditSurfaceStyle.secondary)
                .accessibilityLabel(privacy)
                .help(privacy)
            }
            .frame(height: layout.headerHeight)
            if !items.isEmpty {
                HStack(spacing: layout.inset) {
                    ForEach(items.prefix(2)) { item in
                        Button {
                            perform(.project(item.url))
                        } label: {
                            HStack(spacing: layout.gap) {
                                if !layout.small {
                                    preview(item)
                                        .frame(width: layout.thumbnailHeight * 1.80)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title).fontWeight(.semibold)
                                    Text([item.detail, item.modified].compactMap { $0 }.joined(separator: " · ")).font(.system(size: layout.small ? 11 : 12 * layout.scale)).foregroundStyle(EditSurfaceStyle.secondary)
                                }
                                .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .contextMenu { forget(item) }
                        .buttonStyle(.plain)
                        .help(item.url.path)
                    }
                }
                .frame(height: layout.thumbnailHeight)
            }
        }
    }

    private func forget(_ item: HomeItem) -> some View {
        Button("Remove from Recent Projects") { perform(.forget(item.url)) }
    }
}

extension GraphiteModel {
    var primaryAction: HomeAction {
        switch section {
        case .watch: .files
        case .cleanUp: .duplicates
        case .review: !previewsHidden && review != nil ? .resumeReview : .startReview
        case .quickEdit: .quickEdit
        case .studio: previewsHidden ? .newProject : (recent.first.map { HomeAction.project($0.url) } ?? .newProject)
        }
    }
}

private struct HomeLayout {
    let small: Bool
    let scale: CGFloat
    let sidebar: CGFloat
    let rowHeight: CGFloat

    init(_ size: CGSize) {
        small = size.width < 690 || size.height < 395
        scale = small ? 0.86 : min(1.25, max(0.88, min(size.width / 900, size.height / 540)))
        sidebar = small ? min(166, max(122, size.width * 0.25)) : min(305, max(186, size.width * 0.24))
        rowHeight = small ? min(44, max(29, (size.height - 98) / 5)) : 47 * scale
    }

    var inset: CGFloat { small ? 8 : 13 * scale }
    var gap: CGFloat { small ? 5 : 10 * scale }
    var headerHeight: CGFloat { max(24, 24 * scale) }
    var thumbnailHeight: CGFloat { small ? 38 : 65 * scale }

    func historyHeight(showItems: Bool) -> CGFloat {
        headerHeight + (showItems ? thumbnailHeight + gap : 0)
    }
}

private extension HomeSection {
    var title: String {
        switch self {
        case .watch: "Watch"
        case .cleanUp: "Clean Up"
        case .review: "Review"
        case .quickEdit: "Quick Edit"
        case .studio: "Studio"
        }
    }

    var subtitle: String {
        switch self {
        case .watch: "Play videos"
        case .cleanUp: "Find duplicates"
        case .review: "Rate footage"
        case .quickEdit: "Trim a clip"
        case .studio: "Multitrack editor"
        }
    }

    var symbol: String {
        switch self {
        case .watch: "play"
        case .cleanUp: "square.on.square"
        case .review: "checkmark.circle"
        case .quickEdit: "scissors"
        case .studio: "timeline.selection"
        }
    }

    var prompt: String {
        switch self {
        case .watch: "Drop videos, folders or projects here"
        case .cleanUp: "Clean up your archive"
        case .review: "Review a folder"
        case .quickEdit: "Edit one video"
        case .studio: "Create a multitrack project"
        }
    }

    var explanation: String {
        switch self {
        case .watch: "Or choose an action below."
        case .cleanUp: "Compare duplicates across subfolders or check a video for damage."
        case .review: "Keep whole videos or collect named intervals. Originals stay in place."
        case .quickEdit: "Trim and export a copy without changing the original."
        case .studio: "Drop videos to start a new project or open a saved project."
        }
    }
}
