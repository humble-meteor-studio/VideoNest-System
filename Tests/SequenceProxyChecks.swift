// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Synchronization

@main struct SequenceProxyChecks {
    @MainActor private static func checkPlaybackPriority() async throws {
        PlaybackPriority.request(opening: true)
        PlaybackPriority.request()
        let start = ContinuousClock.now
        try await PlaybackPriority.beforePicture()
        precondition(ContinuousClock.now - start >= .milliseconds(180))
        let pending = Task { try await PlaybackPriority.beforePicture() }
        pending.cancel()
        do {
            try await pending.value
            preconditionFailure("A cancelled render must stop while yielding to Player")
        } catch is CancellationError {}
        print("PASS bounded background yield and cancellation")
    }

    static func main() async throws {
        try await checkPlaybackPriority()
        let fm = FileManager.default
        let cwd = URL(filePath: fm.currentDirectoryPath, directoryHint: .isDirectory)
        let dir = cwd.appendingPathComponent("cache")
        let cache = NLEProxyCache(directory: dir)
        let input = try await NLEImport.scan(cwd.appendingPathComponent("portrait.mov"))
        let target = cwd.appendingPathComponent("media")
        let nested = target.appendingPathComponent("Take A")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let candidate = nested.appendingPathComponent(input.url.lastPathComponent)
        let other = target.appendingPathComponent(input.url.lastPathComponent)
        try Data("bad media".utf8).write(to: other)
        try fm.createSymbolicLink(at: target.appendingPathComponent("link"), withDestinationURL: cwd)
        let reject = try await NLEFolderRelink.scan([input], under: target)
        precondition(reject.replacements.isEmpty)
        try fm.copyItem(at: input.url, to: candidate)
        let unique = try await NLEFolderRelink.scan([input], under: target)
        precondition(unique.replacements[input.id]?.url.path == candidate.path)
        try Data(contentsOf: input.url).write(to: other)
        let ambiguous = try await NLEFolderRelink.scan([input], under: target)
        precondition(ambiguous.replacements.isEmpty && ambiguous.ambiguous == 1)
        let task = Task { try await NLEFolderRelink.scan([input], under: target) }
        task.cancel()
        do { _ = try await task.value; fatalError("cancelled scan succeeded") }
        catch is CancellationError {}
        print("PASS folder relink with nested originals, duplicate names, wrong contents, symlink loop, cancellation")
        let limit: Int64 = 256 << 20
        let tiny = NLEProxyCache(directory: dir, capacity: { _ in NLEProxyCache.reserve + 100 })
        do { _ = try await tiny.generate(input, limit: limit); fatalError() }
        catch NLEProxyCache.Failure.space {}
        do { _ = try await cache.generate(input, limit: 1); fatalError() }
        catch NLEProxyCache.Failure.quota {}
        let writes = Mutex(0)
        let full = NLEProxyCache(directory: dir, capacity: { _ in
            try writes.withLock { n in
                n += 1
                if n >= 3 { throw POSIXError(.ENOSPC) }
                return Int64.max
            }
        })
        do { _ = try await full.generate(input, limit: limit); fatalError() }
        catch let err as POSIXError where err.code == .ENOSPC {}
        let cancel = Task {
            try await cache.generate(input, limit: limit) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do { _ = try await cancel.value; fatalError() } catch is CancellationError {}
        let cleaned = try fm.contentsOfDirectory(atPath: dir.path)
        precondition(cleaned.sorted() == ["edited.srt", "voice.m4a", "work.vnedit"])
        print("PASS low capacity, quota, injected ENOSPC after first frames and cancellation leave no partial files")
        let copy = try await cache.generate(input, limit: limit) { step in
            if step == 0 {
                do { _ = try await cache.clear { [] }; fatalError("overlapping cleanup") }
                catch NLEProxyCache.Failure.busy {} catch { fatalError() }
            }
        }
        var original = input
        original.variants = [copy]
        let preview = try await NLEImport.proxy(for: original)
        let landscape = try await NLEImport.scan(cwd.appendingPathComponent("landscape.mov"))
        do { try await NLEProxyWriter.checkLayout(input, landscape); fatalError() }
        catch NLEImport.Failure.proxy {}
        let track = try await NLEImport.restrictedAsset(preview.url).loadTracks(withMediaType: .video).first!
        let size = try await track.load(.naturalSize)
        precondition(size == CGSize(width: 540, height: 960))
        let ticks = preview.presentationTimes
        precondition(ticks.count > 20 && Set(zip(ticks.dropFirst(), ticks).map { $0 - $1 }).count > 1)
        let clip = NLEClip(sourceID: input.id, start: 0, sourceIn: 0, sourceOut: input.duration)
        let seq = NLESequence(name: "Original", settings: .init(width: 270, height: 480),
                              tracks: [.init(name: "V1", kind: .video, clips: [clip])])
        let project = NLEProject(sources: [original], sequences: [seq])
        let first = try NLEPicture(project, sequenceID: seq.id)
        let second = try NLEPicture(project, sequenceID: seq.id, proxies: [input.id: preview])
        for time in [ticks[0], ticks[ticks.count/2], ticks.last!] {
            let a = try await first.frame(at: time)
            let b = try await second.frame(at: time)
            let bytesA = a.dataProvider!.data! as Data, bytesB = b.dataProvider!.data! as Data
            var delta = 0
            for y in stride(from: 4, to: a.height, by: 10) {
                for x in stride(from: 4, to: a.width, by: 10) {
                    for channel in 0..<4 {
                        delta += abs(Int(bytesA[y*a.bytesPerRow + x*4 + channel]) - Int(bytesB[y*b.bytesPerRow + x*4 + channel]))
                    }
                }
            }
            precondition(delta < 48*27*4*12)
        }
        print("PASS \(ticks.count) exact VFR timestamps, orientation and visible picture samples at start, middle and end")
        let hidden = cwd.appendingPathComponent("unmounted.mov")
        try fm.moveItem(at: input.url, to: hidden)
        let output = cwd.appendingPathComponent("forbidden.mov")
        do {
            try await NLEWriter.write(project, sequenceID: seq.id, to: output)
            fatalError("proxy exported")
        } catch { precondition(!fm.fileExists(atPath: output.path)) }
        let noOriginal = try await cache.clear { [] }
        precondition(noOriginal == 0)
        try fm.moveItem(at: hidden, to: input.url)
        let owner = UUID()
        NLEProxyCache.protect([copy.url], owner: owner)
        let pinned = try await cache.clear { [] }
        NLEProxyCache.protect([], owner: owner)
        let running = try await cache.clear { [copy.url] }
        precondition(pinned == 0 && running == 0)
        let unknown = dir.appendingPathComponent(UUID().uuidString + ".mov")
        try fm.copyItem(at: copy.url, to: unknown)
        let removed = try await cache.clear { [] }
        precondition(removed == 1 && fm.fileExists(atPath: unknown.path) && !fm.fileExists(atPath: copy.url.path))
        let regenerated = try await cache.generate(input, limit: limit)
        precondition(regenerated.url != copy.url)
        let changed = try FileHandle(forWritingTo: regenerated.url)
        try changed.write(contentsOf: Data("changed".utf8))
        try changed.close()
        let stale = try await cache.clear { [] }
        precondition(stale == 0 && fm.fileExists(atPath: regenerated.url.path))
        print("PASS export blocked without original, preview and jobs protected, concurrent cleanup refused, regeneration and modified-file retention")
    }
}
