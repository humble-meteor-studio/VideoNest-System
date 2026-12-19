// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

@main @MainActor enum CropInteractionChecks {
    final class Model: ObservableObject {
        @Published var crop = EditCropGeometry.unit
    }

    struct Preview: View {
        @ObservedObject var model: Model
        let image: CGImage
        let geometry: EditCropGeometry
        var body: some View { EditCropCanvas(image: image, geometry: geometry, crop: $model.crop) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await exercise(); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 55) { exit(7) }
        NSApp.run()
    }

    static func exercise() async throws {
        precondition(ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] != nil)
        let source = try await EditTimeline.source(URL(fileURLWithPath: "source.mp4"))
        let portrait = try await EditTimeline.source(URL(fileURLWithPath: "portrait.mov"))
        let full = EditCropGeometry.unit
        let landscape = CGSize(width: 320, height: 180)
        for clip in [source, portrait] {
            let item = EditCropSource(clip: clip, assetURL: clip.url, time: 0.6)
            guard let picture = await item.picture() else { print("FAIL source preview"); exit(1) }
            let size = picture.size
            precondition(size == (clip == source ? landscape : CGSize(width: 180, height: 320)))
            precondition(picture.image.width == Int(size.width) && picture.image.height == Int(size.height))
            for preset in EditCropGeometry.Preset.allCases {
                let math = EditCropGeometry(size: size, preset: preset)
                let box = math.fit(full)!
                for handle in EditCropGeometry.Handle.allCases {
                    for dx in [-1.0, -0.2, 0.04, 0.6, 1.5] {
                        let moved = math.drag(handle, original: box, delta: .init(width: dx, height: -dx))
                        precondition(full.contains(moved))
                        precondition(moved.width * size.width >= 15.999 && moved.height * size.height >= 15.999)
                        if let ratio = preset.ratio {
                            let actual = moved.width * size.width / (moved.height * size.height)
                            precondition(abs(actual - ratio) < 0.00001)
                        }
                    }
                }
            }
            print("PASS all crop presets, corners and clamp in", size)
            if clip == source { try await dragTest(picture) }
            let math = EditCropGeometry(size: size, preset: .square)
            var settings = ClipExport.Settings()
            settings.crop = clip == source ? .init(x: 0.5, y: 0, width: 0.5, height: 1) : math.fit(full)!
            let plan = try await ClipExport.prepare([clip], settings: settings)
            precondition(!plan.isPassthrough)
            let url = URL(fileURLWithPath: clip == source ? "blue.mp4" : "square.mov")
            try await ClipExport.save(plan, to: url, allowReencoding: true) { _ in }
        }
    }

    static func dragTest(_ picture: EditCropSource.Picture) async throws {
        let model = Model()
        let math = EditCropGeometry(size: picture.size, preset: .free)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: Preview(model: model, image: picture.image, geometry: math))
        host.sizingOptions = []
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        window.center()
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        func drag(_ start: CGPoint, _ translation: CGSize) async throws {
            for (type, fraction) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 0.5), (.leftMouseUp, 1.0)] {
                let point = CGPoint(x: start.x + translation.width * fraction, y: start.y + translation.height * fraction)
                let event = NSEvent.mouseEvent(with: type, location: host.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(65))
            }
        }
        try await drag(.init(x: 637, y: 377), .init(width: -160, height: -90))
        precondition(abs(model.crop.width - 0.75) < 0.005 && abs(model.crop.height - 0.75) < 0.005)
        try await drag(.init(x: 180, y: 120), .init(width: 80, height: 45))
        precondition(abs(model.crop.minX - 0.125) < 0.005 && abs(model.crop.minY - 0.125) < 0.005)
        print("PASS hosted corner resize and center drag with letterbox margins")
    }
}
