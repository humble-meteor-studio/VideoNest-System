// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension ProductionUpgrade {
    static func checkProfile(at root: URL, action: String) async throws {
        let directory = ReviewStore.storageDirectory
        let viewStore = ViewStore(directory: directory)
        // A metadata-only 360° record. No claim about camera decoding here.
        let pose = ViewPose(Direction(yaw: 20, pitch: 10, fov: 75), mode: .single)
        let entryURL = directory.appendingPathComponent("views-v1").appendingPathComponent(String(repeating: "a", count: 64) + ".json")
        if action == "seed" {
            try viewStore.setRemember(true)
            let bookmark = ViewBookmark(id: UUID(), frame: 17, view: pose, motionEnabled: true)
            let entry = ViewStore.Entry(pose: pose, bookmarks: [bookmark])
            try JSONEncoder().encode(entry).write(to: entryURL, options: .withoutOverwriting)
        }
        let entry = try JSONDecoder().decode(ViewStore.Entry.self, from: Data(contentsOf: entryURL))
        let remember = try viewStore.remember()
        precondition(remember && entry.pose == pose && entry.bookmarks.count == 1)
        precondition(entry.bookmarks[0].frame == 17 && entry.bookmarks[0].view == pose)
        print("PASS 360 bookmark metadata and view preference")
        #if !VN_PROFILE_33
        let original = root.appendingPathComponent("Legacy.vnedit")
        if action == "seed" || FileManager.default.fileExists(atPath: original.path) {
            let video = root.appendingPathComponent("clip.mp4")
            let source = VisualSource(video, identity: ReviewStore.identity(for: video)!)!
            let bookmarks = VisualBookmarks(source: source, directory: directory)
            if action == "seed" {
                try bookmarks.save([.init(id: UUID(), name: "Återkomst", time: 1.24)])
                var timeline = EditTimeline(try await EditTimeline.source(video), at: 2)
                timeline.split()
                timeline.start = 1
                timeline.end = 6
                timeline.ranges = [.init(id: UUID(), start: 0.4, end: 1.2), .init(id: UUID(), start: 3, end: 5.5)]
                let legacy = EditProject(timeline: timeline, expanded: true, zoom: 3)
                _ = try await legacy.save(to: original)
                try await boundaries(legacy, root: root)
            }
            let stored = try bookmarks.read()
            precondition(stored.count == 1 && stored[0].name == "Återkomst" && stored[0].time == 1.24)
            let saved = try await EditProject.read(original)
            let t = saved.timeline
            precondition(saved.version == 1 && saved.expanded && saved.zoom == 3)
            precondition(t.start == 1 && t.end == 6 && t.time == 2 && t.clips.count == 2 && t.ranges.count == 2)
            precondition(t.clips.map(\.startSeconds) == [0, 2] && t.clips.map(\.endSeconds) == [2, 8])
            precondition(t.ranges.map(\.start) == [0.4, 3] && t.ranges.map(\.end) == [1.2, 5.5])
            let atLimit = try await EditProject.read(root.appendingPathComponent("Limits.vnedit"))
            precondition(atLimit.timeline.clips.count == 1000 && atLimit.timeline.ranges.count == 100)
            print("PASS native v1 clips, ranges, timeline, zoom and ordinary bookmark")
            #if !VN_PROFILE_41
            if action == "observe" {
                let migration = try await SequenceImport.migrate(t)
                let store = NLEDocumentStore(directory: directory)
                let copy = root.appendingPathComponent("Migrated.vnedit")
                try store.save(migration, to: copy)
                let migrated = try store.open(copy)
                precondition(migrated.project == migration)
                let sequence = migrated.project.sequences[0]
                precondition(sequence.marks.map(\.id) == t.ranges.map(\.id))
                precondition(sequence.marks.map(\.start) == t.ranges.map { SequenceImport.ticks($0.start) })
                precondition(sequence.marks.map(\.end) == t.ranges.map { SequenceImport.ticks($0.end) })
                for track in [sequence.tracks[0], sequence.tracks[2]] {
                    precondition(track.clips.map(\.sourceIn) == t.clips.map { SequenceImport.ticks($0.startSeconds) })
                    precondition(track.clips.map(\.sourceOut) == t.clips.map { SequenceImport.ticks($0.endSeconds) })
                }
                print("PASS migrated copy preserves source boundaries, linked A/V and both marked ranges")
            }
            #endif
        }
        #endif
    }

    #if !VN_PROFILE_33
    private static func boundaries(_ legacy: EditProject, root: URL) async throws {
        var timeline = legacy.timeline
        timeline.clips = Array(repeating: timeline.clips[0], count: 1000)
        timeline.ranges = (0..<100).map { EditRange(id: UUID(), start: Double($0), end: Double($0 + 1)) }
        let project = EditProject(timeline: timeline, expanded: true, zoom: 3)
        let bytes = try JSONEncoder().encode(project)
        let maximum = 4 * 1024 * 1024
        let exact = bytes + Data(repeating: 32, count: maximum - bytes.count)
        try exact.write(to: root.appendingPathComponent("Limits.vnedit"), options: .withoutOverwriting)
        var tooManyRanges = timeline
        tooManyRanges.ranges.append(.init(id: UUID(), start: 100, end: 101))
        timeline.clips.append(timeline.clips[0])
        for (name, data) in [
            ("1001 clips", try JSONEncoder().encode(EditProject(timeline: timeline, expanded: true, zoom: 3))),
            ("101 marks", try JSONEncoder().encode(EditProject(timeline: tooManyRanges, expanded: true, zoom: 3))),
            ("4 MiB + 1", exact + Data([32]))
        ] {
            let url = root.appendingPathComponent(name + ".vnedit")
            try data.write(to: url, options: .withoutOverwriting)
            do { _ = try await EditProject.read(url); preconditionFailure("Accepted \(name)") }
            catch { print("PASS build 36 rejected", name) }
        }
    }
    #endif
}
