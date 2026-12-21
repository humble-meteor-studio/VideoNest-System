// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import AVFoundation
import CoreAudio
@testable import PlayerCore

/// Watch → Next on a disposable directory of local video clips with audio.
/// Measure distinct presentation timestamps, not physical scan-out or audible output.
@main @MainActor enum WatchSwitch80 {
    struct Failure: Error { let message: String }

    // Keep comparisons on the same device without logging its name.
    static func route() throws -> String {
        func read<T>(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, _ initial: T,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
            var value = initial
            var address = AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: 0)
            var size = UInt32(MemoryLayout<T>.size)
            let status = withUnsafeMutableBytes(of: &value) { bytes in
                AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
            }
            guard status == noErr else { throw Failure(message: "Cannot determine audio route") }
            return value
        }
        let device = try read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, UInt32(0))
        let type = try read(device, kAudioDevicePropertyTransportType, UInt32(0))
        let rate = try read(device, kAudioDevicePropertyNominalSampleRate, 0.0)
        let latency = try read(device, kAudioDevicePropertyLatency, UInt32(0), scope: kAudioDevicePropertyScopeOutput)
        let buffer = try read(device, kAudioDevicePropertyBufferFrameSize, UInt32(0))
        let code = withUnsafeBytes(of: type.bigEndian) { String(decoding: $0, as: UTF8.self) }
        return "\(code) id=\(device) rate=\(rate) latency=\(latency) buffer=\(buffer)"
    }

    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VIDEONEST_REGRESSION_DIR"] != nil, CommandLine.arguments.count == 2,
              env["CFFIXED_USER_HOME"] == env["HOME"], env["HOME"] != nil else { exit(2) }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        func startPaused(_ flag: Bool) {
            UserDefaults.standard.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: flag, "resumeFolder": false],
                                                    forName: UserDefaults.argumentDomain)
        }
        startPaused(false)
        let p = Playback()
        p.player.isMuted = true
        let player = ZoomablePlayerView()
        player.player = p.player
        player.controlsStyle = .none
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 780),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let footer = FullScreenFooter(mouseButtonDown: { false })
        let host = PlayerView(playback: p, playerView: player, fullScreenFooter: footer,
                              chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        window.orderFrontRegardless()
        defer { p.close(); window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        let initialRoute = try route()
        print("route", initialRoute)
        print("step file returned attached itemready ready playing pixel advances secondPixel(ms) firstPTS(s) cover(ms) prepared")

        func step(_ i: Int, _ direction: Int) async throws {
            let before = p.player.currentItem
            let expected = p.activeFile.flatMap { p.visibleFiles.firstIndex(of: $0) }.map { p.visibleFiles[$0 + direction] }
            let start = CACurrentMediaTime()
            func ms() -> Int { Int((CACurrentMediaTime() - start) * 1000) }
            if i == 0 { p.open([folder]) } else { p.move(direction) }
            let sync = ms()
            #if WATCH80
            let bridge = player.watchBridge.visible ? sync : -1
            let warm = p.engine.openingPicture != nil ? 1 : 0
            #else
            let bridge = -1, warm = 0
            #endif
            var attach = -1, itemready = -1, ready = -1, play = -1, frame = -1, advance = -1, second = -1
            var firstPTS: CMTime?
            let output = FrameExport.output()
            var watched: AVPlayerItem?
            defer { watched?.remove(output) }
            while ms() < 5000 {
                if let item = p.player.currentItem, item !== before {
                    if watched == nil { attach = ms(); watched = item; item.add(output) }
                    if item.status == .readyToPlay && itemready < 0 { itemready = ms() }
                    if p.phase == .ready && ready < 0 { ready = ms() }
                    if p.player.timeControlStatus == .playing && play < 0 { play = ms() }
                    let t = item.currentTime()
                    if t.isNumeric && output.hasNewPixelBuffer(forItemTime: t) {
                        let sample = output.pixelBufferAndDisplayTime(forItemTime: t)
                        if sample.pixelBuffer != nil, sample.itemTimeForDisplay.isNumeric {
                            if let firstPTS {
                                if sample.itemTimeForDisplay > firstPTS && second < 0 { second = ms() }
                            } else {
                                firstPTS = sample.itemTimeForDisplay
                                frame = ms()
                            }
                        }
                    }
                    if t.seconds > 0.015 && advance < 0 { advance = ms() }
                    if advance >= 0 && second >= 0 && ready >= 0 && play >= 0 { break }
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            guard try route() == initialRoute else { throw Failure(message: "Audio route changed") }
            let name = p.activeFile?.lastPathComponent.replacingOccurrences(of: " ", with: "_") ?? "-"
            print(i, name, sync, attach, itemready, ready, play,
                  frame, advance, second, firstPTS?.seconds ?? -1, bridge, warm)
            guard let item = watched, item === p.player.currentItem, let file = p.activeFile,
                  file == (expected ?? p.visibleFiles.first), (item.asset as? AVURLAsset)?.url == file,
                  item.tracks.contains(where: { $0.isEnabled && $0.assetTrack?.mediaType == .audio }),
                  let firstPTS, abs(firstPTS.seconds) < 0.1, second >= 0, play >= 0, advance >= 0, ready >= 0
            else { throw Failure(message: "Incorrect selection, track or frame at step \(i)") }
            try await Task.sleep(for: .milliseconds(450))
        }
        try await step(0, 1)
        let files = p.visibleFiles
        guard files.count >= 4 else { throw Failure(message: "Need four video copies") }
        for i in 1..<files.count { try await step(i, 1) }
        if env["BACK"] != nil {
            for i in 1..<files.count { try await step(-i, -1) }
            func checkSelection(_ index: Int, paused: Bool) async throws {
                for _ in 0..<250 {
                    if p.phase == .ready, p.player.currentItem?.status == .readyToPlay,
                       paused || p.player.currentTime().seconds > 0.05 { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try await Task.sleep(for: .milliseconds(180))
                guard p.phase == .ready, p.activeFile == files[index],
                      (p.player.currentItem?.asset as? AVURLAsset)?.url == files[index],
                      paused ? (p.player.rate == 0 && p.player.currentTime().seconds < 0.01)
                             : (p.player.rate > 0 && p.player.currentTime().seconds > 0.05)
                else { throw Failure(message: "Unexpected playback at index \(index)") }
            }
            p.move(1); p.move(1); p.move(1)
            try await checkSelection(3, paused: false)
            startPaused(true)
            p.move(-1)
            try await checkSelection(2, paused: true)
            startPaused(false)
            p.move(-1)
            p.outputChanged("Simulated interruption")
            try await checkSelection(1, paused: true)
            p.togglePlaying()
            try await checkSelection(1, paused: false)
            print("PASS rapid next, start paused, simulated interruption and restart")
            #if WATCH80
            let displays = VideoDisplays.shared
            displays.attach(window, to: p)
            defer { displays.stopWatchingAudio() }
            displays.audioRouteChanged(to: 0xfffffff1)
            guard p.isPaused else { throw Failure(message: "Unpaused after simulated route change") }
            p.togglePlaying()
            displays.audioRouteChanged(to: 0xfffffff1)
            try await checkSelection(1, paused: false)
            displays.audioRouteChanged(to: nil)
            displays.audioRouteChanged(to: 0xfffffff2)
            guard p.isPaused else { throw Failure(message: "Unwanted resume on reconnect") }
            p.move(1)
            displays.audioRouteChanged(to: 0xfffffff3)
            try await checkSelection(2, paused: true)
            print("PASS device switch, duplicate notification, loss, reconnect, switch during loading")
            #endif
        }
    }
}
