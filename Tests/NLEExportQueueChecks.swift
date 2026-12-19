// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation

@MainActor enum ReviewStore {
    static var storageDirectory: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }
}

@main enum QueueChecks {
    struct Failure: Error { let message: String }

    static func expect(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(message: why) }
    }
    static func idle(_ queue: NLEExportQueue) async throws -> NLEExportQueue.Snapshot {
        for _ in 0..<3000 {
            let value = try await queue.snapshot()
            if value.current == nil, value.paused || value.rows.allSatisfy(\.done) { return value }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(message: "timeout")
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let film = cwd.appendingPathComponent("source.mov")
        let folder = cwd.appendingPathComponent("out", isDirectory: true)
        let tick = NLETime.scale / 25
        let queue = NLEExportQueue(directory: cwd)
        let name = CommandLine.arguments[1]
        if name == "restart" || name == "ambiguous" {
            let before = try await queue.snapshot()
            try expect(before.rows.count == 20 && before.paused && before.rows.filter(\.done).count == 4 &&
                       before.rows[4].prepared && before.current == nil, "crash boundary")
            try expect(NLEExportQueue.activeSources().count == 1 && NLEExportJob.activeSources().count == 1, "reservation after restart")
            try await queue.resume()
            let report = try await idle(queue)
            if name == "ambiguous" {
                try expect(report.paused && report.rows.filter(\.done).count == 4 &&
                           report.rows[4].error?.contains("Review") == true, "conflicting inode accepted")
                print("PASS identical bytes with different inode held for review")
                return
            }
            try expect(report.rows.count == 20 && report.rows.allSatisfy(\.done) && report.error == nil,
                       report.error ?? "incomplete")
            try expect(NLEExportQueue.activeSources().isEmpty, "stale reservation")
            for row in report.rows {
                let output = try await NLEImport.scan(row.destination)
                let asset = AVURLAsset(url: row.destination)
                let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                try expect(row.bytes == NLEImport.identity(row.destination)?[2] && row.estimate > 0 &&
                           output.duration == tick * 3 && output.presentationTimes.count == 3 &&
                           size?.width == 384 && audio.count == 1, "incorrect frozen output")
            }
            let check = try await NLEExportQueue(directory: cwd).snapshot()
            try expect(check.rows.filter(\.done).count == 20, "journal missing results")
            try await queue.remove()
            try expect(try await queue.snapshot().rows.isEmpty, "could not clear history")
            print("PASS 20 frozen movies, 3 frames each, PCM audio, restart and history")
            return
        }

        let source = try await NLEImport.scan(film)
        let clips = (0..<20).map { index in
            let start = Int64(index)*3*tick
            return NLEClip(sourceID: source.id, start: start, sourceIn: start, sourceOut: start+3*tick)
        }
        let audio = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: tick*60)
        let seq = NLESequence(name: "Assembly", settings: .init(width: 384, height: 192), tracks: [
            .init(name: "V1", kind: .video, clips: clips), .init(name: "A1", kind: .audio, clips: [audio])])
        var project = NLEProject(sources: [source], sequences: [seq])
        if name == "crash" {
            let batch = try NLEExportJob.separateClips(project: project, sequenceID: seq.id, to: folder)
            try await queue.pause()
            try await queue.enqueue(batch)
            project.sequences[0].settings.width = 512
            project.sequences[0].tracks.removeAll()
            do {
                try await queue.enqueue(batch)
                throw Failure(message: "duplicate reservation")
            } catch NLEExportQueue.Failure.conflict {}
            try await queue.resume()
            let result = try await idle(queue)
            throw Failure(message: result.error ?? "crash hook not reached")
        }
        if name == "mp4" {
            let video = cwd.appendingPathComponent("first.mp4")
            let job = try NLEExportJob(project: project, sequenceID: seq.id, to: video,
                                       range: tick..<tick*31, options: .init(mode: .mp4))
            try await queue.pause()
            try await queue.enqueue(job)
            let reopened = NLEExportQueue(directory: cwd)
            let row = try await reopened.snapshot().rows.first!
            try expect(row.mode == "mp4", "queue lost the MP4 setting")
            try expect(row.estimate == 1_228_800, "1.2 s MP4+stereo AAC estimate contains safety margin")
            print("PASS queue shows 1,228,800 bytes for 1.2 s at 8 Mbps plus stereo AAC, without disk headroom")
            do {
                try await reopened.redirect(row.id, to: cwd.appendingPathComponent("invalid.mov"))
                throw Failure(message: "wrong redirect extension accepted")
            } catch NLEExportQueue.Failure.conflict {}
            let renamed = cwd.appendingPathComponent("new.mp4")
            try await reopened.redirect(row.id, to: renamed)
            try await reopened.resume()
            let finished = try await idle(reopened)
            try expect(finished.rows.first?.done == true && !FileManager.default.fileExists(atPath: video.path),
                       finished.error ?? "redirect")
            let check = try await NLEImport.scan(renamed)
            try expect(check.presentationTimes.count == 30, "MP4 duration")
            print("PASS queued MP4 restart, redirect, refusal of MOV suffix, 30 frames")
            return
        }
        let duplicate = NLEExportQueue(directory: cwd)
        _ = try await duplicate.snapshot()
        let url = cwd.appendingPathComponent("one.mov")
        let job = try NLEExportJob(project: project, sequenceID: seq.id, to: url)
        let low = NLEExportQueue(directory: cwd.appendingPathComponent("low")) { _ in 0 }
        try await low.enqueue(job)
        let full = try await idle(low)
        try expect(full.error?.contains("Insufficient") == true && full.rows[0].bytes == nil, "full target")
        try await low.remove(full.rows[0].batch)
        try await queue.pause()
        let batch = try await queue.enqueue(job)
        do {
            try await duplicate.enqueue(job)
            throw Failure(message: "journal overwritten by stale process")
        } catch NLEDocument.Failure.conflict {}
        let fm = FileManager.default
        let saved = cwd.appendingPathComponent("original.mov")
        try fm.moveItem(at: film, to: saved)
        try await queue.resume()
        let missing = try await idle(queue)
        try expect(missing.error != nil && !fm.fileExists(atPath: url.path), "offline source")
        try Data("changed".utf8).write(to: film, options: .withoutOverwriting)
        try await queue.resume()
        let changed = try await idle(queue)
        try expect(changed.error != nil && !fm.fileExists(atPath: url.path), "changed source")
        try fm.moveItem(at: film, to: cwd.appendingPathComponent("changed.mov"))
        try fm.moveItem(at: saved, to: film)
        let sentinel = Data("existing".utf8)
        try sentinel.write(to: url, options: .withoutOverwriting)
        try await queue.resume()
        let occupied = try await idle(queue)
        try expect(occupied.error != nil && occupied.rows[0].batch == batch, "occupied target")
        let redirect = cwd.appendingPathComponent("two.mov")
        try await queue.redirect(occupied.rows[0].id, to: redirect)
        try await queue.resume()
        for _ in 0..<500 {
            let progress = try await queue.snapshot()
            if progress.current != nil { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        try await queue.stop()
        let interrupted = try await idle(queue)
        try expect(interrupted.paused && !interrupted.rows[0].done && !fm.fileExists(atPath: redirect.path), "stop")
        try await queue.resume()
        let done = try await idle(queue)
        try expect(done.rows[0].done && done.error == nil, done.error ?? "retry failed")
        try expect(try Data(contentsOf: url) == sentinel, "occupied target overwritten")
        print("PASS simulated full destination, stale journal, missing/changed source, conflict, redirect, stop and resume")
        try await queue.remove()
        try await queue.pause()
        let pair = [cwd.appendingPathComponent("first.mov"), cwd.appendingPathComponent("second.mov")]
        let first = try NLEExportJob(project: project, sequenceID: seq.id, to: pair[0])
        let settings = NLEExportOptions(mode: .audio, ranges: [tick..<(4*tick), (40*tick)..<(45*tick)])
        let second = try NLEExportJob(project: project, sequenceID: seq.id, to: pair[1], options: settings)
        try await queue.enqueue(first)
        try await queue.enqueue(second)
        try await queue.resume()
        var observed = false
        for _ in 0..<3000 {
            let progress = try await queue.snapshot()
            if progress.current == progress.rows[0].id, progress.fraction > 0 {
                try expect(progress.freeBytes != nil && progress.secondsLeft != nil, "missing estimates")
                try await queue.pause()
                observed = true
                break
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        let paused = try await idle(queue)
        try expect(observed && paused.paused && paused.rows[0].done && !paused.rows[1].done &&
                   !fm.fileExists(atPath: pair[1].path) && NLEExportJob.activeSources() == [source],
                   "did not pause between files")
        try await queue.resume()
        let final = try await idle(queue)
        try expect(final.rows.allSatisfy(\.done), final.error ?? "second file not finished")
        let sound = AVURLAsset(url: pair[1])
        let duration = try await sound.load(.duration)
        let pictures = try await sound.loadTracks(withMediaType: .video)
        let tracks = try await sound.loadTracks(withMediaType: .audio)
        try expect(duration == CMTime(value: 8, timescale: 25) && pictures.isEmpty && tracks.count == 1,
                   "joined audio only")
        print("PASS pause after active file, progress, ETA, source reservation and joined audio-only intervals")
    }
}
