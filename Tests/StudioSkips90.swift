// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
@testable import PlayerCore

@main @MainActor enum StudioSkips90 {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL.currentDirectory().standardizedFileURL
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == root.appending(path:"profile").path else { exit(2) }
        let store = NLEDocumentStore(directory: ReviewStore.storageDirectory)
        var project = try store.inspect(URL(fileURLWithPath:CommandLine.arguments[1])).project
        let key = root.appending(path:"project-id")
        let mode = CommandLine.arguments[2]
        if mode == "skip" { try UUID().uuidString.write(to:key, atomically:true, encoding:.utf8) }
        project.id = UUID(uuidString:try String(contentsOf:key, encoding:.utf8))!
        let model = try SequenceEditor(project, store:store, pristine:true)
        for _ in 0..<80 where model.checkingMedia { try await Task.sleep(for:.milliseconds(30)) }
        let a = project.sources[0], b = project.sources[1]
        let ordered = [a,b].map { SequenceLibrary.Item(id:$0.id,url:$0.url,identity:nil) }
        model.libraryPicked = ordered
        let selected = StudioEvidence(picked:true, library:true, count:2, plan:"Music Video")
        var blocked = selected
        blocked.unavailable = true
        let check = StudioEvidence(timeline:true,finishing:true,canExport:true,count:2)
        let review = StudioEvidence(library:true,unreviewed:6,count:6)
        model.visibleReferences = ordered
        func next(_ e: StudioEvidence) -> StudioEvidence.Hint? { model.nextAdvice(e,gap:nil,microphone:nil) }
        func skip(_ hint: StudioEvidence.Hint, _ e: StudioEvidence) {
            model.skipAdvice(hint,e,gap:nil,microphone:nil)
        }
        model.offline = [a.id]
        if mode == "skip" {
            precondition(next(blocked) == .relink)
            skip(.relink,blocked)
            model.offline.insert(UUID())
            precondition(next(blocked) == nil)
            precondition(next(selected) == .start)
            skip(.start,selected)
            skip(.check,check)
            skip(.review,review)
            precondition(StudioMemory.load(project).pages[model.sequence.id]?.skips.count == 4)
            print("PASS priority, immediate persistence and irrelevant offline source")
        } else if mode == "reopen" {
            precondition(next(blocked) == nil && next(selected) == nil && next(check) == nil)
            precondition(next(review) != .review)
            model.offline = [b.id]
            precondition(next(blocked) == .relink)
            model.libraryPicked.reverse()
            precondition(next(selected) == .start)
            model.visibleReferences[0].id = UUID()
            precondition(next(review) == .review)
            model.guideVisible.toggle()
            precondition(next(check) == nil)
            model.update { doc, i in doc.sequences[i].tracks[0].clips[0].opacity = 0.6 }
            precondition(next(check) == .check)
            model.restoreAdvice()
            print("PASS process restart, reactivation for new blocker, ordered picks, same-size replacement and same-length edit")
        } else {
            precondition(next(selected) == .start && next(blocked) == .relink)
            print("PASS reset survived second restart")
        }
        UserDefaults.standard.synchronize()
        // Deliberately omit shutdown: the action itself must have saved the decision.
    }
}
