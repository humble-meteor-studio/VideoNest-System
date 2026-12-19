// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import AVFoundation

@main @MainActor struct PrecisionChecks {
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
    #if !BASELINE
    static func frameID(_ image: CGImage) throws -> Int {
        var values = [UInt8](repeating: 0, count: 12)
        try values.withUnsafeMutableBytes { pixels in
            guard let context = CGContext(data: pixels.baseAddress, width: 12, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 12, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw Failure(message: "Cannot read test frame")
            }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 12, height: 1))
        }
        return values.enumerated().reduce(0) { $0 | ($1.element > 128 ? 1 << $1.offset : 0) }
    }
    static func rounding(_ editor: ClipEditor, clipIndex: Int, offset: Double, fps: Int, frame: Int) async throws {
        let local = Double(frame) / Double(fps)
        let point = offset + local
        let tick = CMTime(value: Int64(offset) * 600_000 + Int64(frame) * (600_000 / Int64(fps)), timescale: 600_000)
        try check(try ClipExport.presentationTime(point) == tick, "rounded editor time")
        let clip = editor.timeline!.clips[clipIndex]
        let crop = EditCropSource(clip: clip, assetURL: clip.url, time: point - offset)
        guard let picture = await crop.picture() else { throw Failure(message: "No crop picture") }
        try check(try frameID(picture.image) == frame, "wrong crop frame")
        editor.select(start: offset, end: point)
        editor.play(selection: true)
        try check(editor.player.currentItem?.forwardPlaybackEndTime == tick, "wrong preview end")
        editor.stop()
        editor.seek(point)
        editor.boundary(true, editor.timeline!.time)
        editor.step(1)
        editor.boundary(false, editor.timeline!.time)
        try check(abs(editor.timeline!.start - point) < 1e-6, "wrong input sample")
        try await save(editor, "Round" + String(fps) + ".mp4")
        print("PASS rounded crop, selection end and I/O frame", frame, "at", fps, "fps")
    }
    static func save(_ editor: ClipEditor, _ filename: String, _ choice: ClipEditor.Output = .selection) async throws {
        print("Checking", filename)
        editor.confirmSave(choice)
        try await settle(editor)
        editor.confirming = false
        editor.save(to: root.appendingPathComponent(filename))
        try await settle(editor)
        editor.saved = nil
    }
    #endif
    static func main() async {
        do {
            try check(root.lastPathComponent.hasPrefix("vn-precision."), "Run via Precision.sh")
            DispatchQueue.global().asyncAfter(deadline: .now() + 180) { exit(7) }
            NSApplication.shared.setActivationPolicy(.prohibited)
            let editor = ClipEditor()
            defer { editor.shutdown() }
            editor.player.isMuted = true
            editor.load(root.appendingPathComponent("Sample25.mp4"), at: 0)
            try await settle(editor)
            #if !BASELINE
            try await rounding(editor, clipIndex: 0, offset: 0, fps: 25, frame: 41)
            #endif
            for x in [10.0, 40.0] {
                editor.seek(x)
                editor.boundary(true, editor.timeline!.time)
                editor.seek(x + 10)
                editor.boundary(false, editor.timeline!.time)
                editor.markRange()
            }
            let t = editor.timeline!
            let plan = try await ClipExport.prepare(t.sequence)
            print("I/O/M start = \(t.ranges.last!.start) duration = \(plan.duration)")
            #if !BASELINE
            try check(t.ranges.map(\.start) == [10,40] && t.ranges.map(\.end) == [20,50], "I/O/M marks")
            editor.previewOutput(.joined)
            try await settle(editor)
            let preview = editor.outputPreview?.currentItem
            let duration = try await preview?.asset.load(.duration)
            try check(duration?.seconds == 20 && editor.timeline == t, "joined preview disturbed timeline")
            editor.endOutputPreview()
            editor.previewOutput(.separate)
            try await settle(editor)
            try check(editor.outputPreview?.items().count == 2, "wrong preview queue")
            editor.endOutputPreview()
            editor.confirmSave(.joined)
            try await settle(editor)
            editor.confirming = false
            try check(editor.outputDuration == 20 && editor.outputCount == 1, "wrong plan")
            editor.save(to: root.appendingPathComponent("Joined.mp4"))
            try await settle(editor)
            editor.saved = nil
            editor.boundary(false, 8)
            try check(editor.timeline!.start == 0 && editor.timeline!.end == 8, "reverse Out")
            editor.undo()
            try await settle(editor)
            try check(editor.timeline!.start == 40 && editor.timeline!.end == 50, "undo")
            editor.undo(redo: true)
            try await settle(editor)
            try check(editor.timeline!.end == 8, "redo")
            editor.boundary(false, editor.timeline!.time)
            try check(editor.timeline!.time == 8 && editor.timeline!.end == 8, "repeated Out drift")
            editor.boundary(true, 12, dragging: true)
            editor.finishDrag()
            try check(abs(editor.timeline!.start - 7.96) < 1e-6 && editor.timeline!.end == 8, "start drag crossed")
            editor.nudge(true, by: 1)
            try check(editor.timeline!.end == 8, "nudge crossed")
            editor.boundary(true, 8)
            try check(editor.timeline!.start == 8 && editor.timeline!.end == 60, "adjacent range")
            editor.boundary(true, 15)
            editor.boundary(false, 23)
            editor.markRange()
            try check(editor.timeline!.ranges.last!.start == 15 && editor.timeline!.ranges.count == 3, "overlap")
            print("PASS joined and separate previews, reversed order, undo/redo, handle limits and intentional overlap")
            #endif
            editor.addClips([root.appendingPathComponent("Sample60.mp4")])
            try await settle(editor)
            editor.boundary(true, 70)
            editor.boundary(false, 70 + 1.0 / 60)
            let length = editor.timeline!.end - editor.timeline!.start
            print("25/60 duration = \(length)")
            #if BASELINE
            try check(abs(plan.duration - 40.04) < 1e-6 && abs(length - 0.04) < 1e-6, "baseline mismatch")
            print("REPRODUCED both defects")
            #else
            try check(abs(plan.duration - 20) < 1e-6 && abs(length - 1.0 / 60) < 1e-6, "wrong ranges")
            for direct in [false, true] {
                if direct { editor.select(start: 70, end: 70 + 1.0 / 60) }
                try await save(editor, direct ? "Direct.mp4" : "Frame.mp4")
            }
            editor.editRanges { $0.removeAll() }
            for start in [10.0, 40.0] {
                editor.select(start: start, end: start + 10)
                editor.markRange()
            }
            try await save(editor, "DirectJoined.mp4", .joined)
            try await rounding(editor, clipIndex: 1, offset: 60, fps: 60, frame: 247)
            editor.seek(60)
            editor.step(-1)
            try check(abs(editor.timeline!.time - 59.96) < 1e-6, "25 fps edge")
            editor.step(1)
            editor.step(1)
            try check(abs(editor.timeline!.time - 60 - 1.0/60) < 1e-6, "60 fps edge")
            editor.addClips([root.appendingPathComponent("Sample24.mp4"), root.appendingPathComponent("VFR.mp4")])
            try await settle(editor)
            editor.select(start: 100, end: 120)
            editor.nudge(false, by: 1)
            try check(abs(editor.timeline!.end - 120 - 1.0/24) < 1e-6, "24 fps edge")
            editor.nudge(false, by: -2)
            try check(abs(editor.timeline!.end - 120 + 1.0/60) < 1e-6, "60 fps before join")
            editor.seek(180)
            editor.step(1)
            try check(abs(editor.timeline!.time - 180 - 1.0/60) < 1e-6, "VFR short")
            editor.step(1)
            try check(abs(editor.timeline!.time - 180 - 4.0/60) < 1e-6, "VFR long")
            editor.boundary(true, 180 + 1.0/60)
            editor.boundary(false, 180 + 4.0/60)
            try check(abs(editor.timeline!.end - editor.timeline!.start - 3.0/60) < 1e-6, "VFR boundary")
            try await save(editor, "FrameVFR.mp4")
            editor.boundary(true, 130)
            editor.boundary(false, 130 + 1.0 / 24)
            try await save(editor, "Frame24.mp4")
            print("PASS mixed 25/60/24 fps, forward and reverse at joins and VFR short and long samples")
            editor.editRanges { $0.removeAll() }
            // One second from each source. Alternate 330 and 880 Hz so both
            // sides of every cut can be checked after independent decoding.
            for start in [10.0, 100.0, 132.0, 182.0] {
                editor.select(start: start, end: start + 1)
                editor.markRange()
            }
            for quality in [ClipExport.Quality.high, .balanced, .compact] {
                editor.apply { $0.settings.quality = quality }
                try await settle(editor)
                let file = "Mixed" + quality.title + ".mp4"
                try await save(editor, file, .joined)
                let output = AVURLAsset(url: root.appendingPathComponent(file))
                let generator = AVAssetImageGenerator(asset: output)
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                let tail = try await generator.image(at: CMTime(value: 3999, timescale: 1000))
                try check(try frameID(tail.image) == 179, "last picture did not survive through end")
                let audio = try await output.loadTracks(withMediaType: .audio).first
                let stop = try await audio?.load(.timeRange).end
                try check((stop?.seconds ?? 0) >= 3.999, "mixed audio shortened")

                // This stall also reproduced with no player and no audio.
                // Keep both pure video and the concurrent muxer covered.
                let current = editor.timeline!
                var muted = current.settings
                muted.audioIndex = nil
                let silent = try await ClipExport.prepare(current.sequence, settings: muted)
                let silentURL = root.appendingPathComponent("Muted" + quality.title + ".mp4")
                try await ClipExport.save(silent, to: silentURL, allowReencoding: true)
                let mutedAudio = try await AVURLAsset(url: silentURL).loadTracks(withMediaType: .audio)
                try check(mutedAudio.isEmpty, "unexpected audio in muted mixed export")
                if quality == .high {
                    let cancelPlan = try await ClipExport.prepare(current.sequence, settings: current.settings)
                    let cancelled = root.appendingPathComponent("Cancelled.mp4")
                    let task = Task {
                        try await ClipExport.save(cancelPlan, to: cancelled, allowReencoding: true) { progress in
                            if progress > 0.26 && progress < 0.45 { withUnsafeCurrentTask { $0?.cancel() } }
                        }
                    }
                    do {
                        try await task.value
                        throw Failure(message: "export ignored cancellation after first join")
                    } catch is CancellationError {
                        try check(!FileManager.default.fileExists(atPath: cancelled.path), "partial file on cancellation")
                    }
                    print("PASS cancelled in second segment without publishing output")
                }

                // End one second earlier, on the 50 ms held sample. macOS
                // can give the final picture only 16.7 ms in this case.
                let held = Array(current.sequence.dropLast()) + current.range(181, 182)
                let plan = try await ClipExport.prepare(held, settings: current.settings)
                let target = root.appendingPathComponent("Held" + quality.title + ".mp4")
                do {
                    try await ClipExport.save(plan, to: target, allowReencoding: true)
                    let saved = AVAssetImageGenerator(asset: AVURLAsset(url: target))
                    saved.requestedTimeToleranceBefore = .zero
                    saved.requestedTimeToleranceAfter = .zero
                    let image = try await saved.image(at: CMTime(value: 3999, timescale: 1000))
                    try check(try frameID(image.image) == 117, "accepted a missing final VFR picture")
                    print("PASS held VFR frame through end", quality.title)
                } catch let reason as ClipExport.Failure {
                    try check(reason.errorDescription == ClipExport.Failure.shortPicture.errorDescription &&
                              !FileManager.default.fileExists(atPath: target.path), "unsafe VFR output: " + reason.localizedDescription)
                    print("PASS rejected shortened VFR tail without publishing a copy", quality.title)
                }
            }
            // Neither duration lands on the 600 Hz writer grid. Check the
            // first and final picture of both snippets despite quantization.
            editor.editRanges { $0.removeAll() }
            for (start, end) in [(10.0, 10.123456), (100.0, 100.523456)] {
                editor.select(start: start, end: end)
                editor.markRange()
            }
            try await save(editor, "Fractional.mp4", .joined)
            print("PASS mixed-rate exports and non-integral cut")
            #endif
            #if !BASELINE
            let framing = ClipEditor()
            defer { framing.shutdown() }
            framing.player.isMuted = true
            framing.load(root.appendingPathComponent("Sample25.mp4"), at: 0)
            try await settle(framing)
            framing.addClips(["Portrait.mp4","Sample25.mp4"].map { root.appendingPathComponent($0) })
            try await settle(framing)
            framing.apply {
                $0.settings.crop = CGRect(x: 0, y: 0, width: 0.75, height: 1)
                $0.settings.quarterTurns = 1
                $0.settings.quality = .balanced
            }
            try await settle(framing)
            framing.select(start: 61, end: 63)
            framing.previewOutput()
            try await settle(framing)
            let outputSize = framing.outputPreview?.currentItem?.videoComposition?.renderSize
            try check(outputSize != nil && outputSize != framing.prepared?.outputSize, "framing")
            framing.endOutputPreview()
            framing.confirmSave()
            try await settle(framing)
            framing.confirming = false
            try check(!framing.saveDetails.contains("Multichannel") && framing.saveDetails.contains("subtitles"), "mono warnings")
            let rendered = root.appendingPathComponent("Rendered.mp4")
            framing.save(to: rendered)
            try await settle(framing)
            let asset = AVURLAsset(url: rendered)
            let video = try await asset.loadTracks(withMediaType: .video).first
            let size = try await video?.load(.naturalSize)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let filmLength = try await asset.load(.duration).seconds
            try check(size == outputSize && audio.count == 1 && abs(filmLength - 2) < 0.05, "preview/export mismatch")
            print("PASS portrait crop, rotation, frame size, duration and audio")
            let hdr = ClipEditor()
            defer { hdr.shutdown() }
            hdr.player.isMuted = true
            hdr.load(root.appendingPathComponent("HDR.mp4"), at: 0)
            try await settle(hdr)
            hdr.select(start: 0, end: 1)
            hdr.markRange()
            hdr.select(start: 1, end: 2)
            hdr.markRange()
            let hdrSource = hdr.timeline!.range(0, 1)
            let singleHigh = try await ClipExport.prepare(hdrSource, settings: .init(forceEncoding: true))
            try check(!singleHigh.details.contains("Stereo AAC.") && singleHigh.details.contains("HDR"),
                      "single-source High lost native rendering")
            let mixedHigh = try await ClipExport.prepare(hdrSource + editor.timeline!.range(0, 1))
            try check(mixedHigh.details.contains("High quality") && mixedHigh.details.contains("Stereo AAC.") &&
                      mixedHigh.lossWarnings.contains { $0.contains("8-bit") && $0.contains("HDR") } &&
                      mixedHigh.lossWarnings.contains { $0.contains("Multichannel") && $0.contains("stereo") },
                      "missing High mixed-source color or channel warning")
            print("PASS High preserves single-source preset and warns on mixed-source HDR and surround")
            for quality in [ClipExport.Quality.balanced, .compact] {
                hdr.apply { $0.settings.forceEncoding = true; $0.settings.quality = quality }
                try await settle(hdr)
                for choice in [ClipEditor.Output.separate, .selection] {
                    hdr.confirmSave(choice)
                    try await settle(hdr)
                    hdr.confirming = false
                    let details = hdr.saveDetails
                    for phrase in ["8-bit", "HDR", "10-bit", "Multichannel", "stereo", "Other tracks and subtitles"] {
                        try check(details.contains(phrase), "missing " + phrase + " in " + details)
                    }
                }
                hdr.save(to: root.appendingPathComponent(quality.title + ".mp4"))
                try await settle(hdr)
                hdr.saved = nil
            }
            print("PASS Balanced and Compact warn before HDR10 and 5.1 loss for separate ranges and selected clip")
            #endif
        } catch { print(error); exit(1) }
    }
}
