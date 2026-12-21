// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension NLEProject {
    // Templates carry sequence geometry and track layout, never media references.
    func blankLayout() -> NLEProject {
        let list = sequences.map { sequence in
            NLESequence(name: sequence.name, settings: sequence.settings, tracks:
                sequence.tracks.map { NLETrack(name: $0.name, kind: $0.kind) })
        }
        let active = sequences.firstIndex { $0.id == activeSequenceID } ?? 0
        return NLEProject(sources: [], sequences: list, activeSequenceID: list[active].id)
    }
}

extension ClipEditor {
    var projects: [SequenceEditor] {
        let all = otherProjects + (sequenceEditor.map { [$0] } ?? [])
        return all.sorted { $0.created < $1.created }
    }

    func activateProject(_ tab: SequenceEditor) {
        guard sequenceEditor !== tab else { return }
        otherProjects.removeAll { $0 === tab }
        if let prior = sequenceEditor {
            prior.player.pause()
            prior.viewer.pause()
            otherProjects.append(prior)
        }
        sequenceEditor = tab
    }

    func closeProject(_ tab: SequenceEditor) {
        guard sequenceEditor === tab else { return }
        sequenceEditor = otherProjects.popLast()
    }

    func newProject() {
        guard !openingProject, busy == nil else { return }
        do {
            activateProject(try SequenceEditor(ProjectLaunch.emptyProject(), store: sequenceStore, pristine: true))
        } catch {
            if let current = sequenceEditor { current.report(error) }
            else { self.error = error.localizedDescription }
        }
    }

    func chooseProjectTab(template: Bool = false) {
        guard let current = sequenceEditor, !openingProject else { return }
        current.player.pause()
        let panel = NSOpenPanel()
        panel.title = template ? "Use Track Layout from Project" : "Open Multitrack Project"
        if template { panel.prompt = "Use Layout" }
        panel.message = template ? "Choose a .vnedit project or saved layout to reuse its sequence settings and tracks. Media and edits stay in the original." :
            "Choose a multitrack .vnedit project. Open older projects from Player."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openManaged(url, template: template)
    }

    func openManaged(_ url: URL, template: Bool = false) {
        guard let current = sequenceEditor, !openingProject else { return }
        openingProject = true
        Task {
            defer { openingProject = false }
            do {
                if template {
                    let layout = try await ProjectLaunch.layout(from: url, store: sequenceStore)
                    guard projects.contains(where: { $0 === current }) else { return }
                    activateProject(try SequenceEditor(layout, store: sequenceStore, pristine: true))
                    return
                }
                if let collected = try await NLEPortable.open(url) {
                    guard projects.contains(where: { $0 === current }) else { return }
                    activateProject(try SequenceEditor(collected, store: sequenceStore))
                    return
                }
                guard let doc = try await SequenceImport.read(url, store: sequenceStore) else { throw EditProject.invalid }
                guard projects.contains(where: { $0 === current }) else { return }
                if let existing = projects.first(where: { $0.document?.revision.url.standardizedFileURL == url.standardizedFileURL }) {
                    activateProject(existing)
                    return
                }
                activateProject(try SequenceEditor(doc.project, file: doc, store: sequenceStore))
            } catch { current.report(error) }
        }
    }

    func saveLayout() {
        guard let current = sequenceEditor, !openingProject else { return }
        current.player.pause()
        let panel = NSSavePanel()
        panel.title = "Save Layout as Template"
        panel.message = "Includes sequence sizes and track names only."
        panel.nameFieldStringValue = "Template.vnedit"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let destination = url.pathExtension.lowercased() == NLEDocument.ext ? url : url.appendingPathExtension(NLEDocument.ext)
        let layout = current.project.blankLayout(), store = sequenceStore
        openingProject = true
        Task {
            defer { openingProject = false }
            do {
                _ = try await Task.detached { try store.save(layout, to: destination) }.value
                current.notice = "Saved \(destination.lastPathComponent)"
            } catch { current.report(error) }
        }
    }
}

struct SequenceTabs: View {
    @ObservedObject var editor: ClipEditor
    var body: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(Array(editor.projects.enumerated()), id: \.element.tabID) { index, session in
                    Tab(session: session, index: index, current: editor.sequenceEditor === session) {
                        editor.activateProject(session)
                    }
                }
            }.padding(.horizontal, 10).padding(.vertical, 4)
        }.background(EditSurfaceStyle.panel).fixedSize(horizontal: false, vertical: true)
            .disabled(editor.openingProject)
    }

    private struct Tab: View {
        @ObservedObject var session: SequenceEditor
        let index: Int
        let current: Bool
        let select: () -> Void
        var body: some View {
            let title = session.document?.revision.url.lastPathComponent ?? session.sequence.name
            let count = session.audioDrafts.count
            let draftStatus = count == 0 ? "" : " · \(count) audio previews not applied"
            Button(action: select) {
                HStack(spacing: 5) {
                    if current { Image(systemName: "checkmark").accessibilityHidden(true) }
                    if session.running != nil { Image(systemName: "arrow.up.circle") }
                    Text("\(index + 1)  " + title + (session.dirty ? " •" : "")).lineLimit(1)
                    if count > 0 {
                        Label("\(count)", systemImage: "waveform")
                            .font(EditSurfaceStyle.clock).foregroundStyle(EditSurfaceStyle.key)
                            .accessibilityLabel(draftStatus)
                    }
                }.padding(.horizontal, 12).frame(maxWidth: 220, minHeight: 28)
                    .foregroundStyle(current ? EditSurfaceStyle.accent : EditSurfaceStyle.inactiveTab)
                    .background(current ? EditSurfaceStyle.accent.opacity(0.13) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain)
                .help((session.document?.revision.url.path ?? title) + draftStatus)
                .accessibilityAddTraits(current ? .isSelected : [])
        }
    }
}
