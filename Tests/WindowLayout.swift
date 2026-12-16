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
        player.controlsStyle = .floating
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        let minimum = NSSize(width: 440, height: 300)
        window.alphaValue = 0
        let footer = FullScreenFooter()
        let view = PlayerView(playback: playback, playerView: player, fullScreenFooter: footer,
                              chooseFiles: {}, rotateVideo: { _ in })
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
                guard window.frame == before, before.size == size, window.minSize == minimum,
                      content.frame == window.contentView?.bounds else {
                    print("FAIL", file.lastPathComponent, "expected", size, "at", before.origin,
                          "got", window.frame, "minimum", window.minSize, "content", content.frame)
                    exit(1)
                }
            }
            print("PASS error and recovery preserve window frame", before, "minimum", window.minSize)
        }
        await playback.shutdown()
    }
}
