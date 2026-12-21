// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreImage
import AppKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum Guidance90 {
    struct Fault: Error { let message: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Fault(message: why) }
    }
    static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw Fault(message: "Unsafe operation accepted")
    }
    static func main() async {
        do { try await run() } catch { print("FAIL", error, error.localizedDescription); exit(1) }
    }
    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path: "profile").path else {
            throw Fault(message: "Use Guidance90.sh")
        }
        let a = root.appending(path: "Interview.mov"), b = root.appending(path: "Cutaway.mov")
        let hidden = root.appending(path: "Hidden.mov")
        let proposal = KeptProposal(selection: [a,hidden,b], visible: [b,a], cameras: 0,
            ids: Dictionary(uniqueKeysWithValues: [a,b,hidden].map { ($0, ReviewStore.identity(for: $0)!) }))
        try check(proposal.visible == [a,b] && proposal.hidden == 1, "hidden Keep")
        let kept = try await ProjectLaunch.selection(proposal.visible, expectedIDs: proposal.ids)
        try check(kept.sources.map(\.url) == [a,b], "Keep order")
        print("PASS visible Keep in review order, hidden excluded")
        let t = NLETime.scale
        let first = StudioCard(item: .init(url: a, identity: try MediaIdentity(a)), range: 0..<6)
        let second = StudioCard(item: .init(url: b, identity: try MediaIdentity(b)), range: 6..<7)
        var empty = ProjectLaunch.emptyProject()
        empty.sequences[0].settings = NLESettings(width: 320, height: 180)
        var p = try await StudioCard.assemble([first,second], project: empty,
            index: 0, newSequence: false, routing: .init(), motion: false)
        var history = try NLEHistory(project: empty)
        try history.replace(p)
        history.undo()
        try check(history.project == empty, "whole board undo")
        history.redo()
        try check(history.project == p && p.sequences[0].duration == 7*t, "board redo")
        let identity = UUID()
        history.reidentify(identity)
        history.undo()
        try check(history.project.id == identity, "Save As undo identity")
        history.redo()
        try check(history.project.id == identity, "Save As redo identity")
        let extra = try await StudioCard.assemble([second,first], project: p, index: 0,
            newSequence: true, routing: .init(), motion: false)
        try check(extra.sequences[0] == p.sequences[0] && extra.sequences[1].tracks[0].clips.first?.sourceIn == 6*t,
                  "new sequence order")
        let changed = StudioCard(item: .init(url: a, identity: nil))
        do {
            _ = try await StudioCard.assemble([second,changed], project: empty, index: 0,
                newSequence: false, routing: .init(), motion: false)
            throw Fault(message: "missing identity inserted")
        } catch let error as Fault { throw error }
        catch { print("PASS storyboard intervals, undo/redo, separate sequence, Save As identity and changed source rejection") }
        var audio = NLEAudioSettings()
        audio.studio = StudioSound(mapping: .split, routes: [.init(name:"Host",denoise:0.6),.init(name:"Guest")])
        p.sequences[0].tracks[2].clips[0].audio = audio
        p.sequences[0].tracks[0].clips[0].adjustments = NLEAdjustments(exposure: 0.1)
        let long = p.sequences[0]
        let quotes = [2*t..<3*t, 0..<t, 4*t..<5*t]
        var short = try StudioExcerpt.cutting(long, ranges: quotes + [6*t..<7*t])
        short.marks.append(SequenceText.Template.right.cue(at: 0, duration: short.duration, settings: short.settings)!)
        let video = short.tracks[0].clips, sound = short.tracks[2].clips
        try check(video.map(\.sourceIn) == [2*t,0,4*t,6*t] && video.map(\.start) == [0,t,2*t,3*t], "quote order")
        try check(sound.map(\.linkID) == video.map(\.linkID) && sound.allSatisfy { $0.linkID != nil },
                  "missing links")
        try check(sound.prefix(3).allSatisfy { $0.audio == audio }, "lost isolated microphones")
        try check(video.prefix(3).allSatisfy { $0.adjustments?.exposure == 0.1 }, "lost color")
        try reject { _ = try StudioExcerpt.cutting(long, ranges: [6*t..<8*t]) }
        let note = StudioNote(long, at: 0, text: "Recheck first line")!
        let reused = try StudioExcerpt.cutting(long, ranges: [0..<t,0..<t])
        try check(note.matches(short) == [t] && note.matches(reused) == [0,t], "ambiguous or shifted note")
        var chosen = StudioNote(reused, at: t, text: "Pinned")!
        chosen.explicitClip = true
        try check(chosen.revision != nil && chosen.matches(reused) == [t], "manual re-anchor")
        try check(StudioNote(long, at: 3*t, text: "Absent")!.matches(short).isEmpty, "orphan note wrongly attached")
        print("PASS 3 ordered quotes and cutaway, links, per-mic settings, color, invalid interval, absent/shifted/reused anchor")
        var edited = p
        edited.sequences.append(short)
        edited.activeSequenceID = short.id
        try history.replace(p)
        try history.replace(edited)
        history.undo()
        try check(history.project == p, "undo excerpt")
        history.redo()
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        let saved = try store.save(history.project, to: root.appending(path: "Interview.vnedit"))
        let reopened = try store.open(saved.revision.url)
        try check(reopened.project == edited && reopened.project.sequences[0] == long, "lost original sequence")
        var memory = StudioMemory()
        memory.pages[short.id] = .init(tool: .audio, position: t, selection: [sound[0].id], skips: ["music":"fixed"])
        memory.notes = [note]
        memory.save(edited)
        let restored = StudioMemory.load(reopened.project)
        try check(restored.notes.first?.id == note.id && restored.pages[short.id]?.skips["music"] == "fixed"
                  && StudioMemory.resumeTitle(for: reopened.project) == "Continue Audio Mixing", "resume")
        try checkSmartLibrary(edited, a, hidden)
        let editor = try SequenceEditor(reopened.project, file: reopened, store: store)
        defer { editor.shutdown(discard: true) }
        try check(editor.initialWorkspace == .audio && editor.selection.contains(sound[0].id), "session restoration")
        for plan in ["Interview","Music Video","Freeform"] {
            editor.studioMemory.plan = plan
            try check(editor.effectivePlan == plan && editor.project == edited, "plan changed timeline")
        }
        let report = StudioCheck.Report(findings: [.init(text:"Alert",tick:t,clip:sound[0].id,tool:.audio)],
                                         revision:"test revision",key:"test")
        editor.outputChoice.sequence = short.id
        editor.rememberCheck(report)
        editor.outputChoice.filter = "Open"
        editor.outputChoice.returnID = report.findings[0].id
        editor.leaveCheck()
        let previous = StudioMemory.load(edited).pages[short.id]?.lastCheck
        try check(previous?.filter == "Open" && previous?.lastIssue == report.findings[0].id &&
                  previous?.findings == 1 && editor.outputChoice.result == nil, "stale check restoration")
        history.reidentify(UUID())
        try check(StudioMemory.load(history.project).notes.isEmpty, "cross-project notes")
        print("PASS title, original sequence preserved, undo/redo, save + reopen, session and project isolation")
    }

    static func checkSmartLibrary(_ project: NLEProject, _ original: URL, _ backup: URL) throws {
        var library = SequenceLibrary()
        let id = project.sources[0].id
        try library.rebuild(project: project, offline: [id])
        let offline = library.results(query:"", filter:.missing, group:nil, stars:0)
        try check(offline.count == 1 && offline[0].item.url == original, "offline filter")
        let linked = try library.relink(offline[0].item, to:backup, project:project)
        try library.rebuild(project: linked, offline: [])
        try check(linked.sequences == project.sequences && linked.sources[0].url == backup &&
                  library.results(query:"", filter:.missing, group:nil, stars:0).isEmpty, "relink")
        let item = library.rows.first { $0.item.url == backup }!.item
        try library.change(item) { $0.rating = 4 }
        try library.rebuild(project: linked, offline: [])
        let labels = [backup.path: StudioMemory.LabelInfo(day:"Tuesday",camera:"A",tags:"lead")]
        var rule = StudioMemory.Collection(name:"Picks",search:"tuesday lead",filter:SequenceLibrary.Filter.used.rawValue,
                                           stars:4,group:nil,proxyOnly:false)
        try check(rule.matches(library, project:linked, labels:labels).map(\.id) == [id], "saved rule")
        rule.proxyOnly = true
        try check(rule.matches(library, project:linked, labels:labels).isEmpty, "unexpected proxy")
        var variant = linked
        let src = linked.sources[0]
        variant.sources[0].variants = [.init(kind:.proxy,url:original,originalFingerprint:src.fingerprint!,
            fingerprint:src.fingerprint!,duration:src.duration,segments:[.init(originalStart:0,originalEnd:src.duration,copyStart:0)])]
        try check(rule.matches(library, project:variant, labels:labels).map(\.id) == [id], "proxy filter")
        try library.change(item) { $0.rating = 2 }
        try library.rebuild(project: variant,offline:[id])
        try check(rule.matches(library, project:variant, labels:labels).isEmpty &&
            library.results(query:"", filter:.missing, group:nil, stars:0).map(\.id) == [id], "offline source behind proxy")
        print("PASS identity-preserving relink, dynamic metadata + ratings + proxy filters, missing original exposed")
    }
}
