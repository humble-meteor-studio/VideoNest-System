// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit
import SwiftUI

@main @MainActor
enum PlayerInteraction {
    static func check(_ condition: Bool, _ why: String) {
        if !condition { print("FAIL", why); exit(1) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await exercise() } catch { print(error); exit(1) }
            exit(0)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 40) { exit(7) }
        NSApp.run()
    }

    static func exercise() async throws {
        PlayerPreferences.registerDefaults()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let defaults = UserDefaults.standard
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain([PlayerPreferences.startPaused: false, "sidebarPinned": false],
                                   forName: UserDefaults.argumentDomain)
        let playback = Playback()
        playback.player.isMuted = true
        let player = ZoomablePlayerView()
        player.player = playback.player
        player.controlsStyle = .none
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)

        window.alphaValue = 0
        let footer = FullScreenFooter()
        let view = PlayerView(playback: playback, playerView: player, fullScreenFooter: footer,
                              chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in })

        let content = view.install(in: window)
        window.center()
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func settle() async throws {
            // SwiftUI publishes sizing constraints after the phase changes.
            try await Task.sleep(for: .milliseconds(250))
            content.layoutSubtreeIfNeeded()
        }
        try await settle()
        // Exercise the real SwiftUI controls in a transparent window. All
        // coordinates below are relative to the standard 458 x 100 panel.
        enum Target {
            case handle, glass, play, timeline, volume
            var point: CGPoint {
                switch self {
                case .handle: CGPoint(x: 229, y: 8)
                case .glass: CGPoint(x: 149, y: 36)
                case .play: CGPoint(x: 229, y: 36)
                case .timeline: CGPoint(x: 229, y: 73)
                case .volume: CGPoint(x: 113, y: 36)
                }
            }
        }
        func mouse(_ target: Target, dx: CGFloat = 0, dy: CGFloat = 0, clicks: Int = 1) async throws {
            // Mirror the app's input activity monitor in the isolated window.
            footer.show()
            let frame = footer.transportFrame
            let start = CGPoint(x: frame.minX + target.point.x, y: frame.minY + target.point.y)
            let event: @MainActor @Sendable (NSEvent.EventType, CGFloat) -> NSEvent = { type, fraction in
                let top = start.y + dy * fraction
                let point = CGPoint(x: start.x + dx * fraction, y: content.isFlipped ? top : content.bounds.height - top)
                return NSEvent.mouseEvent(with: type, location: content.convert(point, to: nil), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!
            }
            let item = event(.leftMouseDown, 0)
            switch target {
            case .handle, .glass:
                window.sendEvent(item)
                if dx != 0 || dy != 0 {
                    for fraction in [0.1, 0.6, 1.0] {
                        window.sendEvent(event(.leftMouseDragged, fraction))
                        try await Task.sleep(for: .milliseconds(40))
                    }
                }
                window.sendEvent(event(.leftMouseUp, 1))
            case .timeline:
                // AppKit runs a tracking loop on mouse-down. Probe the
                // presented frames from that same loop before mouse-up.
                let output = FrameExport.output()
                let video = playback.player.currentItem
                video?.add(output)
                defer { video?.remove(output) }
                var pictures = [Double]()
                for (i, fraction) in [0.2, 0.5, 1.0, 1.0].enumerated() {
                    let timer = Timer(timeInterval: Double(i + 1) * 0.30, repeats: false) { _ in
                        MainActor.assumeIsolated {
                            if let video {
                                let sample = output.pixelBufferAndDisplayTime(forItemTime: video.currentTime())
                                if sample.pixelBuffer != nil { pictures.append(sample.itemTimeForDisplay.seconds) }
                            } else if let pts = playback.engine.hevc?.pictureTime {
                                pictures.append(pts)
                            }
                            let type: NSEvent.EventType = i < 3 ? .leftMouseDragged : .leftMouseUp
                            NSApp.postEvent(event(type, fraction), atStart: true)
                        }
                    }
                    RunLoop.main.add(timer, forMode: .common)
                }
                window.sendEvent(item)
                try await Task.sleep(for: .milliseconds(1500))
                print("Frames before release", pictures)
                check(pictures.count >= 3 && zip(pictures, pictures.dropFirst()).allSatisfy { $0 < $1 },
                      "Picture did not follow slider while held")
            case .play, .volume:
                NSApp.postEvent(event(.leftMouseUp, 1), atStart: true)
                if target == .volume {
                    for fraction in [1.0, 0.6, 0.2, 0.06] {
                        NSApp.postEvent(event(.leftMouseDragged, fraction), atStart: true)
                    }
                }
                window.sendEvent(item)
            }
            try await settle()
        }
        var retained: CGRect?
        for name in ["native.mp4", "direct.mkv"] {
            playback.open([folder.appendingPathComponent(name)], expandSingle: false)
            for _ in 0..<300 {
                if playback.phase == .ready { break }
                try await Task.sleep(for: .milliseconds(16))
            }
            try await settle()
            if let retained {
                check(footer.transportFrame == retained, "Position across file changes")
                try await mouse(.handle, clicks: 2)
            }
            let panel = PlayerTransport(playback: playback)
            let initial = footer.transportFrame
            check(panel.isPlaying && initial.width == 458, "Initial panel")
            if playback.player.currentItem != nil {
                let center = player.convert(CGPoint(x: player.bounds.midX, y: player.bounds.midY), to: nil)
                check(player.isVideoClick(at: center), "Video double-click target")
                player.rotate(by: 1)
                player.toggleMirror()
                try await settle()
                check(player.isMirrored && player.currentVideoLayer?.affineTransform().isIdentity == false,
                      "Rotation and mirror on video layer")
                player.resetOrientation()
                player.magnification = 2
                try await settle()
                check(player.magnification > 1 && player.pictureOrientation.isIdentity &&
                      footer.transportFrame == initial, "Zoom moved controls or orientation failed to reset")
                player.magnification = 1
                try await settle()
                print("PASS MP4 double-click target, rotation, mirror and zoom with fixed panel")
            }
            try await mouse(.handle, dx: 110, dy: -175)
            let moved = footer.transportFrame
            check(moved == initial.offsetBy(dx: 110, dy: -175), "Handle drag")
            try await mouse(.play)
            check(!panel.isPlaying, "Pause")
            try await mouse(.timeline, dx: 110)
            check(!panel.isPlaying && panel.currentTime > panel.duration * 0.75, "Release")
            let volume = panel.volume
            try await mouse(.volume, dx: -32)
            check(panel.volume != volume && footer.transportFrame == moved, "Volume drag")
            try await mouse(.glass, dx: -84, dy: -50)
            check(footer.transportFrame == moved.offsetBy(dx: -84, dy: -50), "Glass drag")
            try await mouse(.handle, clicks: 2)
            check(footer.transportFrame == initial, "Double-click reset")
            if retained == nil {
                try await mouse(.handle, dx: -60, dy: -100)
                retained = footer.transportFrame
            }
            print("PASS", name, "handle, pause, live pictures, volume, glass and reset")
        }
        await playback.shutdown()
    }
}
