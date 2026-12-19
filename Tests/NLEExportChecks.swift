// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum NLEExportChecks {
    struct Failure: Error { let why: String }

    static func main() async throws {
        let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let fm = FileManager.default
        let film = dir.appendingPathComponent("source.mov")
        let source = try await NLEImport.scan(film)
        let duration = NLETime.scale * 3
        let tick = NLETime.scale / 25
        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: duration)
        var audio = clip
        audio.id = UUID()
        let offline = NLESource(url: dir.appendingPathComponent("offline.mov"), duration: tick)
        let other = NLEClip(sourceID: offline.id, start: duration, sourceIn: 0, sourceOut: tick)
        let sequence = NLESequence(name: "Assembly", settings: .init(width: 384, height: 192), tracks: [
            .init(name: "V1", kind: .video, clips: [clip, other]),
            .init(name: "A1", kind: .audio, clips: [audio])
        ])
        let project = NLEProject(sources: [source, offline], sequences: [sequence])
        do {
            _ = try NLEExportJob(project: project, sequenceID: sequence.id, to: dir.appendingPathComponent("wrong.mov"),
                                 range: 0..<tick, options: .init(mode: .mp4))
            throw Failure(why: "MP4 with MOV suffix accepted")
        } catch NLEExportJob.Failure.destination {}
        let split = try NLEExportJob(project: project, sequenceID: sequence.id, to: dir,
            separate: true, options: .init(mode: .mp4), files: [("part.mp4", tick..<tick*8)])
        try await split.start()
        _ = try await split.wait()
        for mode in [NLEExportOptions.Mode.audio, .render, .mp4] {
            let spans = [tick*45..<tick*55, tick*5..<tick*20]
            let join = try NLEExportJob(project: project, sequenceID: sequence.id,
                to: dir.appendingPathComponent(mode.rawValue + "." + mode.fileExtension),
                options: NLEExportOptions(mode: mode, ranges: spans))
            try await join.start()
            _ = try await join.wait()
        }
        print("PASS stitched PCM and movie from non-contiguous ranges, unused offline source ignored")
        func make(_ name: String, _ revision: NLEProject = project) throws -> NLEExportJob {
            try NLEExportJob(project: revision, sequenceID: sequence.id, to: dir.appendingPathComponent(name),
                             range: tick..<(duration - tick))
        }
        func expectFailure(_ job: NLEExportJob, occupied: Bool = false) async throws {
            do {
                _ = try await job.wait()
                throw Failure(why: "Expected export failure")
            } catch let error as Failure { throw error }
            catch {
                guard case .failed(let reason) = await job.status, !reason.isEmpty,
                      occupied || !fm.fileExists(atPath: job.destination.path),
                      NLEExportJob.activeJobs.isEmpty else { throw Failure(why: "Missing failure state") }
            }
        }
        func afterFirstFrame(_ job: NLEExportJob) async throws {
            try await job.start()
            for _ in 0..<20_000 {
                if case .running(let fraction) = await job.status, fraction > 0 && fraction < 1 { return }
                try await Task.sleep(for: .microseconds(100))
            }
            throw Failure(why: "No progress received")
        }
        // The editor can mutate its own copy and release the job immediately.
        var edited = project
        let target = dir.appendingPathComponent("frozen.mov")
        let blocked = try make("frozen.mov")
        do {
            let job = try make("frozen.mov", edited)
            try await job.start()
            edited.sequences[0].settings.width = 512
            edited.sequences[0].tracks.removeAll()
        }
        guard let running = NLEExportJob.activeJobs.first,
              NLEExportJob.activeSources() == [source], running.project == project, edited != project
        else { throw Failure(why: "Unfrozen export or missing source reservation") }
        do { try await blocked.start(); throw Failure(why: "Duplicate active target") }
        catch NLEExportJob.Failure.destination {}
        let url = try await running.wait()
        let copy = try await NLEImport.scan(url)
        guard url == target, await running.status == .completed(url), NLEExportJob.activeSources().isEmpty,
              copy.duration == duration - 2*tick, copy.presentationTimes.count == 73
        else { throw Failure(why: "Incorrect frozen output") }
        print("PASS independent job, interval, active source and target, completion")
        do {
            _ = try NLEExportJob(project: project, sequenceID: sequence.id, to: dir.appendingPathComponent("bad.mov"))
            throw Failure(why: "Accepted unverified offline source")
        } catch NLEExportJob.Failure.source {}
        let cancel = try make("cancel.mov")
        try await afterFirstFrame(cancel)
        await cancel.cancel()
        do { _ = try await cancel.wait(); throw Failure(why: "Unexpected result after cancellation") }
        catch is CancellationError {}
        guard await cancel.status == .cancelled, !fm.fileExists(atPath: cancel.destination.path),
              NLEExportJob.activeSources().isEmpty else { throw Failure(why: "Incomplete cancellation") }
        print("PASS progress, cancel and release without partial output")
        let collision = try make("occupied.mov")
        try await afterFirstFrame(collision)
        let sentinel = Data("already here".utf8)
        try sentinel.write(to: collision.destination, options: .withoutOverwriting)
        try await expectFailure(collision, occupied: true)
        guard try Data(contentsOf: collision.destination) == sentinel else { throw Failure(why: "Overwrite") }
        print("PASS later target preserved")
        let folder = dir.appendingPathComponent("out")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let moved = try make("out/copy.mov")
        try fm.moveItem(at: folder, to: dir.appendingPathComponent("former"))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try await moved.start()
        try await expectFailure(moved)
        print("PASS replacement destination folder rejected")

        // Only this disposable synthetic copy changes. Preserve file size and
        // modification date so the second job must use content verification.
        let scratch = dir.appendingPathComponent("replacement.mov")
        try fm.copyItem(at: film, to: scratch)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: scratch.path)
        var mutable = project
        mutable.sources[0].url = scratch
        let changed = try make("changed.mov", mutable)
        try await afterFirstFrame(changed)
        let handle = try FileHandle(forUpdating: scratch)
        let length = try handle.seekToEnd()
        try handle.seek(toOffset: length - 1)
        guard var byte = try handle.read(upToCount: 1), !byte.isEmpty else { throw Failure(why: "Fixture") }
        byte[0] ^= 1
        try handle.seek(toOffset: length - 1)
        try handle.write(contentsOf: byte)
        try handle.close()
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: scratch.path)
        let attrs = try fm.attributesOfItem(atPath: scratch.path)
        guard attrs[.modificationDate] as? Date == date, (attrs[.size] as? NSNumber)?.uint64Value == length
        else { throw Failure(why: "Fixture metadata") }
        try await expectFailure(changed)
        let replaced = try make("replaced.mov", mutable)
        try await replaced.start()
        try await expectFailure(replaced)
        guard !(try fm.contentsOfDirectory(atPath: dir.path)).contains(where: { $0.hasPrefix(".videonest-") })
        else { throw Failure(why: "Unreleased staging folder") }
        print("PASS equal-size equal-date substitution before and during export, clean staging")
    }
}
