// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SceneExportCheck {
    struct Failure: Error { let why: String }

    static func main() async throws {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        guard dir.lastPathComponent.hasPrefix("vn-scenes."),
              ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else { exit(2) }
        let session = dir.appendingPathComponent("session", isDirectory: true)
        let archive = dir.appendingPathComponent("archive", isDirectory: true)
        let names = try fm.subpathsOfDirectory(atPath: archive.path).filter { $0.hasSuffix(".mov") }.sorted()
        guard names.count == 5000 else { throw Failure(why: "Archive size") }
        func url(_ i: Int) -> URL { archive.appendingPathComponent(names[i * 250 + (17 * i % 250)]) }
        var collection = try SceneCollection.load(directory: session)
        let initial = CommandLine.arguments.last == "seed"
        if initial {
            guard collection.scenes.isEmpty else { throw Failure(why: "Expected new profile") }
            collection.name = "Twenty clips"
        } else {
            guard collection.scenes.count == 10, collection.selected == collection.scenes.last?.id,
                  collection.lastSource == url(9), collection.lastSeconds == 0.44,
                  collection.scenes.map(\.url) == (0..<10).map(url) else { throw Failure(why: "Restore") }
            print("PASS fresh process restored ten scenes, active source, selection and time")
        }
        for i in initial ? 0..<10 : 10..<20 {
            let time = Double(i % 10 + 2) / 25
            try collection.add(url: url(i), start: time, end: time + 0.32, name: "Cut " + String(i))
            collection.lastSource = url(i)
            collection.lastSeconds = time
            try collection.save(directory: session)
        }
        if initial { print("PASS ten named scenes saved from archive of 5000"); return }
        try collection.move(collection.scenes[19].id, to: 0)
        try collection.save(directory: session)
        let reopened = try SceneCollection.load(directory: session)
        guard reopened.scenes == collection.scenes, reopened.scenes.map(\.url) == ([19] + Array(0..<19)).map(url),
              reopened.selected == reopened.scenes.first?.id, abs(reopened.duration - 6.4) < 0.00001
        else { throw Failure(why: "Reordered collection") }
        let project = try await reopened.makeProject()
        let sequence = project.sequences[0]
        let video = sequence.tracks[0].clips
        guard video.map(\.name) == reopened.scenes.map(\.name), sequence.tracks[2].clips.count == 20,
              sequence.duration == NLETime.scale * 64 / 10, sequence.settings.frameDuration == NLETime.scale / 25
        else { throw Failure(why: "Incorrect Edit project") }
        print("PASS Open in Edit from reordered scenes, 20 V1 clips and 20 A1 clips")

        let film = dir.appendingPathComponent("complete.mov")
        try await NLEWriter.write(project, sequenceID: sequence.id, to: film)
        let folder = dir.appendingPathComponent("parts", isDirectory:true)
        let output = try NLEExportJob.separateClips(project: project, sequenceID: sequence.id, to: folder)
        let alternate = dir.appendingPathComponent("alternate", isDirectory:true)
        var unusual = project
        unusual.sequences[0].tracks[0].clips[0].name = "../path:injection"
        unusual.sequences[0].tracks[0].clips[1].name = String(repeating: "å", count: 300)
        unusual.sequences[0].tracks[0].clips[2].name = "../path:injection"
        unusual.sequences[0].tracks[0].clips[15].name = "Reserved"
        let cancel = try NLEExportJob.separateClips(project: unusual, sequenceID: sequence.id, to: alternate)
        let namesToCheck = await cancel.destinations
        guard Set(namesToCheck).count == 20 else { throw Failure(why: "Duplicate name") }
        for item in namesToCheck {
            guard item.deletingLastPathComponent().path == alternate.standardizedFileURL.path
            else { throw Failure(why: "Wrong folder") }
            guard item.lastPathComponent.utf8.count <= 200 && !item.lastPathComponent.contains(":")
            else { throw Failure(why: "Unsafe filename") }
        }
        let occupied = namesToCheck[15]
        let sentinel = Data("existing".utf8)
        try sentinel.write(to: occupied, options: .withoutOverwriting)
        do {
            _ = try NLEExportJob.separateClips(project: unusual, sequenceID: sequence.id, to: alternate)
            throw Failure(why: "Allowed occupied destination")
        } catch NLEExportJob.Failure.destination {}
        try await cancel.start()
        do { _ = try await cancel.wait(); throw Failure(why: "Late collision") }
        catch NLEExportJob.Failure.destination {}
        guard try Data(contentsOf: occupied) == sentinel, try fm.contentsOfDirectory(atPath: alternate.path).count == 1
        else { throw Failure(why: "Published despite failed preflight") }
        print("PASS duplicate names, long names, path separators and late collision before first write")
        let stopped = try NLEExportJob.separateClips(project: project, sequenceID: sequence.id, to: alternate)
        let conflict = try await NLEExportJob(project: project, sequenceID: sequence.id, to: stopped.destinations[15])
        try await stopped.start()
        do { try await conflict.start(); throw Failure(why: "An active target was reused") }
        catch NLEExportJob.Failure.destination {}
        let deadline = ContinuousClock.now + .seconds(15)
        while await stopped.completedCount == 0 {
            if ContinuousClock.now > deadline { throw Failure(why: "First clip timeout") }
            try await Task.sleep(for: .milliseconds(1))
        }
        await stopped.cancel()
        do { _ = try await stopped.wait(); throw Failure(why: "Did not cancel") }
        catch is CancellationError {}
        let count = await stopped.completedCount
        guard (1..<20).contains(count), try fm.contentsOfDirectory(atPath: alternate.path).count == count + 1,
              try Data(contentsOf: occupied) == sentinel, NLEExportJob.activeSources().isEmpty
        else { throw Failure(why: "Incorrect cancellation cleanup") }
        print("PASS cancellation retained", count, "complete clips and protected the existing file")
        try await output.start()
        let result = try await output.wait()
        let expected = await output.destinations
        guard result.path == folder.standardizedFileURL.path, await output.completedCount == 20,
              Set(try fm.contentsOfDirectory(atPath: result.path)) == Set(expected.map(\.lastPathComponent)),
              NLEExportJob.activeJobs.isEmpty else { throw Failure(why: "Missing outputs") }
        print("PASS combined movie and all 20 separate clips published")
    }
}
