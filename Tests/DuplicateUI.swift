// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVKit

// Invokes only the hidden review's keyboard handler. Never sends events to the desktop.
@main @MainActor enum DuplicateUICheck {
    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<600 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CocoaError(.fileReadUnknown)
    }

    static func main() async throws {
        func passed(_ message: String) {
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain(["startPaused": true, "duplicateAdvance": false],
                                                forName: UserDefaults.argumentDomain)
        let playback = Playback()
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        let first = root.appendingPathComponent("long.mp4")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1060, height: 750),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let player = AVPlayerView()
        player.player = playback.player
        playback.player.isMuted = true
        let host = PlayerView(playback: playback, playerView: player, fullScreenFooter: FullScreenFooter(),
                              chooseFiles: {}, chooseFolder: {}, rotateVideo: { _ in }).install(in: window)
        window.orderBack(nil)
        playback.open([first])
        try await wait { playback.phase == .ready }
        let review = playback.duplicates
        playback.showsDuplicates = true
        try await wait { review.shortcut != nil }
        func settle(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            guard let target = ProcessInfo.processInfo.environment["VN_DUPLICATE_SNAPSHOTS"],
                  let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(to:
                URL(fileURLWithPath: target, isDirectory: true).appendingPathComponent(name + ".png"), options: .withoutOverwriting)
        }
        func key(_ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = [], repeating: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: text,
                                         charactersIgnoringModifiers: text, isARepeat: repeating, keyCode: code)!
            precondition(review.shortcut?(event) == true, "Shortcut \(code) not handled")
        }
        try await settle("setup")
        review.start(scope: playback.duplicateScope, recursive: false, visual: true, reviews: playback.reviews)
        try await wait { review.work == nil }
        precondition(review.groups.count == 2 && review.exactCount == 1)
        try await settle("copies")
        let fm = FileManager.default
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func idle() async throws {
            try await wait { !review.moving && review.work == nil && !playback.fileOperation }
        }
        let representative = review.groups[0].files[0].url
        let surviving = review.groups[0].files[1].url
        let visual = root.appendingPathComponent("short.mp4")
        let realTrash = CommandLine.arguments.last == "--trash"
        let comparison = DuplicateComparisonPlayer()
        var inspected: DuplicateFile?
        var opened: URL?
        var collapsed = false
        let menu = DuplicatePaneActions(playback: playback, player: comparison,
            inspect: { inspected = $0 }, open: { opened = review.selected }, collapse: { collapsed = true })
        func pane(_ i: Int) -> DuplicatePaneActions.Target {
            .init(review.comparison[i], group: review.index, files: review.comparison)
        }
        // Ask the hidden 1060 × 750 AppKit host for its actual SwiftUI menus.
        // Never post mouse events to the desktop or open a tracking menu.
        func contextMenu(x: CGFloat, control: Bool) -> NSMenu {
            let location = NSPoint(x: x, y: 460)
            let event = NSEvent.mouseEvent(with: control ? .leftMouseDown : .rightMouseDown,
                location: location, modifierFlags: control ? .control : [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            var hit = window.contentView?.hitTest(location)
            while let view = hit {
                if let menu = view.menu(for: event) {
                    menu.update()
                    return menu
                }
                hit = view.superview
            }
            preconditionFailure("Missing comparison context menu")
        }
        precondition(review.exact && review.comparison.map(\.url) == [representative, surviving])
        precondition(contextMenu(x: 430, control: false).items.first?.title == "A · " + representative.lastPathComponent)
        precondition(contextMenu(x: 815, control: true).items.first?.title == "B · " + surviving.lastPathComponent)
        func chooseView(_ title: String, x: CGFloat) async throws {
            let menu = contextMenu(x: x, control: false)
            let index = menu.indexOfItem(withTitle: title)
            precondition(index >= 0, "Missing \(title) in \(menu.items.map(\.title))")
            menu.performActionForItem(at: index)
            try await settle(title)
        }
        try await chooseView("Show B Only", x: 815)
        precondition(review.selected == surviving)
        precondition(contextMenu(x: 430, control: false).items.first?.title == "B · " + surviving.lastPathComponent)
        try await chooseView("Show Both", x: 430)
        try await chooseView("Show A Only", x: 430)
        precondition(review.selected == representative)
        precondition(contextMenu(x: 815, control: true).items.first?.title == "A · " + representative.lastPathComponent)
        // The next group shares file A. It must still open in split view.
        passed("PASS exact copies start side by side, with A, both and B available")
        review.show(1)
        try await settle("pane")
        for control in [false, true] {
            let left = contextMenu(x: 430, control: control)
            let right = contextMenu(x: 815, control: control)
            precondition(left.items.first?.title == "A · " + representative.lastPathComponent)
            precondition(right.items.first?.title == "B · " + visual.lastPathComponent)
            precondition(left.item(withTitle: "Move A to Trash")?.isEnabled == false)
            precondition(right.item(withTitle: "Move B to Trash")?.isEnabled == true)
            precondition(right.item(withTitle: "Show B Only") != nil && right.item(withTitle: "Show in Finder") != nil)
        }
        let inactiveMenu = contextMenu(x: 815, control: true)
        precondition(review.selected == representative)
        inactiveMenu.performActionForItem(at: inactiveMenu.indexOfItem(withTitle: "Keep"))
        try await wait { review.choice.keep == [visual] }
        precondition(review.selected == visual && exists(visual))
        review.undo()
        try await settle("paneUndo")
        passed("PASS native secondary and Control-click menus for A and B, protection and Keep on inactive B")
        let a = pane(0), b = pane(1)
        await comparison.load(review.comparison, offsets: review.group!.offsets, selected: a.file.url)
        precondition(comparison.ready && comparison.focus == a.file.url && review.selected == a.file.url)
        precondition(a.letter == "A" && b.letter == "B" && b.file.url == visual)
        precondition(menu.perform(.inspector, on: b) && inspected?.url == visual && review.selected == a.file.url)
        precondition(menu.perform(.listen, on: b) && comparison.audio == visual)
        precondition(menu.perform(.mute, on: b) && comparison.audio == nil)
        precondition(menu.perform(.show, on: b) && comparison.focus == visual && comparison.solo)
        precondition(menu.perform(.both, on: b) && !comparison.solo)
        precondition(!collapsed && menu.perform(.open, on: b) && opened == visual)
        review.select(a.file.url)
        precondition(menu.perform(.keep, on: b) && review.choice.keep == [visual] && collapsed)
        precondition(!menu.perform(.mark, on: b))
        precondition(menu.perform(.undo, on: a) && review.choice.keep.isEmpty)
        precondition(menu.perform(.mark, on: b) && review.choice.remove == [visual] && exists(visual))
        precondition(menu.perform(.undo, on: b) && review.choice.remove.isEmpty)
        precondition(!menu.perform(.mark, on: a)) // also appears in Exact Copies
        precondition(menu.perform(.health, on: b) && review.selected == visual)
        try await wait { !playback.health.running }
        precondition(playback.health.findings[visual] != nil)
        review.show(0)
        precondition(!menu.perform(.keep, on: b) && !menu.perform(.open, on: b))
        comparison.stop()
        passed("PASS pane-specific menu for inactive B, audio, A/B view, info, health, open, keep, mark, undo, protected A and stale group")
        if realTrash {
            // Only the opt-in shell harness creates this private fixture directory.
            let expected = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!)
                .deletingLastPathComponent().appendingPathComponent("clips").standardizedFileURL
            precondition(root.path == expected.path && root.deletingLastPathComponent().lastPathComponent.hasPrefix("vn-duplicate-ui."))
            precondition(Set(review.groups.flatMap(\.files).map(\.url)) ==
                         [first, root.appendingPathComponent("second.mp4"), visual])
            let bytes = try Data(contentsOf: representative)
            key(7, "x", repeating: true)
            key(7, "x", flags: .shift)
            precondition(!review.moving && exists(representative))
            key(7, "x")
            try await idle()
            precondition(!exists(representative) && exists(surviving) && review.index == 1)
            precondition(review.groups[0].files.count == 1 && review.reviewed == 1)
            precondition(review.groups[1].files.contains { $0.url == surviving })
            precondition(review.groups[1].files.allSatisfy(\.unchanged))
            try await settle("advanced")
            let keptA = pane(0), removableB = pane(1)
            review.select(keptA.file.url)
            precondition(!menu.perform(.trash, on: keptA))
            precondition(review.selected == keptA.file.url && menu.perform(.trash, on: removableB))
            try await idle()
            precondition(review.index == 1 && !exists(visual) && review.reviewed == 2)
            precondition(review.comparison.count == 1 && review.plan.isEmpty && exists(surviving))
            try await settle("finished")
            review.remember(true)
            await review.shutdown()
            let reopened = DuplicateReview()
            reopened.resume(reviews: playback.reviews)
            try await wait { reopened.work == nil }
            precondition(reopened.groups.count == 2 && reopened.groups.allSatisfy { $0.files.count == 1 })
            precondition(reopened.reviewed == 2 && reopened.comparison.count == 1 && reopened.plan.isEmpty && !reopened.canUndo)
            review.remember(false)
            await review.shutdown()
            passed("PASS saved single survivors resume without staged actions or stale undo")
            key(7, "x")
            precondition(!review.moving && exists(surviving))
            precondition(!menu.perform(.trash, on: pane(0)))
            precondition(menu.perform(.undo, on: pane(0)))
            try await idle()
            precondition(exists(visual) && review.selected == visual && review.index == 1)
            key(6, "z", flags: .command)
            try await idle()
            let restored = try Data(contentsOf: representative)
            precondition(restored == bytes && review.index == 0 && review.selected == representative)
            precondition(!playback.canUndoTrash && review.groups.flatMap(\.files).allSatisfy(\.unchanged))
            passed("PASS X, held-key suppression, real Trash, advance, exact/visual overlap, last-file lock and two undos")
        }
        let keep = review.selected
        key(40, "k")
        key(48)
        precondition(review.selected != keep)
        review.choose(review.selected!, keep: false)
        precondition(review.plan.isEmpty && exists(surviving))
        key(36)
        precondition(review.plan.count == 1)
        key(6, "z", flags: .command)
        precondition(review.plan.isEmpty)
        key(36)
        key(125)
        precondition(review.index == 1)
        try await settle("visual")
        key(49)
        key(124)
        key(123, flags: .shift)
        key(48)
        key(1, "s")
        precondition(review.choice.state == .skipped && review.plan.count == 1)
        try await settle("skipped")
        key(53)
        try await wait { !playback.showsDuplicates && review.shortcut == nil }
        let url = review.selected!
        playback.openDuplicate(url)
        try await wait { playback.activeFile == url }
        playback.showsDuplicates = true
        try await wait { review.shortcut != nil }
        precondition(review.index == 1 && review.plan.count == 1 && review.selected == url)
        window.setContentSize(NSSize(width: 880, height: 590))
        try await settle("small")
        review.reviewPlan(playback.reviews)
        try await settle("summary")
        precondition(review.page == .confirm)
        key(53)
        precondition(review.page == .groups)
        if realTrash {
            let triple = root.appendingPathComponent("third.mp4")
            try fm.copyItem(at: surviving, to: triple)
            let scope = DuplicateScope(root: root, visible: [], options: FolderOptions())
            review.start(scope: scope, recursive: true, visual: false, reviews: playback.reviews)
            try await idle()
            precondition(review.groups.count == 1 && review.group?.files.count == 3)
            let copies = review.group!.files.map(\.url)
            review.select(copies[2])
            precondition(review.comparison.map(\.url) == [copies[0], copies[2]])
            review.select(copies[0])
            precondition(review.comparison.map(\.url) == [copies[0], copies[2]])
            passed("PASS three exact copies keep A and replace B with the chosen file")
            review.protect(root)
            review.remove(triple, playback: playback)
            precondition(exists(triple) && !review.moving)
            review.protect(nil)
            review.choose(triple, keep: true)
            review.remove(triple, playback: playback)
            precondition(exists(triple) && !review.moving)
            review.choose(triple, keep: true)
            precondition(playback.reviews.setStatus(.keep, for: triple))
            review.remove(triple, playback: playback)
            try await idle()
            precondition(exists(triple) && review.group?.files.count == 3 && !playback.canUndoTrash)
            precondition(playback.reviews.setStatus(.unreviewed, for: triple))
            review.remove(triple, playback: playback)
            review.remove(surviving, playback: playback)
            try await idle()
            precondition(review.comparison.count == 2 && !review.comparison.contains { $0.url == triple })
            precondition(!exists(triple) && exists(surviving) && review.group?.files.count == 2 && review.reviewed == 0)
            review.remove(surviving, playback: playback)
            try await idle()
            precondition(!exists(surviving) && review.group?.files.count == 1 && exists(representative))
            precondition(review.comparison.map(\.url) == [representative])
            passed("PASS removal within triple and protection checks")
            // A new file at the old location must block undo without being overwritten.
            try Data([42]).write(to: surviving, options: .withoutOverwriting)
            key(6, "z", flags: .command)
            try await idle()
            let conflict = try Data(contentsOf: surviving)
            precondition(conflict == Data([42]) && review.group?.files.count == 1 && playback.canUndoTrash)
            try fm.moveItem(at: surviving, to: root.appendingPathComponent("conflict.tmp"))
            playback.openError = nil
            for _ in 0..<2 {
                key(6, "z", flags: .command)
                try await idle()
            }
            precondition(review.group?.files.count == 3 && review.group!.files.allSatisfy(\.unchanged))
            precondition(exists(triple) && exists(surviving) && !playback.canUndoTrash)
            review.select(triple)
            let changedTarget = pane(review.comparison.firstIndex { $0.url == triple }!)
            precondition(changedTarget.file.url == triple)
            try Data([7]).write(to: triple, options: .atomic)
            precondition(!menu.perform(.open, on: changedTarget) && !menu.perform(.trash, on: changedTarget))
            review.remove(triple, playback: playback)
            try await idle()
            precondition(exists(triple) && review.group?.files.count == 3 && !playback.canUndoTrash)
            passed("PASS three copies, simultaneous actions, protected folder, Keep and late rating, undo collision and changed file")

            let folder = root.deletingLastPathComponent().appendingPathComponent("comparison", isDirectory: true)
            let scope3 = DuplicateScope(root: folder, visible: [], options: FolderOptions())
            review.start(scope: scope3, recursive: true, visual: true, reviews: playback.reviews)
            try await idle()
            precondition(review.exactCount == 0 && review.groups.count == 1 && review.group?.files.count == 3)
            let old = review.group!
            let reference = old.files[0].url
            let last = old.files[2].url
            review.select(last)
            let oldB = pane(1)
            review.select(old.files[1].url)
            precondition(!menu.perform(.trash, on: oldB))
            review.select(last)
            precondition(review.selected == last && menu.perform(.trash, on: pane(0)))
            try await idle()
            precondition(review.comparison.count == 2 && review.group?.evidence.isEmpty == true)
            precondition(!exists(reference) && review.group?.files.allSatisfy(\.unchanged) == true)
            precondition(review.group?.offsets[old.files[1].url] == 0)
            key(6, "z", flags: .command)
            try await idle()
            precondition(exists(reference) && review.selected == reference && review.partner == last)
            precondition(review.group?.offsets == old.offsets && review.group?.files.allSatisfy(\.unchanged) == true)
            try fm.moveItem(at: old.files[1].url, to: folder.appendingPathComponent("moved.tmp"))
            review.remove(reference, playback: playback)
            try await idle()
            precondition(exists(reference) && review.selected == reference && review.groups.count == 1)
            precondition(!playback.canUndoTrash && review.notice != nil)
            passed("PASS removing A from a visual triple, clock rebasing, undo pair selection and missing keeper")
        }
        key(53)
        try await wait { !playback.showsDuplicates }
        window.orderOut(nil)
        await playback.shutdown()
        try Data("OK".utf8).write(to: root.appendingPathComponent("completed"), options: .withoutOverwriting)
        passed("PASS hidden review UI, exact and visual groups, keyboard decisions, undo, reopening, size change and cleanup preview")
    }
}
