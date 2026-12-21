// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension ProjectSetupModel {
    // Skip is one-shot. It must not repeat a previous import or write a file
    // without confirming the name and destination.
    func takeShortcut() -> NLEProject? {
        guard skipNext, !fromReview else { return nil }
        consumeShortcut()
        useLast()
        return blankProject()
    }
}

extension Playback {
    func requestProject(kept: [URL]? = nil, visibleOnly: Bool = false,
                        dropped: [URL] = [], scenes: SceneCollection? = nil, browsePresets: Bool = false) {
        guard canStartProject, !showsExportQueue, !showsLibrary, !showsInspector,
              openError == nil else { return }
        let snapshot = kept == nil ? nil : keptSnapshot
        if let kept, let snapshot {
            guard reviewing, !preparingReviews, !kept.isEmpty,
                  kept == (visibleOnly ? snapshot.visible : snapshot.selection) else {
                openError = "Check your kept videos before starting the project."
                return
            }
        }
        let context = workspace
        let queue = queueID
        let setup = ProjectSetupModel(kept: kept ?? scenes?.sourceURLs, expectedIDs: snapshot?.ids)
        if let scenes {
            setup.name = scenes.name
            setup.intervals = scenes
            setup.reviewTitle = scenes.summary
        } else if let kept {
            setup.reviewTitle = (visibleOnly ? "Visible only" : "All eligible") + " (\(kept.count)) · Whole videos"
        } else if !dropped.isEmpty {
            setup.addMedia(dropped)
        }
        setup.selectionIssue = { [weak self] in
            guard let self, self.workspace == context, !self.fileOperation else { return "Return to the original workspace." }
            guard let snapshot else { return nil }
            guard self.queueID == queue, self.reviewing, !self.preparingReviews else {
                return "Review changed. Cancel and check the new selection."
            }
            return self.keptSnapshot.difference(from: snapshot, visibleOnly: visibleOnly)
        }
        let editor = ClipEditor()
        if browsePresets { setup.setMode(.preset) }
        if !browsePresets, dropped.isEmpty, let project = setup.takeShortcut() {
            do {
                editor.sequenceEditor = try SequenceEditor(project, store: editor.sequenceStore, pristine: true)
                installEditor(editor)
            } catch { openError = error.localizedDescription }
            return
        }
        quickReview.stop()
        let resume = !isPaused
        let selected = activeFile
        if resume { togglePlaying() }
        setup.onCancel = { [weak self] in
            guard let self else { return }
            self.projectSetup = nil
            if resume, self.workspace == .player, !self.isHome, self.queueID == queue,
               self.activeFile == selected, self.isPaused { self.togglePlaying() }
        }
        setup.onCreated = { [weak self] file in
            guard let self else { return }
            editor.sequenceEditor = try SequenceEditor(file.project, file: file, store: editor.sequenceStore)
            editor.returnsToReview = kept != nil || (scenes != nil && self.reviewing)
            self.projectSetup = nil
            self.installEditor(editor)
        }
        projectSetup = setup
    }
}

extension ClipEditor {
    func requestProject() {
        guard let current = sequenceEditor, current.busy == nil, !openingProject,
              busy == nil, projectSetup == nil else { return }
        let setup = ProjectSetupModel(store: sequenceStore)
        if let project = setup.takeShortcut() {
            do { activateProject(try SequenceEditor(project, store: sequenceStore, pristine: true)) }
            catch { current.report(error) }
            return
        }
        current.player.pause()
        current.viewer.pause()
        setup.onCancel = { [weak self] in self?.projectSetup = nil }
        setup.onCreated = { [weak self] file in
            guard let self else { return }
            let tab = try SequenceEditor(file.project, file: file, store: self.sequenceStore)
            self.projectSetup = nil
            self.activateProject(tab)
        }
        projectSetup = setup
    }
}
