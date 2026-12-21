// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import AVFoundation

@main @MainActor struct EnhancedEditChecks {
    struct Failure: Error { let message: String }
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Failure(message: label) }
    }
    static func settle(_ editor: ClipEditor) async throws {
        let stop = ContinuousClock.now.advanced(by: .seconds(60))
        while editor.busy != nil {
            try check(.now < stop, "timeout")
            try await Task.sleep(for: .milliseconds(15))
        }
        try check(editor.error == nil, editor.error ?? "editor failed")
    }
    static func main() async {
        do {
            try check(root.lastPathComponent.hasPrefix("vn-enhanced."), "Run via EnhancedEdit.sh")
            NSApplication.shared.setActivationPolicy(.prohibited)
            for (input, value) in [("0", 0.0), ("01:02:03.125", 3723.125), ("62:03,125", 3723.125), (" 2.5 ", 2.5)] {
                try check(EditClock.parse(input) == value, input)
            }
            for bad in ["-1", "nan", "inf", "1:60", "00:60:00", "12.", "2.3.4", "23:00:00:00", "", "2.3001", "1e9", "2::3"] {
                try check(EditClock.parse(bad) == nil, bad)
            }
            print("PASS exact times, decimal separators, invalid input")
            let document = root.appendingPathComponent("Sequence.vnedit")
            let editor = ClipEditor()
            if CommandLine.arguments.last == "restore" {
                defer { editor.shutdown() }
                editor.loadProject(document)
                try await settle(editor)
                guard let t = editor.timeline else { throw Failure(message: "no project") }
                try check(t.clips.count == 3 && t.ranges.count == 5 && t.settings.flipHorizontal &&
                          t.settings.quality == .compact && t.settings.container == .mov &&
                          t.start == 1.234 && t.end == 3.456 && editor.expanded && editor.zoom == 3 &&
                          editor.preparedURLs.count == 1 && !editor.dirty, "restored project")
                editor.confirmSave()
                try await settle(editor)
                editor.confirming = false
                editor.save(to: root.appendingPathComponent("Restored.mov"))
                try await settle(editor)
                let stamp = CacheStamp(document)
                editor.saveProject(to: document)
                while editor.busy != nil { try await Task.sleep(for: .milliseconds(20)) }
                try check(editor.error != nil && stamp == CacheStamp(document), "project overwrite")
                print("PASS new process, restored MKV reference, settings, ranges, zoom, exact times and verified MOV export")
                return
            }
            defer { editor.shutdown() }
            let file = root.appendingPathComponent("Sample.mp4")
            editor.load(file, at: 0)
            try await settle(editor)
            editor.select(start: 1.234, end: 3.456)
            editor.select(start: 0, end: 3000)
            try check(editor.timeline?.start == 1.234 && editor.timeline?.end == 3.456, "exact input bounds")
            for i in [8, 0, 4, 2, 6] {
                editor.select(start: Double(i), end: Double(i + 1))
                editor.markRange()
                editor.markRange()
            }
            try check(editor.timeline?.ranges.count == 5, "distinct marks")
            editor.undo()
            try await settle(editor)
            try check(editor.timeline?.ranges.count == 4, "undo mark")
            editor.undo(redo: true)
            try await settle(editor)
            editor.seek(3.5)
            editor.apply { $0.split() }
            try await settle(editor)
            try check(editor.timeline?.ranges.count == 5 && editor.timeline?.clips.count == 2, "split preserves marks")
            editor.select(start: 2, end: 3)
            editor.apply { $0.cut() }
            try check(editor.pendingChange?.ranges.isEmpty == true && editor.timeline?.ranges.count == 5, "cut confirmation")
            editor.pendingChange = nil
            try check(editor.timeline?.sequence.map(\.startSeconds) == [8,0,4,2,6], "range order")
            editor.confirmSave(.joined)
            try await settle(editor)
            editor.confirming = false
            let joined = root.appendingPathComponent("Joined.mp4")
            editor.save(to: joined)
            try await settle(editor)
            let seconds = try await AVURLAsset(url: joined).load(.duration).seconds
            try check(abs(seconds - 5) < 0.05, "joined duration")
            editor.saved = nil
            let folder = root.appendingPathComponent("Batch")
            editor.confirmSave(.separate)
            try await settle(editor)
            editor.confirming = false
            editor.saveBatch(in: folder)
            try await settle(editor)
            let outputs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            try check(outputs.count == 5, editor.batchResult ?? "missing separate exports")
            for output in outputs {
                let duration = try await AVURLAsset(url: output).load(.duration).seconds
                try check(abs(duration - 1) < 0.05, "individual duration")
            }
            editor.batchResult = nil
            let stamps = outputs.map(CacheStamp.init)
            editor.confirmSave(.separate)
            try await settle(editor)
            editor.confirming = false
            editor.saveBatch(in: folder)
            try check(editor.error != nil && stamps == outputs.map(CacheStamp.init), "collision")
            editor.error = nil
            let partial = root.appendingPathComponent("Partial")
            try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false)
            editor.confirmSave(.separate)
            try await settle(editor)
            editor.confirming = false
            editor.saveBatch(in: partial)
            let first = partial.appendingPathComponent("Sample - 01.mp4")
            let stop = ContinuousClock.now.advanced(by: .seconds(30))
            while !FileManager.default.fileExists(atPath: first.path), editor.busy != nil {
                try check(.now < stop, "cancel timeout")
                try await Task.sleep(for: .milliseconds(2))
            }
            editor.cancel()
            try await settle(editor)
            let partials = try FileManager.default.contentsOfDirectory(at: partial, includingPropertiesForKeys: nil)
            try check((1..<5).contains(partials.count) && editor.batchResult?.contains("\(partials.count) of 5") == true,
                      editor.batchResult ?? "missing result after cancellation")
            editor.batchResult = nil
            print("PASS cancellation keeps verified copies and reports the count", partials.count)
            print("PASS five ordered marks, undo/redo, split, cut protection, joined and separate verified copies, collision")
            // The split at 3.500 s is between two 25 fps frames. Unlike the
            // five marked ranges, these exports include both sides of the cut.
            editor.select(start: 2.123, end: 5.840)
            for (mode, stem, expected) in [(ClipEditor.Output.selection, "Selected", 3.717),
                                           (.entireEdit, "Whole", 12.0)] {
                editor.confirmSave(mode)
                try await settle(editor)
                try check(editor.confirming && editor.outputCount == 1 &&
                          abs(editor.outputDuration - expected) < 0.002, "confirmation " + stem)
                editor.confirming = false
                let target = root.appendingPathComponent(stem + ".mp4")
                editor.save(to: target)
                try await settle(editor)
                let actual = try await AVURLAsset(url: target).load(.duration).seconds
                try check(abs(actual - expected) < 0.05, "duration " + stem)
                editor.saved = nil
                print("PASS", stem, "export across split between frames", actual)
            }
            editor.addClips([root.appendingPathComponent("Alternate.mkv")])
            try await settle(editor)
            editor.select(start: 1.234, end: 3.456)
            editor.apply {
                $0.settings.flipHorizontal = true
                $0.settings.quality = .compact
                $0.settings.container = .mov
            }
            try await settle(editor)
            editor.expanded = true
            editor.zoom = 3
            try check(editor.projectSaveLabel == "Save Project…", "first project save")
            editor.saveProject(to: document)
            try await settle(editor)
            try check(editor.projectSaveLabel == "Save New Revision…", "revision after save")
            try check(!editor.dirty, "persisted baseline")
            let data = try Data(contentsOf: document)
            try check(!String(decoding: data, as: UTF8.self).contains(".videonest-"), "working path leaked")
            let broken = root.appendingPathComponent("Broken.vnedit")
            func reject(_ invalid: Data) async throws {
                try invalid.write(to: broken)
                do { _ = try await EditProject.read(broken) } catch { return }
                throw Failure(message: "bad project accepted")
            }
            try await reject(Data("bad".utf8))
            try await reject(Data(repeating: 65, count: EditProject.limit + 1))
            var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            object["version"] = 99
            try await reject(JSONSerialization.data(withJSONObject: object))
            var state = editor.timeline!
            state.end = state.duration + 1
            try await reject(JSONEncoder().encode(EditProject(timeline: state, expanded: true, zoom: 2)))
            let temp = root.appendingPathComponent("Changed.mp4")
            try FileManager.default.copyItem(at: file, to: temp)
            let other = EditTimeline(try await EditTimeline.source(temp), at: 0)
            try Data("changed".utf8).write(to: temp)
            try await reject(JSONEncoder().encode(EditProject(timeline: other, expanded: false, zoom: 1)))
            editor.select(start: 0, end: 1)
            try check(editor.dirty, "unsaved after new selection")
            print("PASS project save, no private staging paths, damaged, oversized, future, invalid time and changed file rejected")
        } catch { print("FAIL", error); exit(1) }
    }
}
