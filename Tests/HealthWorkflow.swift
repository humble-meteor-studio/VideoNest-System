// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AVFoundation

@main @MainActor enum HealthWorkflowChecks {
    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<1500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown)
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        PlayerPreferences.registerDefaults()
        UserDefaults.standard.setVolatileDomain([
            "sidebarRecursive": false, "sidebarShowArchive": false, "sidebarAutoplay": false,
            "resumeFolder": false, PlayerPreferences.archiveFolder: "Done"
        ], forName: UserDefaults.argumentDomain)
        let fm = FileManager.default
        let scratch = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"]!,
                          isDirectory: true).standardizedFileURL
        let media = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let clips = scratch.appendingPathComponent("Clips", isDirectory: true)
        let output = scratch.appendingPathComponent("Copies", isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        func copy(_ name: String, _ path: String) throws -> URL {
            let url = clips.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: media.appendingPathComponent(name + ".mp4"), to: url)
            return url
        }
        let good = try copy("320x180", "normal.mp4")
        let a = try copy("interrupted", "A/sample.mp4")
        let b = try copy("switches", "B/sample.mp4")
        _ = try copy("switches", ".hidden.mp4")
        _ = try copy("switches", "Done/hidden.mp4")
        try fm.createSymbolicLink(at: clips.appendingPathComponent("link.mp4"), withDestinationURL: b)
        let playback = Playback()
        playback.player.isMuted = true
        let scan = playback.health
        scan.checkFolder(clips, recursive: false)
        try await wait { !scan.running }
        precondition(scan.files == [good] && scan.result(good)?.status == .healthy)
        scan.checkCurrent(a)
        try await wait { !scan.running }
        precondition(scan.files == [a, good] && scan.result(good)?.status == .healthy)
        scan.checkFolder(clips, recursive: true)
        try await wait { !scan.running }
        precondition(Set(scan.files) == [a, b, good])
        precondition(scan.result(a)?.status == .partiallyRecoverable && scan.result(a)?.damage.isEmpty == false)
        precondition(scan.result(b)?.status == .recoverable)
        precondition(scan.files.filter { HealthFilter.issues.matches(scan.result($0)) }.count == 2)
        precondition(scan.files.filter { HealthFilter.repairable.matches(scan.result($0)) }.count == 2)
        let view = NSHostingView(rootView: HealthView(playback: playback))
        let size = view.fittingSize
        precondition(size.width >= 620 && size.width <= 860 && size.height <= 720)
        playback.open([a], expandSingle: false)
        try await wait { PlayerTransport(playback: playback).canSeek }
        precondition(PlayerTransport(playback: playback).damage == scan.result(a)?.damage)
        let sentinel = output.appendingPathComponent("sample (Repaired).mp4")
        let bytes = Data("Do not overwrite".utf8)
        try bytes.write(to: sentinel, options: .withoutOverwriting)
        scan.repair([a, b], to: output)
        scan.cancel()
        try await wait { !scan.running }
        precondition(scan.saved.isEmpty)
        scan.repair([a, b, good], to: output)
        try await wait { !scan.running }
        precondition(scan.failures.isEmpty && scan.saved.count == 2, scan.message)
        let names = Set(scan.saved.values.map(\.lastPathComponent))
        precondition(names == ["sample (Repaired) 2.mp4", "sample (Repaired) 3.mp4"])
        let contents = try Data(contentsOf: sentinel)
        precondition(contents == bytes)
        precondition(fm.contentsEqual(atPath: a.path, andPath: media.appendingPathComponent("interrupted.mp4").path))
        precondition(fm.contentsEqual(atPath: b.path, andPath: media.appendingPathComponent("switches.mp4").path))
        try bytes.write(to: b, options: .atomic)
        scan.repair([a, b], to: output)
        try await wait { !scan.running }
        precondition(scan.saved[a] != nil && scan.saved[b] == nil && scan.failures[b] != nil)
        try await wait { scan.result(b) == nil }
        let disk = try fm.contentsOfDirectory(atPath: output.path)
        precondition(disk.count == 4 && !disk.contains { $0.hasPrefix(".") })
        scan.check([good, good, a])
        try await wait { !scan.running }
        precondition(scan.files == [good, a])
        scan.clear()
        precondition(scan.files.isEmpty && scan.findings.isEmpty)
        await playback.shutdown()
        print("PASS Health workflow, sheet \(size), timeline, filters, cancellation, batch export and source changes.")
    }
}
