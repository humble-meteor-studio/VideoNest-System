// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum CheckInterview79 {
    static func main() async {
        do { try await run(); print("PASS") }
        catch { print("FAIL", error); exit(1) }
    }
    static func capture(_ view:some View,_ filename:String,_ width:CGFloat,_ height:CGFloat) async throws {
        let surface = NSHostingView(rootView:view.background(Color(nsColor:.windowBackgroundColor)).preferredColorScheme(.dark))
        let window = NSWindow(contentRect:.init(x:0,y:0,width:width,height:height),styleMask:[.titled],backing:.buffered,defer:false)
        window.alphaValue = 0;window.ignoresMouseEvents = true;window.contentView = surface
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await Task.sleep(for:.milliseconds(800))
        surface.layoutSubtreeIfNeeded()
        let rep = surface.bitmapImageRepForCachingDisplay(in:surface.bounds)!
        surface.cacheDisplay(in:surface.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:URL.currentDirectory().appending(path:filename))
    }
    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory()
        let media = try await NLEImport.scan(root.appending(path:"movie.mov"))
        let time = NLETime.scale
        let key = media.fingerprint!
        let profile = root.appending(path:UUID().uuidString)
        let catalog = try await StudioSourceIndex.load(profile)
        var entry = StudioSourceIndex.Entry(location: media.url, duration: media.duration,
              words: [.init(start: time, end: 2*time, text: "Hej"),
                      .init(start: 2*time,end: 3*time,text: "Daniell")])
        let first = try await catalog.saving(profile, key: key, entry:entry)
        entry.words[1].text = "Daniel"
        let second = try await first.saving(profile, key:key, entry:entry)
        do {
            _ = try await first.saving(profile, key:key, entry:nil)
            preconditionFailure("stale writer succeeded")
        } catch NLEDocument.Failure.conflict {}
        let loaded = try await StudioSourceIndex.load(profile)
        let hits = try await loaded.hits("HEJ Daniel",sources:[media.url:key])
        precondition(hits.count == 1 && hits[0].line.text == "Hej Daniel" && hits[0].line.end == time*3)
        print("PASS two-word search after save, correction, conflict and reload")
        let monitor = SourceMonitor()
        monitor.open(media, marks:hits[0].line.start..<hits[0].line.end)
        for _ in 0..<100 {
            if monitor.ready || monitor.error != nil { break }
            try await Task.sleep(for:.milliseconds(75))
        }
        print("Source",monitor.ready,monitor.error ?? "",monitor.position)
        guard monitor.ready, monitor.position == media.presentationTime(at: time), monitor.output == 3*time else { throw NLEDocument.Failure.invalid }
        monitor.close()
        if CommandLine.arguments.last != "skipImages" {
            entry.images = try await StudioSourceIndex.images(media) { _ in }
            let visual = try await second.saving(profile, key:key, entry:entry)
            let found = try await visual.hits("hund", sources:[media.url:key])
            print("Vision", entry.images.count, "sampled frames with labels, dog",found.count)
            guard !entry.images.isEmpty else { throw NLEDocument.Failure.invalid }
        }
        let audio = try await NLEImport.scan(root.appending(path:"voice.wav"))
        if let lang = await SequenceAutoCaptions.languages().first(where: { $0.locale.identifier.hasPrefix("en") }) {
            let words = try await StudioSourceIndex.transcript(audio, language:lang) { _ in }
            print("Speech", lang.name, words.count)
            precondition(!words.isEmpty)
        } else { print("No installed English model") }
        let one = UUID(), two = UUID()
        let v = NLEClip(sourceID:media.id,start:0,sourceIn:0,sourceOut:5*time,linkID:one)
        var v2 = NLEClip(sourceID:media.id,start:5*time,sourceIn:10*time,sourceOut:15*time,linkID:two)
        v2.transition = .init(kind:.dissolve,duration:time/2)
        var a = v, b = v2
        a.id = UUID()
        b.id = UUID()
        b.transition = nil
        b.audioCrossfade = time/2
        b.audio = .init(fadeOut:time/4)
        let title = NLEMark(anchor:.sequence,start:6*time,end:8*time,text:"Guest",isTitle:true,title:NLETitle())
        let chapter = NLEMark(anchor:.clip(v.id),start:3*time,end:4*time,text:"Chapter")
        let cues = [1,2,7].map { n in NLEMark(anchor:.sequence,start:Int64(n)*time,end:Int64(n+1)*time,text:"Word",subtitle:true) }
        let seq = NLESequence(name:"Edit",tracks:[.init(name:"V1",kind:.video,clips:[v,v2]),.init(name:"A1",kind:.audio,clips:[a,b])],
            marks:[title,chapter]+cues,pictureLayers:[.init(start:time,end:6*time,effect:.init(kind:.mono))])
        let doc = NLEProject(sources:[media],sequences:[seq],activeSequenceID:seq.id)
        var edit = StudioInterview(cues)
        edit.excluded = [cues[1].id]
        edit.handleMS = 0
        let plan = try InterviewRecut(doc,index:0,edit:edit,saved:nil)
        let copy = plan.project.sequences[1]
        precondition(copy.duration == 9*time && copy.pictureLayers?.first?.end == 5*time)
        precondition(copy.marks.first(where: { $0.text == "Guest" })?.start == 5*time)
        precondition(copy.marks.first(where: { $0.text == "Chapter" })?.start == 0)
        precondition(copy.marks.contains { $0.subtitle == true && $0.start == 6*time })
        precondition(copy.tracks[0].clips.last?.transition == v2.transition)
        precondition(copy.tracks[1].clips.last?.audioCrossfade == time/2 && copy.tracks[1].clips.last?.audio?.fadeOut == time/4)
        let transcript = try await loaded.mapped(seq.tracks[1], project:doc)
        precondition(transcript.count == 2 && transcript[1].text == "Daniel")
        var trimmed = seq.tracks[1]
        trimmed.clips[0].sourceIn = time
        trimmed.clips[0].duration -= time
        let mapped = try await loaded.mapped(trimmed,project:doc)
        precondition(mapped.first?.start == 0 && mapped.last?.start == time)
        trimmed.clips[0].reverse = true
        do {
            _ = try await loaded.mapped(trimmed,project:doc)
            preconditionFailure("Accepted reversed words")
        } catch is SequenceText.Failure {}
        var versions = doc
        var portrait = seq.duplicate()
        portrait.name = "Portrait"
        portrait.settings.width = 1080
        portrait.settings.height = 1920
        versions.sequences.append(portrait)
        var different = seq.duplicate()
        different.tracks[1].clips[1].audio?.offset = time/5
        versions.sequences.append(different)
        let all = try InterviewRecut(versions,index:0,edit:edit,saved:nil,variants:true)
        precondition(all.project.sequences.count == 5 && all.project.sequences[4].settings.width == 1080)
        precondition(all.project.sequences[4].duration == 9*time && all.project.sequences[4].marks.contains { $0.text == "Guest" && $0.start == 5*time })
        var combined = try NLEHistory(project:versions)
        try combined.replace(all.project)
        combined.undo()
        precondition(combined.project == versions)
        print("PASS indexed transcript into edited audio track, reversed words blocked, matching landscape + portrait recut, incompatible version skipped and both copies undone")
        var history = try NLEHistory(project:doc)
        try history.replace(plan.project)
        history.undo()
        precondition(history.project == doc)
        history.redo()
        precondition(history.project == plan.project && history.project.sequences.first == seq)
        let store = NLEDocumentStore(directory: profile)
        let url = profile.appending(path:"recut.vnedit")
        _ = try store.save(history.project,to:url,replacing:nil)
        let reopened = try store.open(url)
        precondition(reopened.project == history.project)
        edit.units[1].cue.start = 5*time
        edit.units[1].cue.end = 6*time
        let conflict = try InterviewRecut(doc,index:0,edit:edit,saved:nil)
        precondition(conflict.report.contains(where: { $0.hasPrefix("Check · 2 transitions") }))
        let example = root.appending(path:"profile")
        let current = try await StudioSourceIndex.load(example)
        _ = try await current.saving(example,key:key,entry:entry)
        let editor = try SequenceEditor(versions,store:NLEDocumentStore(directory:example))
        defer { editor.shutdown(discard:true) }
        try await capture(StudioInterviewView(model:editor,cues:cues,finish:{}),"interview.png",880,610)
        try await capture(StudioSourceSearch(model:editor),"search.png",860,550)
        print("PASS recut with graphics, marks, layer, captions, linked AV, crossfade, music fade, dissolve, undo/redo, reopen, conflict warning")
    }
}
