// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVKit
import SwiftUI

@main @MainActor
enum WindowLayout {
    // The rejected track needs only a Matroska header, no compressed samples.
    static func unsupportedMovie() -> Data {
        func field(_ id: [UInt8], _ body: Data) -> Data {
            precondition(body.count < 127)
            return Data(id + [0x80 | UInt8(body.count)]) + body
        }
        let header = field([0x1A, 0x45, 0xDF, 0xA3], field([0x42, 0x82], Data("matroska".utf8)))
        let track = field([0xD7], Data([1])) + field([0x83], Data([1]))
            + field([0x86], Data("V_MPEGH/ISO/HEVC".utf8)) + field([0xE0], Data())
        let tracks = field([0x16, 0x54, 0xAE, 0x6B], field([0xAE], track))
        return header + field([0x18, 0x53, 0x80, 0x67], tracks)
    }

    static func writeSilence(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating: 0, count: Int(buffer.frameLength))
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        PlayerPreferences.registerDefaults()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let bad = folder.appendingPathComponent("unsupported.mkv")
        let good = folder.appendingPathComponent("silence.wav")
        try unsupportedMovie().write(to: bad)
        try writeSilence(to: good)

        let playback = Playback()
        playback.player.isMuted = true
        let player = ZoomablePlayerView()
        player.player = playback.player
        player.controlsStyle = .none
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        let minimum = NSSize(width: 440, height: 300)
        window.alphaValue = 0
        // A click in another app must not hold this test's transport open.
        let footer = FullScreenFooter(mouseButtonDown: { false })
        let view = PlayerView(playback: playback, playerView: player, fullScreenFooter: footer,
                              chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in })
        let initialSize = window.frame.size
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
        for size in [initialSize, minimum] {
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            try await settle()
            let before = window.frame
            for file in [bad, good] {
                playback.open([file], expandSingle: false)
                let expected: Playback.Phase = file == bad
                    ? .failed(SystemRemux.UnsupportedTrack.hevc.localizedDescription) : .ready
                for _ in 0..<300 {
                    if playback.phase == expected { break }
                    try await Task.sleep(for: .milliseconds(16))
                }
                try await settle()
                guard playback.phase == expected else {
                    print("FAIL expected", expected, "got", playback.phase)
                    exit(1)
                }
                if file == bad {
                    footer.updateSidebarPointer(isAtEdge: true, isInsideSidebar: false)
                    try await settle()
                    guard playback.hasSidebar, footer.isSidebarVisible, window.frame == before else {
                        print("FAIL showing the sidebar during an error", window.frame)
                        exit(1)
                    }
                    footer.resetSidebar()
                    try await settle()
                }
                if file == good {
                    for pinned in [false, true] {
                        footer.setPinned(pinned)
                        try await settle()
                        let frame = footer.transportFrame
                        let bounds = content.bounds
                        let sidebar = pinned ? ThumbnailList.floatingWidth : 0
                        let expected = PlayerControls.Layout(size: bounds.size, sidebar: sidebar)
                        for offset in [CGSize(width: -5000, height: -5000), CGSize(width: 5000, height: 5000),
                                       CGSize(width: 37, height: -53)] {
                            let moved = expected.moved(by: offset)
                            let saved = expected.position(after: offset)
                            let restored = PlayerControls.Layout(size: bounds.size, sidebar: sidebar, placement: saved)
                            guard moved.minX >= sidebar + 12, moved.maxX <= bounds.width - 12,
                                  moved.minY >= 8, moved.maxY <= bounds.height - footer.overlayHeight,
                                  abs(moved.minX - restored.frame.minX) < 0.01,
                                  abs(moved.minY - restored.frame.minY) < 0.01 else {
                                print("FAIL moving panel", moved, "in", bounds, "sidebar", sidebar)
                                exit(1)
                            }
                        }
                        guard player.controlsStyle == .none, frame == expected.frame,
                              frame.minX >= sidebar + 12, frame.maxX <= bounds.width - 12,
                              frame.minY >= 0, frame.maxY <= bounds.height - footer.overlayHeight,
                              expected.compact == (pinned && size == minimum) else {
                            print("FAIL transport bounds", frame, "in", bounds, "sidebar", sidebar)
                            exit(1)
                        }
                    }
                    footer.setPinned(false)
                    footer.resetSidebar()
                    try await settle()
                }
                guard window.frame == before, before.size == size, window.minSize == minimum,
                      content.frame == window.contentView?.bounds else {
                    print("FAIL", file.lastPathComponent, "expected", size, "at", before.origin,
                          "got", window.frame, "minimum", window.minSize, "content", content.frame)
                    exit(1)
                }
            }
            print("PASS error and recovery preserve window frame", before, "minimum", window.minSize)
        }
        footer.setVoiceOverEnabled(false)
        footer.setBottomBarPinned(false)
        guard footer.overlayHeight > FullScreenFooter.edgeWidth else {
            print("FAIL hidden bottom bar has no hit area"); exit(1)
        }
        let surface = CGRect(x: 10, y: 30, width: 440, height: 268)
        for flipped in [false, true] {
            func distance(_ x: CGFloat, _ y: CGFloat) -> CGFloat? {
                FullScreenFooter.distanceFromBottom(CGPoint(x: x, y: y), in: surface, flipped: flipped)
            }
            let bottom = flipped ? surface.maxY : surface.minY
            guard distance(surface.midX, bottom) == 0,
                  distance(surface.midX, bottom + (flipped ? -10 : 10)) == 10,
                  distance(surface.midX, bottom + (flipped ? 1 : -1)) == nil,
                  distance(surface.minX - 1, bottom) == nil else {
                print("FAIL incorrect pointer mapping", flipped); exit(1)
            }
        }
        for fullScreen in [false, true] {
            footer.setFullScreen(fullScreen)
            footer.show()
            footer.updateBottomBarPointer(distance: FullScreenFooter.edgeWidth + 1)
            guard !footer.isBottomBarVisible else { print("FAIL ordinary activity revealed bottom bar"); exit(1) }
            footer.updateBottomBarPointer(distance: FullScreenFooter.edgeWidth - 1)
            guard footer.isBottomBarVisible, !footer.isSidebarVisible else { print("FAIL bottom edge"); exit(1) }
            footer.updateBottomBarPointer(distance: footer.overlayHeight - 1)
            guard footer.pointerOverBottomBar else { print("FAIL inside expanded bottom bar"); exit(1) }
            footer.updateBottomBarPointer(distance: footer.overlayHeight + 1)
            try await Task.sleep(for: .milliseconds(500))
            guard footer.isBottomBarVisible else { print("FAIL early bottom bar hide"); exit(1) }
            footer.updateBottomBarPointer(distance: footer.overlayHeight - 1)
            try await Task.sleep(for: .milliseconds(750))
            guard footer.isBottomBarVisible else { print("FAIL return to bottom bar"); exit(1) }
            footer.pointerLeftWindow()
            try await Task.sleep(for: .milliseconds(1200))
            guard !footer.isBottomBarVisible, footer.isVisible else { print("FAIL independent hide"); exit(1) }
        }
        footer.setInteraction(.moving, active: true)
        footer.updateBottomBarPointer(distance: 1)
        guard !footer.isBottomBarVisible else { print("FAIL moving transport revealed bottom bar"); exit(1) }
        footer.setInteraction(.moving, active: false)
        footer.updateBottomBarPointer(distance: 1)
        footer.setInteraction(.tracks, active: true)
        footer.pointerLeftWindow()
        try await Task.sleep(for: .milliseconds(1200))
        guard footer.isBottomBarVisible else { print("FAIL hidden during track selection"); exit(1) }
        footer.setInteraction(.tracks, active: false)
        footer.setBottomBarPinned(true)
        try await Task.sleep(for: .milliseconds(1200))
        guard footer.isBottomBarVisible else { print("FAIL hidden while pinned"); exit(1) }
        footer.setBottomBarPinned(false)
        footer.setVoiceOverEnabled(true)
        try await Task.sleep(for: .milliseconds(1200))
        guard footer.isBottomBarVisible else { print("FAIL hidden during VoiceOver"); exit(1) }
        footer.setVoiceOverEnabled(false)
        footer.setFullScreen(false)
        print("PASS independent bottom edge, hover, one-second delay, return, exit, tracks, pin and VoiceOver")
        footer.setInteraction(.position, active: true)
        footer.setInteraction(.volume, active: true)
        footer.setInteraction(.volume, active: false)
        try await Task.sleep(for: .milliseconds(3300))
        guard footer.isVisible, !footer.isBottomBarVisible else { print("FAIL panel visibility during seek"); exit(1) }
        footer.setInteraction(.position, active: false)
        footer.updateBottomBarPointer(distance: 1)
        for _ in 0..<50 {
            if !footer.isVisible { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !footer.isVisible else { print("FAIL auto-hide after seek"); exit(1) }
        guard footer.isBottomBarVisible else { print("FAIL bottom bar hidden under pointer"); exit(1) }
        footer.show()
        guard footer.isVisible else { print("FAIL reveal after activity"); exit(1) }
        print("PASS shared controls, sidebar clearance, auto-hide and reveal")
        await playback.shutdown()
    }
}
