// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
import Darwin

/// Isolated, muted Player instrument. Render readiness uses presentation timestamps
/// of available AVPlayer frames, not completion callbacks or physical scan-out.
@main @MainActor enum PlayerBaseline {
    struct Failure: Error { let message: String }
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func report(_ key: String, _ value: Double) {
        print("MEASURE", key, value)
    }
    static func wait(_ key: String, _ ready: () -> Bool) async throws {
        let until = now + 30
        while !ready() {
            if now > until { throw Failure(message: "Timeout " + key) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    static func memory(_ key: String) throws {
        var vm = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.stride)
        let vmResult = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        guard vmResult == KERN_SUCCESS else { throw Failure(message: "Physical footprint") }
        report(key + ".physical_MiB", Double(vm.phys_footprint) / 1048576)
        report(key + ".physical_peak_MiB", Double(vm.ledger_phys_footprint_peak) / 1048576)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw Failure(message: "RSS") }
        report(key + ".rss_MiB", Double(info.resident_size)/1048576)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure(message: "maxRSS") }
        report(key + ".peak_MiB", Double(usage.ru_maxrss)/1048576)
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }
    // Optional same-process contention probe. Run real work at utility
    // priority. Let the last pass finish, including verification and cleanup.
    actor Workload {
        private var done = false
        func finish() { done = true }
        func measure(mode: String, library: URL, movie: URL) async throws -> (Int, Int64, Double) {
            let start = ProcessInfo.processInfo.systemUptime
            var count = 0
            var bytes: Int64 = 0
            repeat {
                try Task.checkCancellation()
                switch mode {
                case "index":
                    // This fixture contains no camera recordings. Drain temporary
                    // Foundation objects after every complete recursive scan.
                    let scanned = try autoreleasepool {
                        try FolderListing.read(library, options: .init(recursive: true),
                                               order: .name, includeCandidates: true).media?.files.count
                    }
                    guard scanned == 10_000 else { throw Failure(message: "Incomplete index") }
                    try await Task.sleep(for: .milliseconds(150))
                #if VN_MULTITRACK
                case "proxy", "queue":
                    let file = movie.deletingLastPathComponent().appendingPathComponent("load.mp4")
                    let source = try await NLEImport.scan(file)
                    let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
                    if mode == "proxy" {
                        try await NLEProxyWriter.write(source, to: target, check: { try Task.checkCancellation() },
                                                      progress: { _ in })
                    } else {
                        let clip = NLEClip(sourceID: source.id, start: 0, sourceIn: 0, sourceOut: source.duration)
                        var sound = clip
                        sound.id = UUID()
                        let sequence = NLESequence(name: "Load", tracks: [
                            NLETrack(name: "V1", kind: .video, clips: [clip]),
                            NLETrack(name: "A1", kind: .audio, clips: [sound])])
                        try await NLEWriter.write(NLEProject(sources: [source], sequences: [sequence]),
                                                  sequenceID: sequence.id, to: target)
                    }
                    bytes += Int64(try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                    try FileManager.default.removeItem(at: target)
                #endif
                case "export":
                    let source = movie.deletingLastPathComponent().appendingPathComponent("load.mp4")
                    guard let stamp = CacheStamp(source) else { throw Failure(message: "Missing load media") }
                    let plan = try await ClipExport.prepare([.init(url: source, stamp: stamp, startSeconds: 0, endSeconds: 6)],
                                                            settings: .init(forceEncoding: true))
                    let scratch = FileManager.default.temporaryDirectory
                    let target = scratch.appendingPathComponent(UUID().uuidString + ".mp4")
                    guard let space = try scratch.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
                          space > 6 << 30 else { throw Failure(message: "Insufficient free space") }
                    try await ClipExport.save(plan, to: target, allowReencoding: true)
                    guard let size = CacheStamp(target)?.size, size > 0, !plan.isPassthrough,
                          CacheStamp(source) == stamp else { throw Failure(message: "Invalid export") }
                    bytes += Int64(size)
                    try FileManager.default.removeItem(at: target)
                default: throw Failure(message: "Unknown load")
                }
                count += 1
            } while !done
            return (count, bytes, ProcessInfo.processInfo.systemUptime - start)
        }
    }

    static func run() async throws {
        let start = now
        let args = CommandLine.arguments
        guard args.count == 4, let iterations = Int(args[3]), iterations >= 0,
              ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil
        else { throw Failure(message: "Expected isolated folder, sample and iteration count") }
        let library = URL(fileURLWithPath: args[1], isDirectory: true).standardizedFileURL
        // mktemp can return a double slash if TMPDIR already ends in '/'.
        // Match MediaQueue.open's URL canonicalization in the readiness check.
        let movie = URL(fileURLWithPath: args[2], isDirectory: false).standardizedFileURL
        NSApplication.shared.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: false,
            "resumeFolder": false, "sidebarRecursive": true], forName: UserDefaults.argumentDomain)
        let p = Playback()
        p.player.isMuted = true
        let player = ZoomablePlayerView()
        player.player = p.player
        player.controlsStyle = .none
        let window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 1160,height: 780),
                              styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let footer = FullScreenFooter(mouseButtonDown: { false })
        let host = PlayerView(playback: p, playerView: player, fullScreenFooter: footer,
            chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        report("controls.ms", (now - start)*1000)
        try await Task.sleep(for: .milliseconds(250))
        try memory("idle")
        let begin = now
        p.open([library])
        try await wait("list") { !p.visibleFiles.isEmpty }
        report("list.ms", (now - begin)*1000)
        try await wait("count") { p.visibleFiles.count == 10_000 }
        report("count.ms", (now - begin)*1000)
        guard let first = p.activeFile else { throw Failure(message:"no active file") }
        func presented(_ output: AVPlayerItemVideoOutput, _ t: CMTime, _ target: Double, tolerance: Double) -> Bool {
            guard t.isNumeric, abs(t.seconds - target) < tolerance + 0.04,
                  output.hasNewPixelBuffer(forItemTime:t) else { return false }
            let frame = output.pixelBufferAndDisplayTime(forItemTime:t)
            return frame.pixelBuffer != nil && abs(frame.itemTimeForDisplay.seconds - target) < tolerance
        }
        func ready(_ file: URL, _ before: AVPlayerItem?) async throws {
            try await wait("ready " + file.lastPathComponent) {
                p.activeFile == file && p.phase == .ready && p.player.currentItem != nil && p.player.currentItem !== before
            }
            guard let item = p.player.currentItem else { throw Failure(message: "no item") }
            let output = FrameExport.output()
            item.add(output)
            defer { item.remove(output) }
            try await wait("picture") {
                let t = item.currentTime()
                return p.activeFile == file && p.player.currentItem === item &&
                    presented(output, t, t.seconds, tolerance: 0.045)
            }
        }
        try await ready(first, nil)
        report("folder.frame.ms", (now - begin)*1000)
        guard p.clipEditor == nil && p.workspace == .player else { throw Failure(message: "Unexpected Edit") }
        try await Task.sleep(for: .milliseconds(250))
        try memory("playing")
        if iterations > 0 {
            let worker = Workload()
            let job = ProcessInfo.processInfo.environment["VN_PLAYER_LOAD"].map { mode in
                Task.detached(priority: .utility) {
                    try await worker.measure(mode: mode, library: library, movie: movie)
                }
            }
            defer { job?.cancel() }
            try await Task.sleep(for: .milliseconds(250))
            let group = Dictionary(grouping: p.visibleFiles, by: { $0.pathExtension.lowercased() })
            for ext in group.keys.sorted() {
                let files = group[ext]!
                for file in files.filter({$0 != p.activeFile}).prefix(iterations) {
                    let before = p.player.currentItem
                    let t = now
                    p.select(file)
                    try await ready(file, before)
                    report(ext + ".switch.ms",(now-t)*1000)
                }
            }
            let old = p.player.currentItem
            p.open([movie], expandSingle:false)
            try await ready(movie, old)
            guard let item = p.player.currentItem, item.duration.seconds > 60 else { throw Failure(message:"test movie") }
            let output = FrameExport.output()
            item.add(output)
            defer { item.remove(output) }
            let ext = movie.pathExtension.lowercased()
            try await wait("motion") { p.player.timeControlStatus == .playing }
            p.engine.seek(to: 15)
            try await wait("anchor") { presented(output,item.currentTime(),15,tolerance:0.15) }
            for _ in 0..<iterations {
                for step in [4.0, -4.0] {
                    try await Task.sleep(for: .milliseconds(40))
                    try await wait("playing") { p.player.timeControlStatus == .playing }
                    let target = item.currentTime().seconds + step
                    let key = ext + (step > 0 ? ".skip.forward.ms" : ".skip.back.ms")
                    let t = now
                    p.skip(step)
                    try await wait(key) { presented(output,item.currentTime(),target,tolerance:0.05) }
                    report(key,(now-t)*1000)
                }
            }
            for i in 0..<iterations {
                for target in [35.0 + Double(i%10)*0.32, 12.0 + Double(i%10)*0.28] {
                    let key = ext + (target > 30 ? ".scrub.forward.ms" : ".scrub.back.ms")
                    let t = now
                    p.engine.previewSeek(to:target)
                    try await wait(key) { presented(output,item.currentTime(),target,tolerance:0.11) }
                    report(key,(now-t)*1000)
                }
            }
            p.engine.seek(to: 12)
            try await wait("resumed") { p.player.timeControlStatus == .playing }
            try memory("transport")
            if let job {
                await worker.finish()
                let (passes, bytes, seconds) = try await job.value
                print("LOAD", passes, "passes", bytes, "bytes", seconds, "s")
                guard passes >= 2 else { throw Failure(message: "Insufficient background activity") }
                try memory("afterWork")
            }
        }
        guard p.clipEditor == nil && p.workspace == .player else { throw Failure(message:"Player changed workspace") }
        await p.shutdown()
        print("PASS")
    }
}
