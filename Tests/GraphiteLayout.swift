// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
@testable import PlayerCore

@main @MainActor enum GraphiteLayout {
    struct Failure: Error { let message: String }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                for (width, height) in [(900, 560), (440, 262), (690, 395), (1280, 720)] {
                    try await test(size: CGSize(width: width, height: height))
                }
                print("PASS GraphiteLayout")
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { exit(7) }
        NSApp.run()
    }

    static func test(size: CGSize) async throws {
        let model = GraphiteModel()
        let root = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
        let bounds = NSRect(origin: .zero, size: size)
        let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.alphaValue = 0
        var commands = [HomeAction]()
        let host = NSHostingView(rootView: GraphiteHome(model: model, targeted: false) { commands.append($0) })
        host.sizingOptions = []
        panel.contentView = host
        host.frame = bounds
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(210))
            host.layoutSubtreeIfNeeded()
        }

        func click(_ x: CGFloat, _ top: CGFloat, expect: HomeAction? = nil) async throws {
            commands.removeAll()
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: size.height - top),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure(message: "event") }
                if type == .leftMouseUp { NSApp.postEvent(event, atStart: true) }
                else { panel.sendEvent(event) }
            }
            try await settle()
            guard commands == (expect.map { [$0] } ?? []) else {
                throw Failure(message: "click at \(size) \(x),\(top) expected \(String(describing: expect)), got \(commands)")
            }
        }

        @discardableResult func snapshot(_ name: String) throws -> Data {
            guard host.bounds == bounds, let rep = host.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw Failure(message: "hosting bounds")
            }
            host.cacheDisplay(in: bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure(message: "render") }
            try data.write(to: root.appending(path: "\(Int(size.width))-\(name).png"))
            return data
        }

        model.previewsHidden = false
        try await settle()
        for (i, action) in [HomeAction.files, .folder, .openProject, .newProject].enumerated() {
            try await click((CGFloat(i) + 0.5) * size.width / 4, size.height - (size.width == 440 ? 22 : 32), expect: action)
        }
        try await click(size.width * 0.63, size.height * 0.35, expect: .files)
        if size.width == 900 {
            try await click(188, 37, expect: .settings)
        }

        let image = NSImage(size: NSSize(width: 160, height: 90))
        image.lockFocus()
        NSColor.systemPurple.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        image.unlockFocus()
        let entries = ["First project — long name", "Next project", "Third"].map {
            HomeItem(url: root.appending(path: $0), title: $0, detail: "Today", image: image)
        }
        let review = HomeItem(url: root, title: "Coastal Drive", detail: "36 of 80 videos reviewed", progress: 0.45, image: image)
        for fresh in [true, false] {
            if !fresh {
                model.recent = entries
                model.review = review
                if size.width == 440 { model.resumeTitle = "Movie.mp4" }
            }
            let actions: [HomeAction] = [.files, .duplicates, fresh ? .startReview : .resumeReview,
                                         .quickEdit, fresh ? .newProject : .project(entries[0].url)]
            for (index, section) in HomeSection.allCases.enumerated() {
                if size.width == 900 {
                    try await click(90, 102 + CGFloat(index) * 57)
                } else {
                    model.section = section
                    try await settle()
                }
                guard model.section == section, model.primaryAction == actions[index] else {
                    throw Failure(message: "primary \(section) \(model.primaryAction)")
                }
                try snapshot("\(section.rawValue)-\(fresh ? "empty" : "filled")")
                try await Task.sleep(for: .milliseconds(100))
                if size.width == 900 && fresh {
                    switch section {
                    case .cleanUp:
                        try await click(490, 373, expect: .duplicates)
                        try await click(633, 373, expect: .health)
                        try await click(562, 409, expect: .library)
                    case .review: try await click(484, 387, expect: .startReview)
                    case .quickEdit: try await click(555, 387, expect: .quickEdit)
                    case .studio: try await click(540, 150, expect: .newProject)
                    case .watch: break
                    }
                }
                if size.width == 900 && !fresh {
                    switch section {
                    case .review: try await click(765, 322, expect: .resumeReview)
                    case .studio:
                        try await click(540, 150, expect: .project(entries[0].url))
                        try await click(330, 395, expect: .project(entries[1].url))
                    default: break
                    }
                }
            }
        }
        if size.width == 440 { try await click(186, 15, expect: .back) }
        if size.width == 900 {
            try await click(838, 33)
            guard model.previewsHidden else { throw Failure(message: "eye") }
        } else {
            model.previewsHidden = true
            try await settle()
        }
        let hidden = try snapshot("private")
        model.recent = []
        model.review = nil
        try await settle()
        let empty = try snapshot("private-empty")
        guard hidden == empty && model.primaryAction == .newProject else {
            throw Failure(message: "privacy \(size)")
        }
        if size.width == 900 {
            model.busy = true
            try await settle()
            try snapshot("busy")
            try await click(120, 526)
            try await click(450, 310, expect: .cancelOpen)
        }
        print("PASS \(size) local actions, empty and populated layouts, hidden history")
    }
}
