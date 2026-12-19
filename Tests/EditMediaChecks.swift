// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

@main @MainActor enum EditMediaChecks {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static let files = FileManager.default
    static let root = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
    static func input(_ name: String) -> URL { root.appendingPathComponent("inputs/" + name) }

    static func main() async {
        do {
            guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil else {
                throw Failure("Use EditMedia.sh")
            }
            NSApplication.shared.setActivationPolicy(.prohibited)
            let direct = EditMedia()
            for name in ["native.mp4", "native.m4v", "native.mov"] {
                let url = input(name)
                guard EditMedia.accepts(url), try await direct.prepare(url) == url else {
                    throw Failure("Native file was remuxed")
                }
            }
            UserDefaults.standard.setVolatileDomain(["allowLosslessRemux": false], forName: UserDefaults.argumentDomain)
            guard !EditMedia.accepts(input("avc.mkv")), !EditMedia.accepts(input("clip.insv")),
                  !EditMedia.accepts(URL(string: "https://example.invalid/video.mp4")!) else {
                throw Failure("Ineligible input")
            }
            do {
                _ = try await direct.prepare(input("avc.mkv"))
                throw Failure("Compatibility preference ignored")
            } catch PlaybackError.compatibilityDisabled {}
            UserDefaults.standard.setVolatileDomain(["allowLosslessRemux": true], forName: UserDefaults.argumentDomain)
            print("PASS native URLs, camera exclusion, local files and disabled compatibility")

            let playback = root.appendingPathComponent("playback.mp4")
            try await SystemRemux.copy(input("alternate-dts.mkv"), to: playback)
            let remaining = try await ClipExport.localAsset(playback).loadTracks(withMediaType: .audio)
            guard remaining.count == 1 else { throw Failure("Playback fallback changed") }
            for name in ["hevc.mkv", "alternate-dts.mkv", "captions.mkv", "attachment.mkv",
                         "vp8.webm", "vorbis.webm", "wma.asf", "windows.wmv"] {
                let media = EditMedia()
                do {
                    _ = try await media.prepare(input(name))
                    throw Failure("Unsupported track accepted: " + name)
                } catch let error as Failure { throw error }
                catch {
                    guard media.preparedURLs.isEmpty else { throw Failure("Failed preparation retained a copy") }
                    print("PASS rejected", name, error.localizedDescription)
                }
            }
            try await safety()
            try await editorWorkflow()
            for name in ["avc.mkv", "silent.mkv", "flac.mkv", "mjpeg.avi", "avc.avi", "mjpeg.asf", "vp9.webm"] {
                try await exercise(name)
            }
        } catch {
            print("FAIL", error, (error as NSError).userInfo)
            exit(1)
        }
    }

    static func segment(_ url: URL) throws -> ClipExport.Segment {
        guard let stamp = CacheStamp(url) else { throw Failure("Missing source") }
        return .init(url: url, stamp: stamp, startSeconds: 1, endSeconds: 3)
    }

    static func safety() async throws {
        let source = root.appendingPathComponent("replacement.mkv")
        try files.copyItem(at: input("avc.mkv"), to: source)
        var media: EditMedia? = EditMedia()
        let temporary = try await media!.prepare(source)
        let parent = temporary.deletingLastPathComponent()
        for (url, permission) in [(temporary, 0o600), (parent, 0o700)] {
            let mode = try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            guard mode?.intValue == permission else { throw Failure("Incorrect staging permissions") }
        }
        let plan = try await ClipExport.prepare([segment(source)], preparedURLs: media!.preparedURLs)
        try Data("changed".utf8).write(to: source, options: .atomic)
        do {
            _ = try await media!.prepare(source)
            throw Failure("Reused stale copy")
        } catch is ClipExport.Failure {}
        let target = root.appendingPathComponent("changed.mp4")
        do {
            try await ClipExport.save(plan, to: target, allowReencoding: true)
            throw Failure("Published from stale source")
        } catch is ClipExport.Failure {}
        media = nil
        guard !files.fileExists(atPath: parent.path), !files.fileExists(atPath: target.path) else {
            throw Failure("Staging or stale output remained on disk")
        }
        let tampered = EditMedia()
        let original = input("avc.mkv")
        let working = try await tampered.prepare(original)
        let stale = try await ClipExport.prepare([segment(original)], preparedURLs: tampered.preparedURLs)
        try Data("changed".utf8).write(to: working, options: .atomic)
        do {
            try tampered.checkSources()
            throw Failure("Modified working copy accepted")
        } catch is ClipExport.Failure {}
        do {
            try await ClipExport.save(stale, to: target, allowReencoding: true)
            throw Failure("Published from a modified working copy")
        } catch is ClipExport.Failure {}
        let task = Task { try await EditMedia().prepare(input("mjpeg.avi")) }
        task.cancel()
        do {
            _ = try await task.value
            throw Failure("Cancelled preparation completed")
        } catch is CancellationError {}
        print("PASS private staging, stale preparation/export refusal, cleanup and cancellation")
    }

    static func editorWorkflow() async throws {
        let editor = ClipEditor()
        editor.player.isMuted = true
        defer { editor.shutdown() }
        func settle() async throws {
            for _ in 0..<1000 where editor.busy != nil { try await Task.sleep(for: .milliseconds(16)) }
            guard editor.busy == nil, editor.error == nil else { throw Failure(editor.error ?? "Editor timeout") }
        }
        let source = input("avc.mkv"), other = input("mjpeg.avi")
        editor.load(source, at: 1)
        try await settle()
        editor.addClips([other])
        try await settle()
        guard editor.timeline?.clips.map(\.url) == [source, other],
              Set(editor.preparedURLs.keys) == [source, other] else {
            throw Failure("Temporary URLs escaped into the edit timeline")
        }
        editor.select(start: 1, end: 3)
        editor.confirmSave()
        try await settle()
        guard editor.confirming else { throw Failure("Missing confirmation") }
        editor.confirming = false
        let destination = root.appendingPathComponent("copies/editor.mp4")
        editor.save(to: destination)
        try await settle()
        guard editor.saved == destination else { throw Failure("Editor save") }
        print("PASS mixed MKV/AVI timeline keeps originals and saves the selected MKV range")
    }

    static func exercise(_ name: String) async throws {
        print("Checking", name)
        let source = input(name)
        let media = EditMedia()
        let file = try await media.prepare(source)
        guard file != source, EditMedia.accepts(source), media.original(for: file) == source,
              try await media.prepare(source) == file else { throw Failure("URL mapping or reuse") }
        try media.checkSources()
        let asset = ClipExport.localAsset(file)
        let expected = name == "silent.mkv" ? 0 : 1
        guard try await asset.loadTracks(withMediaType: .audio).count == expected else {
            throw Failure("Audio count changed in preparation")
        }
        let plan = try await ClipExport.prepare([segment(source)], preparedURLs: media.preparedURLs)
        let player = AVPlayer(playerItem: plan.playerItem())
        player.isMuted = true
        player.play()
        for _ in 0..<500 {
            if player.currentTime().seconds > 0.12 || player.currentItem?.status == .failed { break }
            try await Task.sleep(for: .milliseconds(16))
        }
        player.pause()
        guard player.currentItem?.status == .readyToPlay, player.currentTime().seconds > 0.12 else {
            throw Failure("Preview failed in " + name)
        }
        let destination = root.appendingPathComponent("copies/" + name + "." + plan.fileExtension)
        try await ClipExport.save(plan, to: destination, allowReencoding: !plan.isPassthrough)
        let copy = ClipExport.localAsset(destination)
        guard try await copy.loadTracks(withMediaType: .audio).count == expected,
              try await abs(copy.load(.duration).seconds - 2) < 0.05 else {
            throw Failure("Unexpected output tracks or duration")
        }
        print("PASS", name, plan.method, "2s", expected, "audio")
    }
}
