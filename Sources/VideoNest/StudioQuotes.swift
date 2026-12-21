// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

enum StudioExcerpt {
    static func cutting(_ source: NLESequence, ranges: [Range<Int64>]) throws -> NLESequence {
        guard !ranges.isEmpty else { throw NLEProject.Failure.invalidEdit }
        var result = source.duplicate()
        result.name = String(source.name.prefix(36)) + " · Selects"
        result.marks = []
        result.pictureLayers = nil
        result.resumePosition = 0
        for i in result.tracks.indices { result.tracks[i].clips = [] }
        var offset: Int64 = 0
        for range in ranges {
            guard range.lowerBound >= 0, range.upperBound <= source.duration,
                  !range.isEmpty, offset <= Int64.max - (range.upperBound - range.lowerBound)
            else { throw NLEProject.Failure.invalidEdit }
            let copy = source.duplicate()
            for row in copy.tracks.indices {
                for clip in copy.tracks[row].clips {
                    let lo = max(range.lowerBound, clip.start)
                    let hi = min(range.upperBound, clip.end)
                    guard hi > lo else { continue }
                    var piece = try clip.ranged(lo, hi)
                    piece.start = offset + (lo - range.lowerBound)
                    piece.transition = nil
                    piece.audioCrossfade = nil
                    piece.nestedSequence = nil
                    piece.nestedTrack = nil
                    piece.groupID = nil
                    piece.syncID = nil
                    piece.syncOffset = nil
                    result.tracks[row].clips.append(piece)
                }
            }
            for var cue in copy.marks where cue.anchor == .sequence && cue.subtitle == true {
                let lo = max(range.lowerBound, cue.start), hi = min(range.upperBound, cue.end)
                guard hi > lo else { continue }
                cue.start = offset + (lo - range.lowerBound)
                cue.end = offset + (hi - range.lowerBound)
                result.marks.append(cue)
            }
            offset += range.upperBound - range.lowerBound
        }
        guard result.duration > 0 else { throw SequenceImport.Issue("No clips cover the selected quotes.") }
        return result
    }
}

struct StudioQuotes: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var interview = false
    @State private var transcript = [NLEMark]()
    @State private var picks = [NLEMark]()
    @State private var search = ""
    @State private var label = ""
    @State private var margin = 0.1
    @State private var issue = ""
    @State private var position: Int64 = 0
    @StateObject private var preview = NLEPlayback()
    private var ranges: [Range<Int64>] {
        let handle = SequenceImport.ticks(margin)
        let end = model.indexed.duration
        return picks.map { max(0, $0.start - handle)..<min(end, $0.end + min(handle,end - $0.end)) }
    }
    private func importText() {
        let panel = NSOpenPanel()
        panel.title = "Timed transcript · SRT or WebVTT"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let cues = try SequenceText.input(url)
            guard cues.allSatisfy({ $0.start >= 0 && $0.start < $0.end && $0.end <= model.indexed.duration }) else {
                throw SequenceImport.Issue("Some cues lie outside the current sequence.")
            }
            transcript = cues
            issue = ""
        } catch { issue = error.localizedDescription }
    }
    private func audition(_ ranges: [Range<Int64>]) {
        guard let start = ranges.first?.lowerBound else { return }
        preview.load(model.project, sequenceID: model.sequence.id, at: start)
        preview.play(ranges: ranges)
    }
    private func assemble() {
        do {
            let next = try StudioExcerpt.cutting(model.sequence, ranges: ranges)
            var doc = model.project
            doc.sequences.append(next)
            doc.activeSequenceID = next.id
            try model.commit(doc)
            dismiss()
            model.guideJump = .edit
        } catch { issue = error.localizedDescription }
    }
    private var transcriptList: some View {
        VStack {
            TextField("Search timed transcript", text: $search)
            List {
                ForEach(Array(transcript.enumerated()),id:\.element.id) { index, cue in
                    if search.isEmpty || cue.text.localizedCaseInsensitiveContains(search) {
                        if index > 0 && cue.start - transcript[index-1].end > NLETime.scale {
                            Button("Review possible pause · " + SequenceText.timestamp(cue.start - transcript[index-1].end)) {
                                audition([transcript[index-1].end..<cue.start])
                            }
                        }
                        HStack {
                            Button(SequenceText.timestamp(cue.start)) { audition([cue.start..<cue.end]) }
                            Text(cue.text)
                            Spacer()
                            Button("Add", systemImage:"plus") { picks.append(cue) }.labelStyle(.iconOnly)
                                .disabled(picks.contains { $0.id == cue.id })
                        }.buttonStyle(.borderless)
                    }
                }
            }
            HStack {
                TextField("Manual quote label", text: $label)
                Button("Use In–Out") {
                    if let end = model.outPoint, end <= model.indexed.duration, end > model.inPoint, model.inPoint >= 0 {
                        picks.append(NLEMark(anchor: .sequence, start: model.inPoint, end: end, text: label))
                    } else { issue = "Mark In and Out on the timeline first." }
                }
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Edit from Text").font(.title2.bold())
                Spacer()
                Button("Interview · Words & Pauses…") { preview.pause(); interview = true }
                Button("Import Transcript…") { importText() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Create captions locally in Titles or import a timed transcript. Each selection uses actual segment boundaries.")
            HStack {
                transcriptList
                VStack {
                    StudioPreview(player: preview).frame(height: 140)
                    List {
                        ForEach(Array(picks.enumerated()),id:\.element.id) { index, cue in
                            HStack {
                                Text(cue.text).lineLimit(1)
                                Spacer()
                                Button("Earlier",systemImage:"chevron.up") { picks.swapAt(index,index-1) }.disabled(index==0)
                                Button("Later",systemImage:"chevron.down") { picks.swapAt(index,index+1) }.disabled(index+1 >= picks.count)
                                Button("Remove",systemImage:"minus.circle") { picks.remove(at:index) }
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }.frame(width: 336)
            }
            Text("A new rough cut keeps picture, audio and captions. Transitions, titles and overlays stay in the original.")
                .foregroundStyle(.secondary)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            HStack {
                Stepper("Margin \(margin, specifier: "%.1f") s", value:$margin, in:0...2, step:0.1)
                Spacer()
                Button(preview.playing ? "Stop" : "Audition Order") {
                    if preview.playing { preview.pause() } else { audition(ranges) }
                }
                Button("Create Sequence") { assemble() }.amberPrimary()
            }.disabled(picks.isEmpty && !preview.playing)
        }.padding(16).frame(width: 835,height: 520)
            .onAppear {
                transcript = model.sequence.marks.filter { $0.anchor == .sequence && $0.subtitle == true &&
                    $0.start >= 0 && $0.end > $0.start && $0.end <= model.indexed.duration }.sorted { $0.start < $1.start }
            }.onDisappear { preview.shutdown() }
            .sheet(isPresented: $interview) {
                StudioInterviewView(model: model, cues: transcript) {
                    interview = false
                    dismiss()
                }.guideSection("titles-shorten-an-interview-using-words-and-pauses")
            }
    }
}

struct StudioBeats: View {
    @ObservedObject var model: SequenceEditor
    @Environment(\.dismiss) private var dismiss
    @State private var tempo = 120
    @State private var count = 16
    var body: some View {
        let origin = model.player.position
        let times = (0..<count).map { origin + Int64($0) * NLETime.scale * 60 / Int64(tempo) }.filter { $0 < model.indexed.duration }
        VStack(alignment: .leading,spacing: 14) {
            Text("Beat Markers").font(.title2.bold())
            Text("Set the first beat at the playhead. Review the grid before adding markers.")
            Stepper("\(tempo) BPM", value:$tempo, in:30...300)
            Stepper("\(count) beats", value:$count, in:1...256)
            Text(times.prefix(5).map { SequenceText.timestamp($0) }.joined(separator:" · ")).font(.caption.monospaced())
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add \(times.count) Markers") {
                    model.update { doc, i in
                        for (n,t) in times.enumerated() {
                            doc.sequences[i].marks.append(NLEMark(anchor:.sequence,start:t,end:min(model.indexed.duration,t+model.tick),text:"Beat \(n+1)"))
                        }
                    }
                    dismiss()
                }.amberPrimary().disabled(times.isEmpty)
            }
        }.padding(22).frame(width:480)
    }
}
