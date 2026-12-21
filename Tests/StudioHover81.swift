// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
@testable import PlayerCore

@main @MainActor enum StudioHover81 {
    final class Panel: NSPanel {
        var pointer = NSPoint(x: 8, y: 8)
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        Task { @MainActor in
            do { try await run(); exit(0) } catch { print(error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now()+12) { exit(7) }
        NSApp.run()
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let artwork = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let model = GraphiteModel()
        model.previewsHidden = false
        model.section = .studio
        model.recent = ["studio", "cabin", "surf4", "road2"].map {
            HomeItem(url: root.appending(path: $0), title: $0, detail: "Sample",
                     image: NSImage(contentsOf: artwork.appending(path: $0 + ".jpg"))!)
        }
        let size = CGSize(width: 684,height: 494)
        let panel = Panel(contentRect: CGRect(origin: .zero,size: size), styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.alphaValue = 0
        panel.acceptsMouseMovedEvents = true
        let host = NSHostingView(rootView: StudioLanding81(model: model, layout: HomeLayout(CGSize(width:900,height:560)), size:size, motionAllowed: true, perform:{ _ in fatalError("Unexpected action") }))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func move(_ x: CGFloat, _ y: CGFloat) {
            panel.pointer = CGPoint(x:x,y:y)
            let event = NSEvent.mouseEvent(with:.mouseMoved,location:panel.pointer,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber, context:nil,eventNumber:1,clickCount:0,pressure:0)!
            panel.sendEvent(event)
        }
        func capture(_ name:String,_ ms:Int) async throws -> Data {
            try await Task.sleep(for:.milliseconds(ms))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:rep)
            let png = rep.representation(using:.png,properties:[:])!
            try png.write(to:root.appending(path:name+".png"))
            return png
        }
        move(7,7)
        let start = try await capture("before",400)
        move(110,100)
        let middle = try await capture("hover",430)
        let end = try await capture("zoom",1100)
        move(7,7)
        let back = try await capture("after",540)
        print("Studio hover", start != middle, middle != end, "restored", back == start)
        guard start != middle && middle != end && back == start else { exit(1) }
        print("PASS StudioHover81")
    }
}
