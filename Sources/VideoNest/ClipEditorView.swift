// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later


import AVFoundation
import AVKit
import Combine
import SwiftUI

struct ClipEditorView: View {
    @ObservedObject var editor: ClipEditor
    let close: (URL?) -> Void
    @State private var playAfterDiscard: URL?
    @State private var tools = false
    @State private var showTools = false
    @State private var times = false
    @State private var ranges = false
    @State private var options = false
    @State private var focusFirst = true
    private let tick = Timer.publish(every: 0.06, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if let session = editor.sequenceEditor {
                if editor.projects.count > 1 {
                    SequenceTabs(editor: editor)
                }
                SequenceWorkspace(editor: editor, model: session, player: session.player, close: {
                    editor.closeProject(session)
                    if editor.sequenceEditor == nil && editor.timeline == nil { close(nil) }
                }).id(session.tabID)
            } else if let state = editor.timeline {
                ZStack(alignment: .bottom) {
                    if editor.focus {
                        HStack(spacing: 10) {
                            focusFrame(state, first: true)
                            focusFrame(state, first: false)
                        }.padding().id(editor.player.currentItem.map(ObjectIdentifier.init))
                    } else {
                        EditSurface(editor: editor)
                            .previewScrub { editor.beginScrub() }
                        if !editor.expanded { dock(state) }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if editor.expanded || editor.focus { dock(state) }
            } else if let offline = editor.offlineProject {
                ContentUnavailableView {
                    Label("Media unavailable", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("\(offline.timeline.clips.count) clips · \(offline.timeline.ranges.count) ranges · \(editTime(offline.timeline.duration))")
                    Text("Reconnect the unchanged originals at their original paths. A different disk identifier also blocks reconnection and export.")
                    if editor.detachedDocument {
                        Text("The project file changed or is missing. Save an offline copy to keep your edits.").foregroundStyle(.orange)
                    }
                    ScrollView {
                        ForEach(editor.unavailable, id: \.self) { url in
                            Text(url.path).textSelection(.enabled).font(.caption)
                        }
                    }.frame(maxHeight: 140)
                } actions: {
                    Button(editor.returnTitle) { exitEditor() }
                    Button("Save Offline Copy…") { editor.saveProject() }.amberPrimary()
                    Button("Retry") { if let url = editor.projectURL { editor.loadProject(url) } }
                }
            } else if editor.busy == nil {
                ContentUnavailableView("Edit Video", systemImage: "scissors",
                                       description: Text("Choose a compatible local video or open an edit project from the File menu."))
                Button(editor.returnTitle) { close(nil) }.padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .disabled(editor.busy != nil)
        .overlay {
            if let status = editor.busy {
                VStack(spacing: 12) {
                    Text(status)
                    if editor.progress > 0 { ProgressView(value: editor.progress).frame(width: 240) }
                    else { ProgressView().controlSize(.small) }
                    Button("Cancel") { cancelOperation() }
                }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .onAppear {
            editor.shortcut = handle
        }
        .onDisappear {
            editor.shutdown()
        }
        .onReceive(tick) { _ in editor.tick() }
        .sheet(item: $editor.projectSetup) { setup in
            ProjectSetupView(model: setup).interactiveDismissDisabled()
        }
        .sheet(isPresented: Binding(get: { editor.outputPreview != nil }, set: {
            if !$0 { editor.endOutputPreview() }
        })) {
            VStack(spacing: 12) {
                Text("Export Preview").font(.headline)
                VideoPlayer(player: editor.outputPreview).frame(minWidth: 480, minHeight: 270)
                    .previewScrub { PreviewScrub.movie(editor.outputPreview) }
                HStack {
                    Text("Preview uses your edit settings before encoding.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Replay", systemImage:"arrow.counterclockwise") { editor.replayOutput() }
                        .help("Play the preview again from the beginning")
                    Button("Done") { editor.endOutputPreview() }.amberPrimary().keyboardShortcut(.cancelAction)
                }
            }.padding()
        }
        .alert("Change timeline and clear marked ranges?", isPresented: Binding(
            get: { editor.pendingChange != nil }, set: { _ in })) {
            Button("Change Timeline") {
                if let state = editor.pendingChange { editor.apply { $0 = state } }
                editor.pendingChange = nil
            }
            Button("Cancel", role: .cancel) { editor.pendingChange = nil }
        } message: { Text("This changes the frames at your marks. Undo restores both the timeline and the ranges.") }
        .alert("Range export", isPresented: Binding(get: { editor.batchResult != nil },
                                                   set: { if !$0 { editor.batchResult = nil } })) {
            Button("OK") { editor.batchResult = nil }
        } message: { Text(editor.batchResult ?? "") }
        .alert("Save selected sequence?", isPresented: $editor.confirming) {
            Button(editor.saveTitle) { editor.save() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(editor.saveDetails) }
        .alert("Discard unsaved edits?", isPresented: $editor.discard) {
            Button("Discard Edits", role: .destructive) { editor.draft.discard(); close(playAfterDiscard) }
            Button("Keep Editing", role: .cancel) { playAfterDiscard = nil }
        } message: {
            if editor.offlineProject != nil || editor.detachedDocument {
                Text("The project file changed or is missing. Keep editing and save a new copy to preserve this version.")
            } else {
                Text("Your original files will stay unchanged.")
            }
        }
        .alert("Cannot transfer this edit directly", isPresented: Binding(get: { editor.transferIssue != nil }, set: { if !$0 { editor.transferIssue = nil } })) {
            Button("Stay in Quick Edit", role: .cancel) { editor.transferIssue = nil }
            Button("Review Export of Entire Edit…") { editor.transferIssue = nil; editor.confirmSave(.entireEdit) }
        } message: { Text(editor.transferIssue ?? "") }
        .alert("Edit Video", isPresented: Binding(get: { editor.error != nil }, set: { if !$0 { editor.error = nil } })) {
            Button("OK") { editor.error = nil }
        } message: { Text(editor.error ?? "") }
        .alert("Copy saved and verified", isPresented: Binding(get: { editor.saved != nil }, set: { _ in })) {
            Button("Play Copy") { finishExport(play: true) }
            Button(editor.returnTitle) { finishExport(play: false) }
            Button("Keep Editing") { editor.saved = nil }
        } message: { Text(editor.saved?.lastPathComponent ?? "") }
    }

    private func focusFrame(_ state: EditTimeline, first: Bool) -> some View {
        let t = first ? state.start : state.end
        return VStack {
            Text(first ? "First frame" : "Last frame").font(.headline)
            if let item = editor.player.currentItem {
                GeometryReader { area in
                    EditStill(item: item, seconds: first ? t : max(state.start, t - 0.00001), exact: true)
                        .frame(width: area.size.width, height: area.size.height)
                }
            }
            HStack {
                Button("Previous frame", systemImage: "chevron.left") { focusFirst = first; editor.nudge(first, by: -1) }
                Text(editTime(t)).monospacedDigit()
                Button("Next frame", systemImage: "chevron.right") { focusFirst = first; editor.nudge(first, by: 1) }
            }.labelStyle(.iconOnly)
        }.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 9).stroke(focusFirst == first ? EditSurfaceStyle.overlayAccent : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        }
        .accessibilityAddTraits(focusFirst == first ? .isSelected : [])
    }

    private func dock(_ t: EditTimeline) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Label(editor.focus ? "Focus Trim" : (editor.expanded ? "Precision Timeline" : "Edit Video"),
                      systemImage: "scissors").font(.headline)
                Spacer()
                Button("In  " + editTime(t.start)) { editor.boundary(true, t.time) }.help("Set start (I)")
                Button("Out  " + editTime(t.end)) { editor.boundary(false, t.time) }.help("Set end (O)")
                Text(editTime(t.end - t.start)).foregroundStyle(EditSurfaceStyle.overlayAccent).help("Selected duration")
                Spacer()
                if editor.focus {
                    Text("Tab to switch").font(.caption).foregroundStyle(EditSurfaceStyle.secondary)
                }
                Button(editor.focus ? "Done" : "Focus Trim") {
                    editor.stop()
                    focusFirst = true
                    editor.focus.toggle()
                }
                if !editor.focus {
                    Button(editor.expanded ? "Compact" : "Expand", systemImage: editor.expanded ? "chevron.down" : "chevron.up") {
                        editor.expanded.toggle()
                    }.labelStyle(.iconOnly).help("Toggle Precision Timeline")
                }
            }.monospacedDigit()
            if !editor.focus { EditStrip(editor: editor, state: t).id(editor.player.currentItem.map(ObjectIdentifier.init)) }
            HStack(spacing: 8) {
                if !editor.focus {
                    Button("Previous frame", systemImage: "backward.end.fill") { editor.step(-1) }
                    Button(editor.isPlaying ? "Pause" : "Play", systemImage: editor.isPlaying ? "pause.fill" : "play.fill") {
                        editor.play()
                    }
                    Button("Next frame", systemImage: "forward.end.fill") { editor.step(1) }
                    Text(editTime(t.time)).monospacedDigit()
                    Button("Preview Selection") { editor.previewOutput() }.labelStyle(.titleOnly)
                    if editor.expanded {
                        Slider(value: $editor.zoom, in: 1...8, step: 1).tint(EditSurfaceStyle.overlayAccent).frame(width: 92).accessibilityLabel("Timeline zoom")
                    }
                    Spacer()
                    Button("Add Clips…", systemImage: "plus.rectangle.on.rectangle") { editor.addClips() }.help("Add Clips…")
                    Button("Clips, picture and sound", systemImage: "slider.horizontal.3") {
                        editor.stop()
                        tools = true
                    }.help("Order, crop, rotate, mirror or change audio")
                        .popover(isPresented: $tools) { EditTools(editor: editor, state: t) }
                        .guideOverlay(tools ? "quick-crop-rotate-or-change-the-soundtrack" : "")
                }
                if !editor.expanded && !editor.focus {
                    Button("More Tools", systemImage: showTools ? "chevron.up.circle.fill" : "ellipsis.circle") {
                        showTools.toggle()
                    }.help("Set times, mark ranges, save projects and configure export")
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo() }
                    .disabled(editor.history.back.isEmpty).help("Undo edit (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward") { editor.undo(redo: true) }
                    .disabled(editor.history.forward.isEmpty).help("Redo edit (⇧⌘Z)")
            }.labelStyle(.iconOnly)
            if showTools || editor.expanded || editor.focus {
                HStack {
                    Button("Set Times…", systemImage: "clock") { editor.stop(); times = true }
                        .popover(isPresented: $times) { EditTimeView(editor: editor, state: t) }
                        .guideOverlay(times ? "first-trim-select-five-seconds" : "")
                    Button("Add Range", systemImage: "plus") { editor.markRange() }
                        .disabled(!t.canMark).help("Add In to Out to the list (M)")
                    Button("Ranges (\(t.ranges.count))") { editor.stop(); ranges = true }
                        .popover(isPresented: $ranges) { EditRangesView(editor: editor) }
                        .guideOverlay(ranges ? "quick-collect-several-highlights" : "")
                    Spacer()
                    Menu("Project") {
                        Button("Continue in Studio…") { editor.multitrack() }
                            .help("Create a multitrack copy and keep this edit open")
                        Button(editor.projectSaveLabel + "  ⌘S") { editor.saveProject() }
                        SequenceRecents(editor: editor)
                    }.fixedSize()
                        .help(editor.projectURL?.path ?? "Save an edit project (⌘S)")
                    Button("Export Options…") { editor.stop(); options = true }
                }
            }
            HStack {
                Button(editor.returnsHome ? "Home" : (editor.projectURL == nil ? "Cancel" : "Close")) { exitEditor() }
                Spacer()
                Button("Trim") { editor.apply { $0.trim() } }.disabled(!t.selected).help("Keep only the selection")
                Button("Cut") { editor.apply { $0.cut() } }.disabled(!t.selected).help("Remove the selection from the copy")
                Button("Split") { editor.apply { $0.split() } }.disabled(t.time <= 0 || t.time >= t.duration)
                Text("\(t.clips.count) clip\(t.clips.count == 1 ? "" : "s") · \(editTime(t.duration))")
                    .font(.caption.monospacedDigit()).foregroundStyle(EditSurfaceStyle.secondary)
                Spacer()
                if !editor.expanded && !editor.focus && !showTools {
                    Button("Studio…") { editor.multitrack() }.help("Continue in Studio as a separate project")
                }
                Menu("Export…") {
                    exportActions(t)
                }.fixedSize().menuStyle(.button).amberPrimary().controlSize(.small)
                    // The export menu is mounted even when Compact hides More Tools.
                    .popover(isPresented: $options) { EditExportOptions(editor: editor) }
                    .guideOverlay(options ? "quick-export-a-playable-copy" : "")
            }
        }
        .buttonStyle(.bordered)
        .padding(14).frame(maxWidth: editor.expanded ? .infinity : 960)
        // A stable, opaque backing keeps labels readable over bright and dark frames.
        .foregroundStyle(EditSurfaceStyle.text)
        .background(EditSurfaceStyle.toolbar, in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22).strokeBorder(EditSurfaceStyle.icon.opacity(0.28))
                .allowsHitTesting(false)
        }
        .padding(14)
    }

    @ViewBuilder private func exportActions(_ t: EditTimeline) -> some View {
        let duration = editTime(t.ranges.reduce(0) { $0 + $1.end - $1.start })
        Section("Selection · " + editTime(t.end - t.start)) {
            Button("Preview Selection") { editor.previewOutput() }
            Button(t.settings.audioOnly ? "Save Audio…" : "Save Selection…") { editor.confirmSave() }
        }
        if !t.ranges.isEmpty {
            Section("\(t.ranges.count) marked ranges · \(duration)") {
                Button("Preview Joined") { editor.previewOutput(.joined) }
                Button("Save Joined…") { editor.confirmSave(.joined) }
                if t.ranges.count > 1 {
                    Button("Preview Separate Files") { editor.previewOutput(.separate) }
                    Button("Save Separately…") { editor.confirmSave(.separate) }
                }
            }
        }
    }

    private func finishExport(play: Bool) {
        let copy = play ? editor.saved : nil
        editor.saved = nil
        if editor.dirty {
            playAfterDiscard = copy
            editor.discard = true
        } else { close(copy) }
    }

    private func cancelOperation() {
        guard editor.busy != nil else { return }
        editor.cancel()
        // Cancelling the first open has no document to resume. Cancelling an
        // export, a retry, or migration must keep the original editor intact.
        if editor.timeline == nil, editor.sequenceEditor == nil, editor.offlineProject == nil, !editor.dirty {
            close(nil)
        }
    }

    private func exitEditor() {
        editor.stop()
        if editor.dirty { editor.discard = true } else { close(nil) }
    }

    private func handle(_ event: NSEvent) -> Bool {
        if let session = editor.sequenceEditor {
            guard !editor.openingProject, editor.projectSetup == nil else { return false }
            if event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "n" {
                if !event.isARepeat, session.busy == nil { editor.requestProject() }
                return true
            }
            return session.handle(event)
        }
        guard !tools, !times, !ranges, !options, editor.outputPreview == nil, editor.pendingChange == nil, editor.batchResult == nil, !editor.confirming, editor.error == nil,
              editor.saved == nil, !editor.discard else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if editor.busy != nil {
            if event.keyCode == 53 { cancelOperation() }
            return flags.isEmpty
        }
        if flags == .command || flags == [.command, .shift] {
            if key == "z" { if !event.isARepeat { editor.undo(redo: flags.contains(.shift)) }; return true }
            if key == "s" { if !event.isARepeat { editor.saveProject() }; return true }
            if key == "e", editor.timeline != nil {
                if !event.isARepeat {
                    if flags.contains(.shift) { editor.stop(); options = true }
                    else { editor.confirmSave() }
                }
                return true
            }
        }
        if editor.focus {
            switch event.keyCode {
            case 48 where flags.isEmpty || flags == .shift:
                if !event.isARepeat { focusFirst.toggle() }
                return true
            case 123, 124:
                if flags.isEmpty { editor.nudge(focusFirst, by: event.keyCode == 123 ? -1 : 1) }
                return true
            case 53:
                editor.focus = false
                return true
            default: return flags.isEmpty
            }
        }
        if editor.editStripShortcut(event) { return true }
        guard flags.isEmpty else { return false }
        if event.keyCode == 123 || event.keyCode == 124 {
            editor.step(event.keyCode == 123 ? -1 : 1)
            return true
        }
        if event.isARepeat { return true }
        if event.keyCode == 53 {
            if editor.focus { editor.focus = false } else { exitEditor() }
            return true
        }
        guard let t = editor.timeline else { return false }
        switch event.keyCode {
        case 49: editor.focus = false; editor.play()
        case 51, 117: if t.selected { editor.apply { $0.cut() } }
        default:
            switch key {
            case "m": editor.markRange()
            case "i": editor.boundary(true, t.time)
            case "o": editor.boundary(false, t.time)
            case "s": if t.time > 0, t.time < t.duration { editor.apply { $0.split() } }
            default: return false
            }
        }
        return true
    }
}

private struct EditSurface: NSViewRepresentable {
    let editor: ClipEditor
    final class Surface: NSView {
        weak var editor: ClipEditor?
        override func scrollWheel(with event: NSEvent) {
            guard !event.hasPreciseScrollingDeltas, let editor, editor.busy == nil, let time = editor.timeline?.time,
                  abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { super.scrollWheel(with: event); return }
            editor.seek(time + event.scrollingDeltaX * 0.2)
        }
    }
    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.editor = editor
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: editor.player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        let overlay = CALayer()
        overlay.frame = layer.bounds
        overlay.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        overlay.contentsGravity = .resizeAspect
        overlay.zPosition = 1
        layer.addSublayer(overlay)
        editor.scrubFrames.overlay = overlay
        return view
    }
    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        guard let frames = view.editor?.scrubFrames, frames.overlay?.superlayer === view.layer else { return }
        frames.clear()
        frames.overlay = nil
    }
    func updateNSView(_ view: Surface, context: Context) {}
}
