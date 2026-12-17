// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import AVFoundation

@main @MainActor enum FileActions {
    static func wait(_ title: String, _ test: () -> Bool) async throws {
        for _ in 0..<600 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NSError(domain: title, code: 1)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([PlayerPreferences.startPaused: true,
            "sidebarRecursive": false, "resumeFolder": false], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let request = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try fm.createDirectory(at: request, withIntermediateDirectories: false)
        let root = request.standardizedFileURL
        let destination = root.appendingPathComponent("Moved", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        let a = root.appendingPathComponent("A.mp4")
        let b = root.appendingPathComponent("B.mp4")
        let sub = root.appendingPathComponent("A.en.srt")
        let renamed = root.appendingPathComponent("Utsikt åäö.mp4")
        let moved = destination.appendingPathComponent(a.lastPathComponent)
        let p = Playback()
        func exists(_ file: URL) -> Bool { fm.fileExists(atPath: file.path) }
        func expectError() {
            precondition(p.openError != nil)
            p.openError = nil
        }
        for file in [a, b] { try fm.copyItem(at: input, to: file) }
        try Data("1\n00:00:00,000 --> 00:00:03,000\nSubtitle\n\n".utf8).write(to: sub, options: .withoutOverwriting)
        p.player.isMuted = true
        p.open([a])
        try await wait("initial") { p.fileActionTarget?.url == a && p.phase == .ready && p.visibleFiles == [a, b] }
        p.displayReady = false
        precondition(!p.canTrash && !p.canArchive && p.fileActionTarget == nil)
        p.displayReady = true
        p.archiveCurrent()
        precondition(!exists(a) && p.activeFile == b && !p.canTrash && !p.canArchive)
        p.archiveCurrent()
        precondition(exists(b))
        p.undoTrash()
        try await wait("undo fast archive") { p.fileActionTarget?.url == a && p.phase == .ready }
        precondition(exists(a) && exists(b) && !p.canUndoTrash)
        print("PASS file actions wait for a visible frame and ignore repeated archive during loading")
        let first = p.fileActionTarget!
        p.select(b)
        p.performFileAction(.rename("Old"), on: first)
        expectError()
        precondition(exists(a) && exists(b) && !p.canUndoTrash)
        p.select(a)
        try await wait("ready") { p.phase == .ready && p.fileActionTarget?.url == a }
        for name in [" ", ".hidden", "../escape", "a:b", "B.mp4", "A\u{0}B"] {
            p.performFileAction(.rename(name), on: first)
            expectError()
            precondition(exists(a) && exists(b) && !p.canUndoTrash)
        }
        p.performFileAction(.move(root), on: first)
        expectError()
        let dangling = root.appendingPathComponent("dangling.mp4")
        try fm.createSymbolicLink(at: dangling, withDestinationURL: moved)
        p.performFileAction(.rename("dangling"), on: first)
        expectError()
        let link = try fm.destinationOfSymbolicLink(atPath: dangling.path)
        precondition(link == moved.path)
        print("PASS stale selection, invalid names, name conflict, same folder and dangling link")
        p.startReview()
        try await wait("review") { p.fileActionTarget?.url == a && p.canRate }
        precondition(p.reviews.setStatus(.keep, for: a))
        let playerItem = p.player.currentItem
        p.performFileAction(.rename("Utsikt åäö.mp4"), on: p.fileActionTarget!)
        precondition(p.openError == nil && p.activeFile == renamed && exists(renamed) && !exists(a) && exists(sub))
        precondition(p.canRate && p.reviews.status(for: renamed) == .keep && p.player.currentItem === playerItem)
        p.undoTrash()
        precondition(p.activeFile == a && !exists(renamed) && p.player.currentItem === playerItem)
        precondition(p.reviews.status(for: a) == .keep && !p.canUndoTrash)
        print("PASS rename, sidecar unchanged, same paused playback item and Review rating after Undo")
        p.endReview()
        p.performFileAction(.move(destination), on: p.fileActionTarget!)
        precondition(exists(moved) && !exists(a) && exists(sub) && p.activeFile == b && p.canUndoTrash)
        try Data([42]).write(to: a, options: .withoutOverwriting)
        p.undoTrash()
        expectError()
        let collision = try Data(contentsOf: a)
        precondition(p.canUndoTrash && collision == Data([42]) && exists(moved))
        try fm.moveItem(at: a, to: root.appendingPathComponent("blocked.tmp"))
        p.undoTrash()
        try await wait("restore") { p.activeFile == a && p.phase == .ready && p.visibleFiles == [a, b] }
        precondition(!p.canUndoTrash && !exists(moved) && exists(a))
        let c = root.appendingPathComponent("C.mp4")
        try fm.copyItem(at: input, to: c)
        try await wait("watcher") { p.visibleFiles.contains(c) }
        print("PASS move, automatic advance, undo collision and safe retry, folder watcher")
        p.open([a,b], expandSingle: false)
        try await wait("explicit") { p.queueID != first.session && p.fileActionTarget?.url == a && p.phase == .ready }
        p.performFileAction(.rename("Utsikt åäö"), on: first)
        expectError()
        p.performFileAction(.rename("Utsikt åäö"), on: p.fileActionTarget!)
        precondition(p.activeFile == renamed && p.visibleFiles == [renamed, b])
        p.select(b)
        p.undoTrash()
        precondition(p.activeFile == b && p.visibleFiles == [a,b])
        precondition(p.fileActionTarget == nil)
        try await wait("new selection ready") { p.fileActionTarget?.url == b }
        let before = p.fileActionTarget!
        try fm.moveItem(at: b, to: destination.appendingPathComponent("B.mp4"))
        try Data([7]).write(to: b, options: .withoutOverwriting)
        p.performFileAction(.move(destination), on: before)
        expectError()
        precondition(p.fileActionTarget == nil && exists(b))
        print("PASS stale session and replaced video rejected, explicit queue and undo after changing selection")
        await p.shutdown()
    }
}
