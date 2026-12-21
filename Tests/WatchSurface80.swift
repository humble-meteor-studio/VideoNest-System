// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVKit
import SwiftUI
@testable import PlayerCore

@main @MainActor enum WatchSurface80 {
    struct Failure: Error { let message: String }

    static func check(_ condition: Bool, _ why: String) throws {
        if !condition { throw Failure(message: why) }
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error); exit(1) }
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL.currentDirectory().standardizedFileURL
        guard env["VIDEONEST_REGRESSION_DIR"] == root.appending(path: "profile").path,
              env["HOME"] == env["CFFIXED_USER_HOME"], env["HOME"] == root.appending(path: "home").path
        else { exit(2) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: false, "resumeFolder": false],
                                                forName: UserDefaults.argumentDomain)
        let p = Playback()
        p.player.isMuted = true
        let view = ZoomablePlayerView()
        view.player = p.player
        view.controlsStyle = .none
        view.allowsVideoFrameAnalysis = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        defer { p.close(); window.orderOut(nil) }

        let sample = NSHostingView(rootView: ZStack { Color.black; WatchOpeningIndicator() })
        sample.frame = window.contentView!.bounds
        window.contentView!.addSubview(sample)
        func pixels() throws -> Int {
            sample.layoutSubtreeIfNeeded()
            guard let bitmap = sample.bitmapImageRepForCachingDisplay(in: sample.bounds) else {
                throw Failure(message: "missing indicator surface")
            }
            sample.cacheDisplay(in: sample.bounds, to: bitmap)
            var count = 0
            for y in stride(from: bitmap.pixelsHigh/2 - 60, to: bitmap.pixelsHigh/2 + 60, by: 3) {
                for x in stride(from: bitmap.pixelsWide/2 - 170, to: bitmap.pixelsWide/2 + 170, by: 3) {
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                       color.redComponent > 0.3 { count += 1 }
                }
            }
            return count
        }
        try await Task.sleep(for: .milliseconds(50))
        let early = try pixels()
        try await Task.sleep(for: .milliseconds(300))
        let late = try pixels()
        print("Opening indicator bright samples (early / late)", early, late)
        try check(early == 0 && late > 0, "indicator should appear only after delay")
        sample.removeFromSuperview()

        let footer = FullScreenFooter(mouseButtonDown: { false })
        let host = PlayerView(playback: p, playerView: view, fullScreenFooter: footer,
                              chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        host.layoutSubtreeIfNeeded()
        let files = ["A.mp4", "B.mp4", "C.mp4", "D.mp4"].map { URL.currentDirectory().appending(path: $0) }
        p.open(files, expandSingle: false)
        func settle(_ index: Int) async throws {
            for _ in 0..<300 {
                if p.activeFile == files[index], p.phase == .ready, view.isReadyForDisplay,
                   !p.showingPreviousPicture, !view.watchBridge.visible {
                    try await Task.sleep(for: .milliseconds(130))
                    try check((p.player.currentItem?.asset as? AVURLAsset)?.url == files[index], "wrong player item")
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw Failure(message: "not settled on \(index), phase \(p.phase), view ready \(view.isReadyForDisplay)")
        }
        func covered(_ expected: String, expectBlue: Bool? = nil) throws {
            try check(view.watchBridge.visible && p.showingPreviousPicture, "no cover during \(expected)")
            try check(!p.canTrash && !p.canArchive && !p.canRate, "unsafe action available during cover")
            guard let layer = view.layer?.sublayers?.last, let contents = layer.contents, !layer.bounds.isEmpty,
                  layer.contentsGravity == .resizeAspect, CFGetTypeID(contents as AnyObject) == CGImage.typeID else {
                throw Failure(message: "missing aspect-fit image")
            }
            let image = contents as! CGImage
            try check(max(image.width, image.height) <= 1280, "unbounded image")
            if let expectBlue {
                let bitmap = NSBitmapImageRep(cgImage: image)
                let sample = bitmap.colorAt(x: image.width/2, y: image.height/2)?.usingColorSpace(.deviceRGB)
                guard let sample, (expectBlue ? sample.blueComponent : sample.redComponent) > 0.8,
                      (expectBlue ? sample.redComponent : sample.blueComponent) < 0.2
                else { throw Failure(message: "wrong still for " + expected) }
            }
            print("Covered", expected, image.width, image.height, "prepared", p.engine.openingPicture != nil)
        }
        func preparedNext() async throws -> Bool {
            guard WatchPreparation.canSpendResources else { return false }
            for _ in 0..<50 {
                if p.engine.hasPreparedPicture(for: files[1]) { return true }
                try await Task.sleep(for: .milliseconds(25))
            }
            return false
        }
        try await settle(0)
        let prepared = try await preparedNext()
        p.move(1)
        if prepared { try check(p.engine.openingPicture != nil, "prepared blue frame unused") }
        try covered("next", expectBlue: p.engine.openingPicture != nil)
        try await settle(1)
        p.move(-1)
        try check(p.engine.openingPicture == nil, "expected uncached previous item")
        try covered("previous", expectBlue: true)
        try await settle(0)
        if try await preparedNext() {
            // Operate exclusively on the test script's synthetic movies.
            let blue = try Data(contentsOf: files[1])
            let yellow = try Data(contentsOf: files[2])
            try yellow.write(to: files[1], options: .atomic)
            try check(!p.engine.hasPreparedPicture(for: files[1]), "changed file still accepted as prepared")
            p.move(1)
            try check(p.engine.openingPicture == nil, "stale blue frame used after file replacement")
            try covered("changed source", expectBlue: false)
            try await settle(1)
            p.move(-1)
            try await settle(0)
            try blue.write(to: files[1], options: .atomic)
            print("PASS prepared source invalidated on atomic replacement")
        } else {
            print("SKIP source replacement when no speculative image is available")
        }
        p.move(1); p.move(1); p.move(-1)
        try covered("rapid")
        try await settle(1)
        view.rotate(by: 1)
        p.move(1)
        try check(!view.watchBridge.visible, "rotated view retained stale frame")
        view.resetOrientation()
        try await settle(2)
        p.move(1)
        for _ in 0..<300 {
            if case .failed = p.phase { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(40))
        guard case .failed = p.phase else { throw Failure(message: "expected broken movie") }
        try check(!view.watchBridge.visible && !p.showingPreviousPicture, "image left over on error")
        p.move(-1)
        try await settle(2)
        p.startReview()
        for _ in 0..<100 where p.preparingReviews { try await Task.sleep(for: .milliseconds(10)) }
        try check(p.reviewing, "review did not start")
        p.move(-1)
        try check(!view.watchBridge.visible && !p.showingPreviousPicture, "cover shown during review")
        print("PASS delayed indicator, Watch cover, rapid changes, rotation, failure and Review")
    }
}
