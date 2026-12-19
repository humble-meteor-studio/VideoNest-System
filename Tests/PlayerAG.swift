// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import CryptoKit
import Metal
import SwiftUI
@testable import PlayerCore

@main @MainActor enum PlayerAG {
    struct Issue: Error { let message: String }
    static let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let root = URL.currentDirectory().standardizedFileURL
    static let wide = CGSize(width: 1280, height: 800)
    static let compact = CGSize(width: 860, height: 620)

    static func check(_ pass: Bool, _ why: String) throws {
        if !pass { throw Issue(message: why) }
    }
    static func wait(_ why: String, _ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !done() {
            try check(ContinuousClock.now < deadline, why)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // Render only our views, without reading the desktop or activating a window.
    static func image<V: View>(_ name: String, _ view: V, _ size: CGSize? = nil, light: Bool = false, checkVisible: () throws -> Void = {}) async throws {
        let appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        NSApp.appearance = appearance
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, light ? .light : .dark))
        host.appearance = appearance
        let panel = NSPanel(contentRect: NSRect(origin: NSPoint(x: -30000, y: -30000), size: size ?? host.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.appearance = appearance
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil); panel.contentView = nil }
        try await Task.sleep(for: .milliseconds(620))
        panel.setContentSize(size ?? host.fittingSize)
        host.layoutSubtreeIfNeeded()
        if name.hasPrefix("AG13-Settings") {
            func inspect(_ v: NSView) {
                if let tabs = v as? NSTabView {
                    print("Native tabs", tabs.numberOfTabViewItems, tabs.tabViewItems.map { $0.label ?? "" })
                }
                if let segments = v as? NSSegmentedControl {
                    print("Segments", (0..<segments.segmentCount).map { segments.label(forSegment: $0) ?? "" })
                }
                for child in v.subviews { inspect(child) }
            }
            inspect(host)
        }
        try checkVisible()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Issue(message: name) }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw Issue(message: name) }
        try png.write(to: output.appending(path: name + ".png"), options: .withoutOverwriting)
        print("Rendered", name, host.bounds.size)
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true, "reviewAdvance": false],
                                                forName: UserDefaults.argumentDomain)
        let playback = Playback()
        playback.player.isMuted = true
        do {
            try await run(playback)
            await playback.shutdown()
        } catch {
            print("FAIL", error)
            await playback.shutdown()
            exit(1)
        }
    }

    static func run(_ p: Playback) async throws {
        let folder = root.appending(path: "clips", directoryHint: .isDirectory)
        let sample = folder.appending(path: "Sample.mp4")
        p.open([sample], expandSingle: false)
        try await wait("transport") { PlayerTransport(playback: p).canSeek }
        let transport = PlayerTransport(playback: p)
        let footer = FullScreenFooter()
        transport.seek(to: 2)
        try await wait("seek") { abs(transport.currentTime - 2) < 0.1 }
        let surface = AVPlayerView()
        for full in [false, true] {
            footer.setFullScreen(full)
            let controls = PlayerControls(transport: transport, playerView: surface, footer: footer, sidebarWidth: 0,
                                         subtitles: "Subtitle sample", placement: .constant(nil))
            try await image(full ? "AG09-Full" : "AG09-Window", controls.background(Color.black), full ? wide : compact) {
                try check(footer.isFullScreen == full && !footer.transportFrame.isEmpty && p.isPaused, "player controls")
            }
        }
        try await camera()
        print("PASS AG09 windowed and full-screen footer states, seeking, 360° panorama and projection integrity")
        p.presentHome()
        p.openFromHome(folder, action: .review)
        try await wait("review") { p.canRate && !p.openingFromHome && p.visibleFiles.count == 2 }
        let files = p.visibleFiles
        for (i, url) in files.enumerated() {
            guard let id = p.reviews.cachedID(for: url),
                  p.visualRate(i == 0 ? .keep : .removeLater, file: url, expectedID: id) else {
                throw Issue(message: "rating")
            }
        }
        try await image("AG10-Review", VisualReviewView(playback: p, close: {}, openVideo: { _, _ in }, cleanup: {}), compact)
        p.setReviewFilter(.keep)
        try await wait("filtered keep") { p.visibleFiles == [files[0]] }
        try await image("AG10-Filter", ThumbnailList(playback: p, onInteraction: { _ in }, loadsImages: true,
                                                     focusRequest: 0).background(Color.black), CGSize(width: 252, height: 800))
        p.setReviewFilter(nil)
        try await wait("all ratings") { p.visibleFiles.count == 2 }
        print("PASS AG10 Keep and Remove Later, Keep filter, restore")
        try await image("AG11-Cleanup", ReviewCleanupView(playback: p, close: {}), compact)
        try await image("AG11-Archive", ArchiveLibraryView(open: { _ in }), compact)
        try await image("AG11-Health", HealthView(playback: p), compact)
        #if !BASELINE
        let summary = RepairSummary(source: sample, stamp: CacheStamp(sample)!, duration: 6, originalFrames: 150,
                                    recoveredFrames: 140, headerRepaired: false, resolutionChanges: false,
                                    hasAudio: true, audioTimingRepaired: false, audioPlans: [:],
                                    videoGaps: [], audioGaps: [], damage: [])
        try await image("AG11-Repair", RepairDetails(summary: summary).padding())
        #endif
        try await image("AG11-Scan", DuplicateView(playback: p), compact)
        p.duplicates.start(scope: p.duplicateScope, recursive: false, visual: false, reviews: p.reviews)
        try await wait("exact scan") { p.duplicates.work == nil }
        try check(p.duplicates.exactCount == 1, "one duplicate pair")
        try await image("AG11-Compare", DuplicateView(playback: p), wide)
        print("PASS AG11 duplicate scan and review, cleanup, health and archive views without moving files")
        for light in [false, true] {
            let suffix = light ? "-Light" : "-Dark"
            try await image("AG13-Settings" + suffix, PlayerSettings(playback: p), light: light)
            try await image("AG13-Filter" + suffix, SmartFilterView(initial: p.currentFilter, apply: { _ in }), light: light)
            #if !BASELINE
            guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let icon = Bundle.main.image(forResource: "AppIcon") else { throw Issue(message: "About bundle") }
            NSApp.applicationIconImage = icon
            print("About build", build)
            try await image("AG13-About" + suffix, VideoNestAboutView(), light: light)
            #endif
        }
        print("PASS AG13 settings and custom panels in both appearances")
    }

    static func camera() async throws {
        let gpu = try Renderer(shader: root.appending(path: "Sphere.metal"))
        let player = Player(gpu: gpu)
        player.muted = true
        defer { player.closeIntegrated() }
        let takes = try await TakeScan.scan(root.appending(path: "camera", directoryHint: .isDirectory))
        try check(takes.count == 1 && takes[0].playable, "360 pair")
        player.openIntegrated(takes[0])
        try await wait("360 decode") { player.image != nil }
        player.setMode(.panorama)
        let scene = IntegratedCameraView(player: player, controlsVisible: true)
        let before = try pixels(gpu, player)
        try await image("AG09-Panorama", scene.viewOverlay.padding().background(Color.black))
        try check(player.mode == .panorama, "camera mode")
        let after = try pixels(gpu, player)
        try check(before == after, "360 pixels changed")
        print("360 pixels", SHA256.hash(data: before))
    }

    static func pixels(_ gpu: Renderer, _ player: Player) throws -> Data {
        let w = 448, h = 280
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let texture = gpu.device.makeTexture(descriptor: desc), let frame = player.image else {
            throw Issue(message: "360 texture")
        }
        let command = try gpu.encode(frame, direction: player.direction, target: texture, mode: player.mode)
        command.commit()
        command.waitUntilCompleted()
        try check(command.status == .completed, "360 draw")
        var data = Data(count: w*h*4)
        data.withUnsafeMutableBytes { bytes in
            texture.getBytes(bytes.baseAddress!, bytesPerRow: w*4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        return data
    }
}
