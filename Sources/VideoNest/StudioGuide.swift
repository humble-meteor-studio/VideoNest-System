// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum StudioPhase: String, CaseIterable {
    case media = "01 Media", edit = "02 Edit", enhance = "03 Enhance", check = "04 Check", export = "05 Export"
    var tools: [StudioTool] {
        switch self {
        case .media: [.media,.add,.review,.organize]
        case .edit: [.edit,.board,.cut,.quotes,.compare,.multicam,.motion]
        case .enhance: [.effects,.color,.audio,.titles,.music,.sync,.beats]
        case .check: [.check,.preview,.compare]
        case .export: [.deliver,.formats,.queue,.finished]
        }
    }
}

enum StudioTool: String, Codable, Hashable {
    case media = "Media Library", add = "Add to Library…", review = "Review", organize = "Organize"
    case edit = "Precision Edit", cut = "Cut", board = "Storyboard", quotes = "Edit from Text"
    case compare = "Compare Versions", multicam = "Multicam & Compound Clips", motion = "Motion"
    case effects = "Effects", color = "Color", audio = "Audio", titles = "Titles & Captions"
    case music = "Add Music", sync = "Sync Audio", beats = "Beat Markers"
    case preview = "Preview", check = "Quality Control", deliver = "Output", queue = "Queue", finished = "Finished"
    case start = "Start Editing", relink = "Locate Original", settings = "Sequence Settings", quick = "Quick Edit"
    case formats = "Compare 16:9 and 9:16"
    case exportFilm = "Export Movie", channels = "Review Channel Mapping"
    var phase: StudioPhase {
        StudioPhase.allCases.first { $0.tools.contains(self) } ?? .edit
    }
    var desk: StudioDesk {
        switch self {
        case .media,.add,.review,.organize: .media
        case .effects,.titles: .effects
        case .audio,.music,.sync,.beats: .audio
        case .color: .color
        case .cut: .cut
        case .deliver,.formats,.queue,.finished,.exportFilm: .deliver
        default: .edit
        }
    }
    static func initial(_ desk: StudioDesk) -> Self {
        switch desk {
        case .edit: .edit
        case .audio: .audio
        case .cut: .cut
        case .effects: .effects
        case .color: .color
        case .media: .media
        case .deliver: .deliver
        }
    }
}

struct StudioMemory: Codable {
    struct CheckHistory: Codable {
        var date: Date
        var revision: String
        var key: String
        var findings: Int
        var blockers: Int
        var filter: String
        var lastIssue: String?
        var summary: String {
            "Last check · " + date.formatted() + " · " + String(revision.prefix(8)) +
                " · Findings \(findings) · Blockers \(blockers)"
        }
    }
    struct Page: Codable {
        var tool = StudioTool.edit
        var recent: [String: StudioTool] = [:]
        var position: Int64 = 0, offset: Int64 = 0
        var selection = Set<UUID>()
        var zoom = 0.0
        var media = true, inspector = true, hidden = false, mixer = false
        var skips = [String:String]()
        var lastCheck: CheckHistory?
    }
    struct Collection: Codable, Identifiable {
        var id = UUID()
        var name: String
        var search: String
        var filter: String
        var stars: Int
        var group: UUID?
        var proxyOnly: Bool
    }
    struct LabelInfo: Codable {
        var day = "", camera = "", tags = ""
        var dual = false, dialogue = false
    }
    var labels = [String:LabelInfo]()
    var pages = [UUID:Page]()
    var plan = "Automatic"
    var collections = [Collection]()
    var notes = [StudioNote]()
    private static func key(_ project: NLEProject) -> String { "studio9.memory." + project.id.uuidString }
    static func load(_ project: NLEProject) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key(project)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
    func save(_ project: NLEProject) {
        if let value = try? JSONEncoder().encode(self) { UserDefaults.standard.set(value, forKey: Self.key(project)) }
    }
    static func resumeTitle(for project: NLEProject) -> String? {
        guard let id = project.activeSequenceID ?? project.sequences.first?.id, let page = load(project).pages[id] else { return nil }
        switch page.tool.phase {
        case .media: return "Continue Organizing"
        case .edit: return "Continue Editing"
        case .enhance: return page.tool.desk == .audio ? "Continue Audio Mixing" : "Continue Enhancing"
        case .check: return "Continue Checking"
        case .export: return "Continue Export"
        }
    }
}

extension SequenceEditor {
    var studioPage: StudioMemory.Page {
        get { studioMemory.pages[sequence.id] ?? StudioMemory.Page() }
        set { studioMemory.pages[sequence.id] = newValue }
    }
    func rememberCheck(_ report: StudioCheck.Report) {
        studioPage.lastCheck = .init(date: .now, revision: report.revision, key: report.key,
            findings: report.findings.count, blockers: report.findings.filter(\.blocking).count,
            filter: outputChoice.filter, lastIssue: outputChoice.returnID)
        studioMemory.save(project)
    }
    func leaveCheck() {
        guard outputChoice.sequence == sequence.id, var summary = studioPage.lastCheck else { return }
        summary.filter = outputChoice.filter
        summary.lastIssue = outputChoice.returnID
        studioPage.lastCheck = summary
        studioMemory.save(project)
    }
    func storeStudioPage() {
        guard !closed else { return }
        var page = studioPage
        page.position = player.position
        page.selection = selection
        if let (zoom,offset) = studioViewports[sequence.id] { page.zoom = zoom; page.offset = offset }
        if let state = studioPanelState {
            page.media = state.media
            page.inspector = state.inspector
            page.hidden = state.hidden
            page.mixer = state.mixer
        }
        studioPage = page
        studioMemory.save(project)
    }
    var effectivePlan: String {
        if studioMemory.plan != "Automatic" { return studioMemory.plan }
        let audio = sequence.tracks.filter { $0.kind == .audio }.map(\.name)
        let video = sequence.tracks.filter { $0.kind == .video }.map(\.name)
        return ProjectPreset.standard.first { $0.production?.audioNames == audio && $0.production?.videoNames == video }?.name ?? "Automatic"
    }
}

struct StudioStrip: View {
    @ObservedObject var model: SequenceEditor
    let current: StudioTool
    let choose: (StudioTool) -> Void
    private var phase: StudioPhase { current.phase }
    func badge(_ step: StudioPhase) -> (icon: String, help: String)? {
        let work: Bool
        switch step {
        case .media: work = !model.project.sources.isEmpty || model.libraryCount > 0
        case .edit: work = model.indexed.duration > 0
        case .enhance:
            work = model.sequence.mastering != nil || model.sequence.hasPictureLayers ||
                model.sequence.marks.contains { $0.isTitle || $0.subtitle == true } ||
                model.sequence.tracks.contains { t in
                    t.gain != nil || t.pan != nil || t.clips.contains { $0.adjustments != nil || $0.audio != nil || $0.pictureEffects != nil || $0.advancedPicture || $0.transform != nil }
                }
        case .check:
            switch model.currentCheck {
            case .unchecked: return nil
            case .changed: return ("arrow.clockwise", "Run Check again for the current edit and output")
            case .blocked: return ("exclamationmark.octagon.fill", "Export blocked · inspect findings")
            case .review: return ("exclamationmark.triangle", "Review open warnings")
            case .ready: return ("checkmark", model.studioCheckInput.destination == nil ?
                "Content checked · destination and free space pending" : "Checked for the selected range and format")
            }
        case .export:
            let status = model.currentDelivery
            guard let text = status.homeLabel else { return nil }
            let icon = switch status {
            case .verified: "checkmark"
            case .earlier: "arrow.clockwise"
            case .inQueue: "clock"
            case .partial, .ancillary: "circle.lefthalf.filled"
            default: "exclamationmark.triangle"
            }
            return (icon, text)
        }
        return work ? ("checkmark", "Work present") : nil
    }

    @ViewBuilder private func tab(_ item: StudioPhase, compact: Bool) -> some View {
        let active = item == phase
        let state = badge(item)
        Button {
            let recent = model.studioPage.recent[item.rawValue]
            let target = recent ?? item.tools[0]
            choose(target)
        } label: {
            HStack(spacing: 5) {
                Text(compact ? String(item.rawValue.prefix(2)) : item.rawValue)
                if let state { Image(systemName: state.icon).font(.caption2.weight(.bold)) }
            }
            .padding(.horizontal, compact ? 7 : 12).frame(height: 37)
            .foregroundStyle(active ? EditSurfaceStyle.accent : EditSurfaceStyle.inactiveTab)
            .background(active ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeTabFill) : Color.clear)
            .overlay(alignment: .bottom) {
                if active { Rectangle().fill(EditSurfaceStyle.accent).frame(height: 3) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help(item.rawValue + (state.map { " · " + $0.help } ?? ""))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
    var body: some View {
        GeometryReader { area in
            HStack(spacing: 3) {
                ForEach(StudioPhase.allCases, id:\.self) { tab($0, compact: area.size.width < 815) }
                Divider().frame(height: 18).padding(.horizontal, 4)
                if model.outputChoice.sequence == model.sequence.id, model.outputChoice.returnID != nil, phase != .check {
                    Button { choose(.check) } label: {
                        Label("Return to Check", systemImage: "arrow.uturn.backward.circle")
                            .labelStyle(.iconOnly)
                    }.help("Return to Check")
                }
                Menu {
                    ForEach(phase.tools, id:\.self) { tool in
                        Button(tool.rawValue) { choose(tool) }.disabled(tool == .formats && !model.canCompareFormats)
                    }
                } label: { Text(current.rawValue).lineLimit(1) }
                .menuStyle(.borderlessButton).frame(maxWidth: 165)
                Spacer(minLength: 0)
                Menu {
                    Text("Production plan · Advice only")
                    Button("Automatic") { model.studioMemory.plan = "Automatic" }
                    ForEach(ProjectPreset.standard.filter { $0.production != nil }) { preset in
                        Button(preset.name) { model.studioMemory.plan = preset.name }
                    }
                    Divider()
                    Button("Reset Suggestions") { model.restoreAdvice() }
                } label: {
                    Label(model.effectivePlan, systemImage: "list.bullet.clipboard")
                        .labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).fixedSize().help("Production plan · " + model.effectivePlan)
                Button { model.guideVisible.toggle() } label: {
                    Text(model.guideVisible ? "Guided" : "Free").frame(minWidth: 48)
                }.help("Switch Guided / Free without changing your edit")
            }.padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(height: 39).font(EditSurfaceStyle.command).background(EditSurfaceStyle.nav)
            .modifier(StudioProgressMonitor(model: model))
    }
}

struct StudioGuide: View {
    @ObservedObject var model: SequenceEditor
    let tool: StudioTool
    let choose: (StudioTool) -> Void
    @State private var expanded = false
    private typealias Hint = StudioEvidence.Hint

    var evidence: StudioEvidence {
        var input = StudioEvidence()
        let seq = model.sequence
        let sources = model.project.sources
        input.timeline = model.indexed.duration > 0
        input.library = model.showLibrary
        input.count = input.library ? model.libraryCount : sources.count
        input.unreviewed = input.library && tool != .review ? model.libraryUnrated : 0
        input.picked = input.library && !model.libraryPicked.isEmpty
        input.unavailable = !model.checkingMedia && !model.offline.isDisjoint(with: model.used)
        input.exporting = tool.phase == .export
        input.finishing = tool.phase == .check
        input.canExport = model.canReviewExport
        input.check = model.currentCheck
        input.delivery = model.currentDelivery
        input.audioOnly = model.initialDelivery == .audio
        input.singleVideo = !input.library && sources.count == 1 && sources[0].isStill != true && sources[0].audioOnly != true
        input.stillsOnly = input.library ? model.libraryOnlyPhotos : sources.allSatisfy { $0.isStill == true }
        input.plan = model.effectivePlan
        input.hasAudio = seq.tracks.contains { $0.kind == .audio && !$0.clips.isEmpty }
        input.hasMusic = seq.tracks.contains { track in
            track.kind == .audio && !track.clips.isEmpty &&
                (track.name.localizedCaseInsensitiveContains("music") || track.clips.contains { $0.audio?.role == .music })
        }
        input.captions = seq.marks.contains { $0.subtitle == true }
        let labels = model.studioMemory.labels
        let sourceTags = sources.compactMap { labels[$0.url.path] }
        input.cameras = Set(sourceTags.map(\.camera).filter { !$0.isEmpty }).count > 1 && seq.tracks.contains { $0.clips.contains { $0.syncID != nil } }
        input.microphones = microphoneClip != nil
        input.speech = input.captions || sourceTags.contains { $0.dialogue }
        let visible = model.pictureSources
        input.canCompare = input.canExport && !visible.isEmpty
        input.portrait = seq.settings.height > seq.settings.width ||
            visible.intersection(model.portraitSources).count > visible.count / 2
        input.gap = firstGap != nil
        return input
    }
    private var microphoneClip: NLEClip? {
        let inputs = Set(model.project.sources.filter { model.studioMemory.labels[$0.url.path]?.dual == true }.map(\.id))
        guard !inputs.isEmpty else { return nil }
        return model.sequence.tracks.lazy.filter { $0.kind == .audio }.flatMap(\.clips).first { clip in
            inputs.contains(clip.sourceID) && (model.audioDrafts.settings(clip, in: model.sequence.id).studio?.mapping ?? .automatic) == .automatic
        }
    }
    private var firstGap: NLEClip? {
        let pictures = model.sequence.tracks.filter { $0.kind == .video && $0.hidden != true }
        var last: Int64 = 0
        for clip in pictures.flatMap(\.clips).sorted(by: { $0.start < $1.start }) {
            if clip.start > last { return clip }
            last = max(last, clip.end)
        }
        return nil
    }
    func reason(_ hint: StudioEvidence.Hint) -> (String, StudioTool) {
        switch hint {
        case .relink: ("An original used in the timeline is offline. Locate it before delivery.", .relink)
        case .start: (!model.showLibrary || model.libraryPicked.isEmpty ? "Choose clips in order to start the timeline." : "\(model.libraryPicked.count) selected · Insert once in selection order.", .start)
        case .importMedia: ("Add references without placing clips on the timeline.", .add)
        case .quick: ("Only trimming one clip? Work on its original in a separate edit.", .quick)
        case .review: ("Rate the remaining shots and collect your favorites.", .review)
        case .rough: ("Review the order and ranges before adding anything.", .board)
        case .stills: ("Arrange stills first. Select a photo in Motion for Ken Burns.", .board)
        case .cameras: ("Synced camera sources are available. Confirm offsets before cutting.", .multicam)
        case .channels: ("Check the microphone labels and routing before splitting channels.", .channels)
        case .captions: ("Draft captions locally or import subtitle timings.", .titles)
        case .dialogue: ("Listen to the dialogue against the music.", .audio)
        case .vertical: ("Compare 16:9 and 9:16. Check the crop and title edges.", .formats)
        case .gap: ("There may be a gap between picture clips. Inspect the cut.", .edit)
        case .check: (model.currentDelivery == .earlier ? "Edited since export. Check this revision when ready." :
            model.currentCheck == .changed ? "The previous check no longer covers this edit or output." :
            "Review picture, sound and delivery settings before export.", .check)
        case .inspect: (model.currentCheck == .blocked ? "Resolve the export blocker in Check." :
            "Review open warnings or continue to Export.", .check)
        case .output, .audio: (model.currentCheck == .ready ?
            "Content checked. Confirm the range, mix and destination." :
            "Confirm the range, mix and destination.", .exportFilm)
        case .queue: ("This edit is in the queue. Follow its progress.", .queue)
        case .retry: ("Export stopped. Review the affected job before resuming.", .queue)
        case .missing: ("Delivery unavailable. Check the file and its location.", .finished)
        case .finished: (model.currentDelivery == .partial ? "Excerpt exported. The full movie has not been exported." :
            model.currentDelivery == .ancillary ? "Audio or subtitles exported. No full movie yet." :
            "Movie verified at export. Find the file or verify it again.", .finished)
        case .music: ("Add a soundtrack to its own track.", .music)
        case .beats: ("Set the tempo and review beat positions before applying.", .beats)
        case .sync: ("Check the alignment of the camera and separate recording.", .sync)
        case .quotes: ("Find and audition timed quotes in the transcript.", .quotes)
        }
    }
    var body: some View {
        let data = evidence
        if let hint = model.nextAdvice(data, gap: data.gap ? firstGap : nil, microphone: data.microphones ? microphoneClip : nil) {
            let item = reason(hint)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Button("Details", systemImage: expanded ? "chevron.down" : "chevron.right") { expanded.toggle() }
                        .buttonStyle(.plain).labelStyle(.iconOnly)
                    Text(item.0).lineLimit(1).help(item.0).frame(maxWidth: .infinity, alignment: .leading)
                    if !data.exporting || (hint != .output && hint != .audio) {
                        Button(hint.rawValue) {
                            if hint == .gap, let next = firstGap {
                                model.selection = [next.id]
                                model.player.seek(max(0, next.start - model.tick))
                            }
                            if hint == .channels, let clip = microphoneClip {
                                model.selection = [clip.id]
                                model.player.seek(clip.start)
                            }
                            if hint == .dialogue, let cue = model.sequence.marks.first(where: { $0.subtitle == true }) {
                                model.player.seek(cue.start)
                            }
                            choose(item.1)
                        }.amberPrimary()
                    }
                    Button("Skip") { model.skipAdvice(hint, data, gap: firstGap, microphone: microphoneClip) }
                        .help("Dismiss until relevant inputs change. Restore suggestions in Production Plan.")
                }
                if expanded {
                    Text("\(data.count) sources · \(model.offline.count) offline or checking · \(EditSurfaceStyle.time(model.indexed.duration)) on timeline · \(model.dirty ? "Unsaved changes" : "No pending edits")")
                        .foregroundStyle(EditSurfaceStyle.secondary)
                    if let summary = model.studioPage.lastCheck {
                        Text(summary.summary + (data.check == .changed ? " · Run Check to refresh." : ""))
                            .foregroundStyle(EditSurfaceStyle.secondary)
                    }
                    Text("Choose any workspace above. Save the editable project with ⌘S. Export makes a separate file.")
                }
            }.font(.callout).padding(.horizontal, 12).padding(.vertical, 6).background(EditSurfaceStyle.toolbar)
        }
    }
}

// Both the standalone editor and the Studio sheet own a ClipEditor.
extension ClipEditor {
    @MainActor var quickHelpAnchor: String {
        if transferIssue != nil { return "quick-continue-with-multiple-tracks" }
        if offlineProject != nil || discard { return "quick-save-and-reopen-a-project" }
        if confirming || outputPreview != nil || saved != nil || batchResult != nil {
            return "quick-export-a-playable-copy"
        }
        if pendingChange != nil { return "quick-trim-cut-or-split" }
        if focus || previewRange { return "quick-choose-a-clip-and-mark-a-selection" }
        if let timeline {
            if !timeline.ranges.isEmpty { return "quick-collect-several-highlights" }
            if timeline.clips.count > 1 { return "quick-add-and-arrange-clips" }
        }
        return "quick"
    }
}

struct StudioQuick: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor = ClipEditor()
    var body: some View {
        ClipEditorView(editor: editor) { _ in dismiss() }
            .frame(width: 825, height: 520)
            .guideSection(editor.quickHelpAnchor)
            .interactiveDismissDisabled()
            .onAppear { editor.load(url, at: 0) }
            .onDisappear { editor.shutdown() }
    }
}

// Studio contextual help
extension SequenceEditor {
    @MainActor var studioHelpAnchor: String {
        // A jump is a pending command. Use the active sequence's tool after the
        // workspace has switched, falling back to the opening desk on first use.
        let tool = studioMemory.pages[sequence.id]?.tool ?? StudioTool.initial(initialWorkspace ?? .edit)
        if previewFormats { return "delivery-set-compare-landscape-and-portrait" }
        if exportOptions { return "deliver" }
        if showLibrary {
            if tool == .review { return "sources-rate-unrated-clips-in-studio" }
            return "sources"
        }
        if composing { return "inspector-combine-two-pictures" }
        if mode == .trim { return "edit-trim-a-few-frames-from-a-shot" }
        if mode == .quick { return "cut" }

        switch tool {
        case .edit:
            if studioPanelState?.hidden != true {
                if studioPanelState?.mixer == true { return mixerHelpAnchor }
                if motionExpanded && showInspector && selected != nil { return "transitions" }
            }
            if dual {
                if viewer.shot != nil {
                    return viewer.comparing ? "edit-try-a-different-shot-over-the-same-sound" : "edit-find-the-original-frame"
                }
                return "sources-insert-a-selected-passage"
            }
            if showInspector && studioPanelState?.hidden != true && selected != nil {
                return "inspector-resize-and-position-a-shot"
            }
            return "edit"
        case .media, .organize: return "sources"
        case .add: return "sources-import-and-organize-project-media"
        case .review: return "sources-rate-unrated-clips-in-studio"
        case .cut: return "cut"
        case .board: return "storyboard"
        case .quotes: return "quotes"
        case .compare: return "compare"
        case .multicam: return "assembly"
        case .motion: return "transitions"
        case .effects: return "effects"
        case .color: return "color"
        case .audio: return mixerHelpAnchor
        case .titles: return "titles"
        case .music: return "recording-add-background-music"
        case .sync: return "recording-sync-a-separate-recording"
        case .beats: return "recording-cut-picture-to-a-beat"
        case .preview: return "check-watch-the-cut-first"
        case .check: return "check"
        case .deliver, .exportFilm: return "deliver"
        case .formats: return "delivery-set-compare-landscape-and-portrait"
        case .queue: return "queue"
        case .finished: return "finished"
        case .start: return "media-starting-with-an-empty-timeline"
        case .relink: return "projects-reconnect-missing-media"
        case .settings: return "sequences-set-frame-rate-color-depth-and-sound"
        case .quick: return "quick"
        case .channels: return "channels"
        }
    }

    var mixerHelpAnchor: String {
        switch mixerSection {
        case .tracks: "audio"
        case .effects: "enhance"
        case .master: "audio-control-the-overall-level"
        }
    }
}
