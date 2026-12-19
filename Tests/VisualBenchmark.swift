// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

// One process and profile per trial. Use the same first twelve synthetic clips,
// decision sequence and viewport. Timings are scripted, not a usability study.
@main @MainActor
enum VisualBenchmark {
    static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<3000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw NSError(domain: label, code: 1)
    }

    static func scrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.hasVerticalScroller { return scroll }
        for child in view.subviews {
            if let found = scrollView(child) { return found }
        }
        return nil
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let count = Int(CommandLine.arguments[2])!
        precondition(ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true, "reviewAdvance": false,
            "resumeFolder": false, "sidebarRecursive": false], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let movies = root.appendingPathComponent("Synthetic", isDirectory: true)
        try fm.createDirectory(at: movies, withIntermediateDirectories: false)
        for i in 0..<count {
            try fm.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[3]),
                            to: movies.appending(path: String(format: "%05d.mp4", i)))
        }
        let p = Playback()
        p.player.isMuted = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 780),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let clock = ContinuousClock()
        let start = clock.now
        p.open(try fm.contentsOfDirectory(at: movies, includingPropertiesForKeys: nil), expandSingle: false)
        do { try await wait("open") { p.queue?.files.count == count && p.phase == .ready } } catch { print("FAIL", p.phase, p.openError as Any, p.queue?.files.count as Any); exit(1) }
        p.startReview()
        try await wait("prepare") { p.canRate && p.visibleFiles.count == count }
        let sample = Array(p.visibleFiles.prefix(12))
        #if VISUAL_BASELINE
        let host = NSHostingView(rootView: ThumbnailList(playback: p, onInteraction: { _ in },
                                                        loadsImages: true, focusRequest: 0))
        #else
        let host = NSHostingView(rootView: VisualReviewView(playback: p, close: {}, openVideo: { _, _ in }, cleanup: {}))
        #endif
        host.sizingOptions = []
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await wait("scroll") { scrollView(host) != nil }
        guard let scroll = scrollView(host) else { throw CocoaError(.coderValueNotFound) }
        guard await ThumbnailLoader.shared.image(for: sample[0]) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let usable = clock.now
        var delays = [Duration]()
        for step in [1,2,3,4,0] {
            let time = clock.now
            scroll.contentView.scroll(to: NSPoint(x: 0, y: step * 365))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(1))
            host.layoutSubtreeIfNeeded()
            delays.append(clock.now - time)
        }
        let review = clock.now
        var opened = 1
        for (i, url) in sample.enumerated() {
            let decision: ReviewStatus = [.keep, .again, .removeLater][i % 3]
            guard await ThumbnailLoader.shared.image(for: url) != nil else { throw CocoaError(.fileReadCorruptFile) }
            #if VISUAL_BASELINE
            if i > 0 { p.select(url); opened += 1 }
            try await wait("player") { p.activeFile == url && p.canRate }
            p.rate(decision)
            #else
            p.visualState.choose(url, in: p.visibleFiles)
            precondition(p.visualRate(decision, file: url, expectedID: p.reviews.cachedID(for: url)!))
            #endif
            host.layoutSubtreeIfNeeded()
        }
        p.reviews.flush()
        let end = clock.now
        let errors = sample.enumerated().filter { i, file in
            p.reviews.status(for: file) != [.keep, .again, .removeLater][i % 3]
        }.count
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("n=\(count) ready=\(usable-start) scrollMedian=\(delays.sorted()[2]) scrollMax=\(delays.max()!) review=\(end-review) total=\(end-start) opened=\(opened) errors=\(errors) maxRSS=\(usage.ru_maxrss)")
        precondition(errors == 0)
        await p.shutdown()
    }
}
