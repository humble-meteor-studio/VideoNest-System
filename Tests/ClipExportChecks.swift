// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

@main @MainActor
enum ClipExportChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func main() async {
        do { try await run() }
        catch {
            print("FAIL", error, (error as NSError).userInfo)
            exit(1)
        }
    }

    static func segment(_ name: String, _ start: Double, _ end: Double) throws -> ClipExport.Segment {
        let url = URL(fileURLWithPath: name).absoluteURL
        guard let stamp = CacheStamp(url) else { throw Failure("Missing " + name) }
        return .init(url: url, stamp: stamp, startSeconds: start, endSeconds: end)
    }

    static func run() async throws {
        let full = try segment("primary.mp4", 0, 4)
        let trim = try segment("primary.mp4", 0.32, 1.64)
        let silent = try segment("silent.mov", 0, 1)
        let portrait = try segment("portrait.mov", 0, 1)
        let folder = URL(fileURLWithPath: "copies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        func save(_ name: String, _ clips: [ClipExport.Segment], _ settings: ClipExport.Settings = .init(),
                  copy: Bool? = nil, size: CGSize? = nil, ext: String? = nil) async throws {
            print("Checking", name)
            let plan = try await ClipExport.prepare(clips, settings: settings)
            print(plan.method, plan.details)
            guard (plan.estimatedBytes ?? 0) > 0 else { throw Failure("No size estimate") }
            if let size, plan.outputSize != size { throw Failure("Incorrect resolution in confirmation") }
            if let ext, plan.fileExtension != ext { throw Failure("Incorrect container") }
            if let copy, copy != plan.isPassthrough { throw Failure("Unexpected export method") }
            let item = plan.playerItem()
            let preview = try await item.asset.load(.duration)
            guard abs(preview.seconds - plan.duration) < 0.002 else { throw Failure("Preview duration") }
            let dest = folder.appendingPathComponent(name + "." + plan.fileExtension)
            try await ClipExport.save(plan, to: dest, allowReencoding: !plan.isPassthrough)
            let duration = try await AVURLAsset(url: dest).load(.duration)
            guard abs(duration.seconds - plan.duration) <= 0.05 else { throw Failure("Wrong duration") }
            if let size {
                guard let track = try await AVURLAsset(url: dest).loadTracks(withMediaType: .video).first,
                      try await track.load(.naturalSize) == size else { throw Failure("Wrong export resolution") }
            }
            print("PASS", name, duration.seconds)
        }

        try await safety(full, trim, silent, folder)
        try await preparedMedia(folder: folder, full: full)
        let large = try segment("large.mp4", 0, 2)
        let hd = CGSize(width: 1280, height: 720)
        let preserve = ClipExport.Settings(container: .mov, resolution: .hd1080, quality: .compact)
        let data = try JSONEncoder().encode(preserve)
        guard try JSONDecoder().decode(ClipExport.Settings.self, from: data) == preserve,
              try JSONDecoder().decode(ClipExport.Segment.self, from: JSONEncoder().encode(large)) == large
        else { throw Failure("Project settings did not round-trip") }
        try await save("remux", [large], preserve, copy: true, size: CGSize(width: 1600, height: 900), ext: "mov")
        try await save("opposite", [silent], .init(container: .mp4), copy: true, ext: "mp4")
        try await save("limited", [large], .init(resolution: .hd720), copy: false, size: hd)
        try await save("balanced", [large], .init(container: .mov, resolution: .hd720, quality: .balanced),
                       copy: false, size: hd, ext: "mov")
        try await save("compact", [large], .init(resolution: .hd720, quality: .compact), copy: false, size: hd)
        try await save("portrait-limit", [large], .init(quarterTurns: 1, resolution: .sd480, quality: .balanced),
                       copy: false, size: CGSize(width: 480, height: 854))
        try await save("forced", [full], .init(quality: .compact, forceEncoding: true),
                       copy: false, size: CGSize(width: 320, height: 192))
        try await save("nosound", [silent], .init(quality: .balanced, forceEncoding: true), copy: false)
        try await save("balanced-mix", [silent, trim, silent], .init(quality: .balanced), copy: false)
        try await save("compact-vfr", [try segment("variable.mp4", 0.4, 4.4)], .init(quality: .compact), copy: false)
        let path = ClipExport.Resolution.uhd4K.fit(CGSize(width: 7200, height: 12800))
        guard path == CGSize(width: 2160, height: 3840) else { throw Failure("Portrait limit") }
        let compactBytes = try Data(contentsOf: folder.appendingPathComponent("compact.mp4")).count
        let balancedBytes = try Data(contentsOf: folder.appendingPathComponent("balanced.mov")).count
        guard compactBytes < balancedBytes else { throw Failure("Quality controls produced unexpected sizes") }
        try await save("whole", [full], copy: true)
        try await save("aac", [full], .init(audioOnly: true), copy: true)
        try await save("upright", [try segment("portrait.mov", 0, 4)], copy: true)
        try await save("sync", [try segment("primary.mp4", 1, 3)], .init(audioIndex: nil), copy: true)
        try await save("trim", [trim], copy: false)
        try await save("cut", [trim, try segment("primary.mp4", 2.4, 3.4)], copy: false)
        try await save("vfr", [try segment("variable.mp4", 0.4, 4.4)], copy: false)
        try await save("three", [try segment("long.mp4", 204, 384)])
        try await save("muted", [silent], copy: true)
        try await save("alternate", [full], .init(audioIndex: 1))
        try await save("sound", [trim], .init(audioIndex: 1, audioOnly: true), copy: false)
        try await save("mixed", [silent, trim, silent], copy: false)
        try await save("cropped", [full], .init(quarterTurns: 1, flipHorizontal: true,
            crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)), copy: false)
        try await save("portrait", [portrait], .init(quarterTurns: 1, flipHorizontal: true), copy: false)
    }

    private static func preparedMedia(folder: URL, full: ClipExport.Segment) async throws {
        let fm = FileManager.default
        let input = folder.appendingPathComponent("source.mkv")
        let rendition = folder.appendingPathComponent("temporary.mp4")
        let dest = folder.appendingPathComponent("prepared.mov")
        let maps = [input.absoluteURL: rendition]
        try fm.copyItem(at: URL(fileURLWithPath: "original.mkv"), to: input)
        try fm.copyItem(at: full.url, to: rendition)
        let item = try segment(input.path, 0, 4)
        let plan = try await ClipExport.prepare([item], settings: .init(container: .mov), preparedURLs: maps)
        guard plan.details.contains("prepared") else { throw Failure("Missing rendition warning") }
        try await ClipExport.save(plan, to: dest, allowReencoding: false)
        let changed = folder.appendingPathComponent("unexpected.mov")
        let sentinel = Data("replaced".utf8)
        try sentinel.write(to: rendition, options: .atomic)
        do {
            try await ClipExport.save(plan, to: changed, allowReencoding: true)
            throw Failure("Modified rendition accepted")
        } catch is ClipExport.Failure {}
        try Data(contentsOf: full.url).write(to: rendition, options: .atomic)
        let fresh = try await ClipExport.prepare([item], settings: .init(container: .mov), preparedURLs: maps)
        try sentinel.write(to: input, options: .atomic)
        do {
            try await ClipExport.save(fresh, to: changed, allowReencoding: true)
            throw Failure("Modified original accepted")
        } catch is ClipExport.Failure {}
        guard !fm.fileExists(atPath: changed.path) else { throw Failure("Unsafe copy published") }
        print("PASS prepared source export and changed file rejection")
    }

    private static func safety(_ full: ClipExport.Segment, _ trim: ClipExport.Segment,
                               _ silent: ClipExport.Segment, _ folder: URL) async throws {
        let fm = FileManager.default
        let target = folder.appendingPathComponent("target.mp4")
        let plan = try await ClipExport.prepare([trim])
        let sentinel = Data("Pre-existing file".utf8)
        do {
            try await ClipExport.save(plan, to: target, allowReencoding: false)
            throw Failure("Silently transcoded")
        } catch is ClipExport.Failure {}
        do {
            _ = try await ClipExport.prepare([silent], settings: .init(audioIndex: 1))
            throw Failure("Missing track accepted")
        } catch is ClipExport.Failure {}
        do {
            _ = try await ClipExport.prepare([silent, full, silent], settings: .init(audioOnly: true))
            throw Failure("M4A would lose silence")
        } catch is ClipExport.Failure {}
        do {
            try await ClipExport.save(plan, to: full.url, allowReencoding: true)
            throw Failure("Overwrite accepted")
        } catch MovieDestination.Failure.exists {}

        let cancellation = Task {
            try await ClipExport.save(plan, to: target, allowReencoding: true) { fraction in
                if fraction > 0.9 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            try await cancellation.value
            throw Failure("Cancellation ignored")
        } catch is CancellationError {}
        let custom = try await ClipExport.prepare([full], settings: .init(quality: .compact, forceEncoding: true))
        let interrupted = Task {
            try await ClipExport.save(custom, to: target, allowReencoding: true) { fraction in
                if fraction > 0.1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            try await interrupted.value
            throw Failure("Custom encoder cancellation ignored")
        } catch is CancellationError {}
        guard try fm.contentsOfDirectory(atPath: folder.path).isEmpty else { throw Failure("Temporary leftovers") }

        let stale = folder.appendingPathComponent("stale.mp4")
        try fm.copyItem(at: full.url, to: stale)
        let obsolete = try await ClipExport.prepare([segment(stale.path, 0, 4)])
        try sentinel.write(to: stale, options: .atomic)
        do {
            try await ClipExport.save(obsolete, to: target, allowReencoding: true)
            throw Failure("Changed source accepted")
        } catch is ClipExport.Failure {}

        do {
            try await ClipExport.save(plan, to: target, allowReencoding: true) { fraction in
                if fraction > 0.9 { try? sentinel.write(to: target, options: .withoutOverwriting) }
            }
            throw Failure("Lost a competing file")
        } catch MovieDestination.Failure.exists {}
        guard try Data(contentsOf: target) == sentinel,
              try fm.contentsOfDirectory(atPath: folder.path).sorted() == ["stale.mp4", "target.mp4"]
        else { throw Failure("Wrong folder contents") }
        print("PASS consent, missing audio, cancellation, stale input, no overwrite and staging cleanup")
    }
}
