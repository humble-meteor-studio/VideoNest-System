// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StudioInterviewView: View {
    @ObservedObject var model: SequenceEditor
    let cues: [NLEMark]
    let finish: () -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = NLEPlayback()
    @State private var edit = StudioInterview([])
    @State private var selected: UUID?
    @State private var search = ""
    @State private var enteringMissing = false
    @State private var missingText = ""
    @State private var vocabulary = ""
    @State private var suggestions = false
    @State private var issue = ""
    @State private var revision: UInt64 = 0
    @State private var languages = [SequenceAutoCaptions.Language]()
    @State private var language: SequenceAutoCaptions.Language?
    @State private var task: Task<Void, Never>?
    @State private var fraction = 0.0
    @State private var pendingTrack: NLETrack?
    @State private var variants = false
    @State private var recut: InterviewRecut?
    @State private var prompt = false
    @State private var confirmTranscription = false
    @AppStorage("StudioInterview.captionStyle") private var stored = Data()

    private var saved: NLETitle? { try? JSONDecoder().decode(NLETitle.self, from: stored) }
    private var duration: Int64 { model.indexed.duration }
    private var active: Int? { edit.units.firstIndex { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Interview", systemImage: "text.word.spacing").font(.title2.bold())
                Menu("Use Source Text…") {
                    ForEach(model.sequence.tracks.filter { $0.kind == .audio && !$0.clips.isEmpty }) { track in
                        Button(track.name) { pendingTrack = track }
                    }
                }.fixedSize().disabled(task != nil)
                let matching = model.project.sequences.filter { InterviewRecut.matches(model.sequence, $0) }
                if !matching.isEmpty {
                    Toggle("Recut matching versions (\(matching.count))", isOn: $variants)
                        .help("Also create independent copies for sequences with matching audio edits. " + matching.map(\.name).joined(separator: ", "))
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                if task != nil {
                    ProgressView("Reading speech locally…", value: fraction).amberControl()
                    Button("Stop") { task?.cancel() }
                } else if languages.isEmpty {
                    Text("No local model available. Import a timed SRT or WebVTT in Edit from Text.").foregroundStyle(.secondary)
                } else {
                    Picker("Installed on this Mac", selection: $language) {
                        ForEach(languages, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }
                    TextField("Names & terms (optional)", text: $vocabulary).frame(maxWidth: 220)
                        .help("Separate up to 50 names or terms with commas. Local recognition hints depend on the model.")
                    Button("Transcribe Words") {
                        if edit.units.isEmpty { recognize() } else { confirmTranscription = true }
                    }.disabled(language == nil || !model.canPreview)
                }
            }
            Group {
                HStack(alignment: .top, spacing: 14) {
                    transcript
                    VStack(alignment: .leading, spacing: 8) {
                        StudioPreview(player: player).frame(height: 124)
                        if let i = active { details(i) }
                        else { Text("Select a word or timed caption to edit it.").foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                        appearance
                    }.frame(width: 322)
                }
                Text("Review Recut keeps graphics, layers and compatible transitions. Rough Cut copies only edited tracks and new captions. Both preserve the original.")
                    .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
                if !issue.isEmpty || player.error != nil {
                    Text(issue.isEmpty ? (player.error ?? "") : issue).foregroundStyle(.orange).lineLimit(2)
                }
                Divider()
                actions
            }.disabled(task != nil)
        }.padding(17).frame(width: 880, height: 610)
        .task {
            revision = model.generation
            model.player.pause()
            load(cues)
            let installed = await SequenceAutoCaptions.languages()
            guard !Task.isCancelled else { return }
            languages = installed
            language = installed.first { $0.locale.language == Locale.current.language } ?? installed.first
        }
        .onDisappear { task?.cancel(); player.shutdown() }
        .confirmationDialog("Load indexed words from this audio track?", isPresented: Binding(get: { pendingTrack != nil }, set: { if !$0 { pendingTrack = nil } }), presenting: pendingTrack) { track in
            Button("Replace Draft") { useSourceText(track) }
        } message: { track in
            Text("Replaces the unsaved draft with fully contained cues on “\(track.name)”. Transcribe recordings or import their timed text in Source Search first.")
        }
        .sheet(item: $recut) { plan in
            VStack(alignment: .leading, spacing: 12) {
                Text("Review Recut").font(.title2.bold())
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(plan.report.indices, id: \.self) { i in
                            Text(plan.report[i]).foregroundColor(plan.report[i].hasPrefix("Check") ? .orange : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Back") { recut = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Create Recut") {
                        recut = nil
                        do {
                            guard revision == model.generation, !model.closed, model.busy == nil else { throw NLEDocument.Failure.conflict }
                            try model.commit(plan.project)
                            model.guideJump = .edit
                            finish()
                        } catch { issue = error.localizedDescription }
                    }.amberPrimary()
                }
            }.padding(20).frame(width: 520, height: 380).guideSection("titles-shorten-an-interview-using-words-and-pauses")
        }
        .confirmationDialog("Replace the current sequence’s subtitles?", isPresented: $prompt) {
            Button("Apply Captions Only") { apply(captionsOnly: true) }
        } message: { Text("Keeps every word, including rows marked for cutting. Picture and sound timing stay intact. Undo restores earlier captions.") }
        .confirmationDialog("Replace the interview draft?", isPresented: $confirmTranscription) {
            Button("Generate New Draft") { recognize() }
        } message: { Text("Project captions stay unchanged until you apply the draft.") }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TextField("Search text", text: $search)
                Toggle("Suggestions only", isOn: $suggestions)
            }
            Group {
                switch edit.analysis {
                case .textOnly: Text("Imported text uses pauses and punctuation. Check speaker turns.")
                case .twoGroups: Text("Two pitch groups suggested. Check speaker turns and flagged words.")
                case .uncertain: Text("Voices too similar or too little speech. Assign speakers manually.")
                }
            }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("Speaker 1", text: $edit.names[0])
                TextField("Speaker 2", text: $edit.names[1])
                Toggle("Show names", isOn: $edit.withNames)
            }
            if let gap = edit.uncovered.first {
                HStack {
                    Text("Possible speech · " + SequenceText.timestamp(gap.lowerBound)).font(.caption)
                    Spacer()
                    Button("Listen") { play([gap]) }
                    Button("Add Text…") { missingText = ""; enteringMissing = true }
                    Button("Skip") { player.pause(); edit.uncovered.removeFirst() }
                }.controlSize(.small)
                .alert("Add missing words", isPresented: $enteringMissing) {
                    TextField("What did you hear?", text: $missingText)
                    Button("Cancel", role: .cancel) {}
                    Button("Add") {
                        do {
                            player.pause()
                            selected = try edit.addMissing(missingText)
                            search = ""
                            suggestions = false
                            issue = ""
                        } catch { issue = error.localizedDescription }
                    }
                } message: { Text("Check the suggested times and speaker after adding the row.") }
            }
            if edit.units.isEmpty {
                ContentUnavailableView("No timed text", systemImage: "captions.bubble",
                    description: Text("Transcribe here or import captions in Edit from Text. Imported lines keep their actual cue boundaries."))
            } else {
                List(selection: $selected) {
                    ForEach(Array(edit.units.enumerated()), id: \.element.id) { i, unit in
                        if (!suggestions || unit.filler || unit.weakVoice || unit.weakText || edit.pause(before: i) != nil) &&
                            (search.isEmpty || unit.cue.text.localizedCaseInsensitiveContains(search)) {
                            line(i, unit).tag(unit.id)
                        }
                    }
                }
            }
            Text("\(edit.units.count) timed segments · \(edit.excluded.count) cuts · \(edit.shortenBefore.count) shorter pauses")
                .font(.caption.monospacedDigit())
        }
    }

    private func line(_ i: Int, _ unit: StudioInterview.Unit) -> some View {
        let cue = unit.cue
        return VStack(alignment: .leading, spacing: 4) {
            if let gap = edit.pause(before: i) {
                HStack {
                    Button("Pause · " + SequenceText.timestamp(gap.upperBound - gap.lowerBound)) { play([gap]) }
                    Spacer()
                    Toggle("Shorten", isOn: mark(unit.id, pause: true))
                }.foregroundStyle(.secondary)
            }
            HStack {
                Button(SequenceText.timestamp(cue.start)) {
                    selected = unit.id
                    play([cue.start..<cue.end])
                }.monospacedDigit()
                Text(edit.names[unit.speaker]).foregroundStyle(.secondary).lineLimit(1).frame(width: 78, alignment: .leading)
                Text(cue.text).strikethrough(edit.excluded.contains(unit.id)).lineLimit(2)
                Spacer()
                if unit.weakText || unit.weakVoice {
                    Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                        .help(unit.weakText ? (unit.weakVoice ? "Check word and speaker" : "Check word") : "Check speaker")
                }
                if unit.filler { Text("Filler").foregroundStyle(.orange) }
                Toggle("Cut", isOn: mark(unit.id, pause: false))
            }
        }.font(.caption).buttonStyle(.borderless).toggleStyle(.checkbox)
    }

    private func mark(_ id: UUID, pause: Bool) -> Binding<Bool> {
        Binding(get: { (pause ? edit.shortenBefore : edit.excluded).contains(id) }, set: { value in
            if pause {
                if value { edit.shortenBefore.insert(id) } else { edit.shortenBefore.remove(id) }
            } else {
                if value { edit.excluded.insert(id) } else { edit.excluded.remove(id) }
            }
            issue = ""
            player.pause()
        })
    }

    private func details(_ i: Int) -> some View {
        let unit = edit.units[i]
        let cue = unit.cue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Speaker", selection: Binding(get: { unit.speaker }, set: {
                    edit.units[i].speaker = $0
                    edit.units[i].weakVoice = false
                })) {
                    ForEach(0..<2, id: \.self) { n in Text(edit.names[n]).tag(n) }
                }
                Button("Switch Turn") { edit.changeTurn(at: i) }.help("Switch this row and the rest of the same turn")
            }
            if unit.weakVoice || unit.weakText {
                Button(unit.weakText ? (unit.weakVoice ? "Confirm Word and Speaker" : "Confirm Word") : "Confirm Speaker") {
                    edit.units[i].weakVoice = false
                    edit.units[i].weakText = false
                }
            }
            TextField("Caption text", text: $edit.units[i].cue.text, axis: .vertical).lineLimit(1...2)
            HStack {
                boundary(i, end: false)
                boundary(i, end: true)
            }
            HStack {
                Button("Listen ±0.3 s") {
                    let head = 300 * StudioInterview.ms
                    play([max(0, cue.start - head)..<(cue.end + min(head, duration - cue.end))])
                }
                if let clip = model.sequence.tracks.lazy.filter({ $0.kind == .audio }).flatMap(\.clips)
                    .first(where: { $0.localTime(at: cue.start) != nil }), let local = clip.sourceTime(at: cue.start) {
                    Text("Source " + SequenceText.timestamp(local)).font(.caption.monospacedDigit())
                        .help(model.project.sources.first { $0.id == clip.sourceID }?.url.lastPathComponent ?? "")
                }
            }
        }.id(unit.id)
    }

    private func boundary(_ i: Int, end: Bool) -> some View {
        let cue = edit.units[i].cue
        let tick = end ? cue.end : cue.start
        let step = StudioInterview.ms
        return Stepper((end ? "Out " : "In ") + SequenceText.timestamp(tick), value: Binding<Int64>(get: { tick }, set: { value in
            if end { edit.units[i].cue.end = min(duration, max(cue.start + step, value)) }
            else { edit.units[i].cue.start = max(0, min(cue.end - step, value)) }
            if edit.pause(before: i) == nil { edit.shortenBefore.remove(cue.id) }
            if edit.units.indices.contains(i+1), edit.pause(before: i+1) == nil { edit.shortenBefore.remove(edit.units[i+1].id) }
        }), in: 0...duration, step: Int(10 * step)).font(.caption.monospacedDigit()).help("Adjust by 10 ms")
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Subtitle style", selection: $edit.style) {
                ForEach(StudioInterview.Style.allCases, id: \.self) { style in
                    Text(style.rawValue).tag(style).disabled(style == .saved && saved == nil)
                }
            }
            HStack {
                Button("Save Selected Style") {
                    guard let active, let style = edit.units[active].cue.title, style.valid,
                          let data = try? JSONEncoder().encode(style) else { return }
                    stored = data
                    edit.style = .saved
                }.disabled(active.flatMap { edit.units[$0].cue.title } == nil)
                    .help("Reuse the selected project subtitle’s custom style in another interview.")
                Toggle("Burn in", isOn: $edit.burn)
            }
        }
    }

    private var actions: some View {
        HStack {
            Stepper("Margin \(edit.handleMS) ms", value: $edit.handleMS, in: 0...500, step: 10)
                .help("Leave this much silence at each side of a pause. Extend word cuts into nearby silence.")
            Button("Clear Cuts") { edit.shortenBefore = []; edit.excluded = [] }
            Spacer()
            Button(player.playing ? "Stop" : "Audition Cut") {
                if player.playing { player.pause(); return }
                do { play(try edit.ranges(duration: duration, frame: model.tick)) }
                catch { issue = error.localizedDescription }
            }
            Button("Captions Only…") { prompt = true }
            Button("Rough Cut") { apply(captionsOnly: false) }
            Button("Review Recut…") {
                player.pause()
                do {
                    guard revision == model.generation else { throw NLEDocument.Failure.conflict }
                    recut = try InterviewRecut(model.project, index: model.sequenceIndex, edit: edit, saved: saved, variants: variants)
                } catch { issue = error.localizedDescription }
            }.amberPrimary()
        }.disabled(edit.units.isEmpty)
    }

    private func load(_ words: [NLEMark]) {
        selected = nil
        edit = StudioInterview(words)
        selected = edit.units.first?.id
        issue = ""
        search = ""
        suggestions = false
    }

    private func play(_ ranges: [Range<Int64>]) {
        guard let start = ranges.first?.lowerBound else { return }
        player.load(model.project, sequenceID: model.sequence.id, at: start)
        player.play(ranges: ranges)
        issue = ""
    }

    private func useSourceText(_ track: NLETrack) {
        guard task == nil else { return }
        player.pause()
        let project = model.project
        fraction = 0
        task = Task {
            defer { task = nil }
            do {
                let index = try await StudioSourceIndex.load(ReviewStore.storageDirectory)
                let words = try await index.mapped(track, project: project)
                try Task.checkCancellation()
                guard model.generation == revision, !model.closed else { throw NLEDocument.Failure.conflict }
                load(words)
                edit.withNames = false
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    private func recognize() {
        guard task == nil, let language else { return }
        player.pause()
        let project = model.project, sequence = model.sequence
        fraction = 0
        task = Task {
            defer { task = nil }
            do {
                try SequenceAutoCaptions.checkMix(sequence, offline: model.offline)
                let voice = StudioVoiceScan()
                let terms = vocabulary.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let words = try await SequenceAutoCaptions.transcribe(project: project, sequence: sequence,
                    language: language, limit: 10_000, wordTimes: true, voice: voice, vocabulary: terms) { fraction = $0 }
                let proposed = try await voice.draft(words)
                try Task.checkCancellation()
                guard model.generation == revision, !model.closed else { throw NLEDocument.Failure.conflict }
                load(words)
                edit = proposed
            } catch is CancellationError {} catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func apply(captionsOnly: Bool) {
        do {
            guard model.generation == revision, !model.closed, model.busy == nil else { throw NLEDocument.Failure.conflict }
            player.pause()
            var next = model.project
            if captionsOnly {
                var copy = edit
                copy.excluded = []
                copy.shortenBefore = []
                _ = try copy.ranges(duration: duration, frame: model.tick)
                let captions = try copy.captions(model.sequence.settings, saved: saved)
                next.sequences[model.sequenceIndex].marks.removeAll { $0.anchor == .sequence && $0.subtitle == true }
                next.sequences[model.sequenceIndex].marks += captions
            } else {
                let rough = try edit.roughCut(model.sequence, saved: saved)
                next.sequences.append(rough)
                next.activeSequenceID = rough.id
            }
            try model.commit(next)
            if !captionsOnly { model.guideJump = .edit }
            finish()
        } catch { issue = error.localizedDescription }
    }
}
