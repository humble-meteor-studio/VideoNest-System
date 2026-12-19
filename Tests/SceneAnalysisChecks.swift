// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@MainActor @main enum SceneAnalysisChecks {
    struct Failure: Error { let why: String }
    static func check(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(why: why) }
    }
    static func wait(_ why: String, _ predicate: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(5)
        while !predicate() {
            if ContinuousClock.now > until { throw Failure(why: why) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    static func log(_ label: String, _ metric: SceneAnalysis.Measurement, _ start: Double) {
        print(label, "elapsed_s", metric.uptime-start, "peak", metric.peakBytes,
              "free", metric.freeBytes ?? -1, "cache", metric.cacheBytes,
              "internal", String(describing: metric.internalVolume))
    }
    static func main() async {
        do { try await run(); print("PASS all") }
        catch { print("FAIL", error); exit(1) }
    }
    static func run() async throws {
        let file = URL(fileURLWithPath: "source.mov")
        let fs = FileManager.default
        let first = await SceneAnalysis.Measurement.read(file)
        log("before", first, first.uptime)
        var sampled = false
        let result = try await SceneAnalysis.run(file) { progress in
            if !sampled, progress >= 0.5 {
                log("during", await SceneAnalysis.Measurement.read(file), first.uptime)
                sampled = true
            }
        }
        let end = await SceneAnalysis.Measurement.read(file)
        log("cold", end, first.uptime)
        let again = try await SceneAnalysis.run(file) { _ in }
        log("warm", await SceneAnalysis.Measurement.read(file), end.uptime)
        let hits = result.analysis.suggestions
        for hit in hits { print(hit.kind.rawValue, hit.start, hit.end) }
        try check(sampled && end.cacheBytes > 0 && !result.reused && again.reused &&
                  again.analysis.suggestions.map(\.id) == hits.map(\.id), "cache")
        for kind in [SceneAnalysis.Kind.black, .quiet, .scene, .freeze, .lead, .tail] {
            try check(hits.contains { $0.kind == kind && !$0.reason.isEmpty }, kind.rawValue)
        }
        try check(hits.contains { $0.kind == .freeze && abs($0.start-1) < 0.21 && abs($0.end-3) < 0.21 },
                  "freeze boundaries")
        let other = URL(fileURLWithPath: "other.mov")
        let moved = URL(fileURLWithPath: "moved.mov")
        try fs.copyItem(at: file, to: other)
        let queue = SceneAnalysisSession()
        try check(!queue.running && queue.reports.isEmpty, "unexpected startup")
        queue.start([other, file])
        queue.pause(true)
        queue.prioritize(file)
        try await Task.sleep(for: .milliseconds(100))
        try check(queue.running && queue.current == file && queue.fraction == 0 && queue.reports.isEmpty, "pause")
        queue.pause(false)
        try await wait("resume") { !queue.running }
        try check(queue.reused == 1 && queue.reports.count == 2, "resume or priority")
        queue.start([file])
        queue.pause(true)
        try await Task.sleep(for: .milliseconds(20))
        queue.cancel()
        try await wait("cancel") { !queue.running }
        try check(queue.cancelled && queue.reports.isEmpty, "cancelled results")
        print("PASS request, pause, priority, resume and cancel")
        try fs.removeItem(at: other)
        try fs.copyItem(at: file, to: other)
        let updated = try await SceneAnalysis.run(other) { _ in }
        try check(!updated.reused, "stale after replacement")
        try fs.copyItem(at: file, to: moved)
        let added = URL(fileURLWithPath: "added.mov")
        var changed = false
        do {
            _ = try await SceneAnalysis.run(moved) { progress in
                if !changed && progress > 0.2 {
                    changed = true
                    try fs.copyItem(at: file, to: added)
                    try fs.removeItem(at: other)
                    try fs.moveItem(at: moved, to: other)
                }
            }
            throw Failure(why: "rename not detected")
        } catch NLEImport.Failure.changed {}
        try check(changed && !updated.analysis.current && result.analysis.current, "stale after rename or deletion")
        print("PASS add, rename and delete during scan, stale result rejected")
        let files = ["small", "left", "right", "exact", "incomplete"].map { URL(fileURLWithPath: $0 + ".mov") }
        queue.start(files)
        try await wait("variant batch") { !queue.running }
        guard let small = queue.reports[files[0]], let left = queue.reports[files[1]],
              let right = queue.reports[files[2]], let exact = queue.reports[files[3]] else {
            throw Failure(why: "variant read")
        }
        func cuts(_ report: SceneAnalysis) -> [Double] {
            report.suggestions.filter { $0.kind == .scene }.map(\.start)
        }
        let expected = cuts(result.analysis)
        try check(cuts(small) == expected && cuts(exact) == expected &&
                  small.url != exact.url && exact.url != result.analysis.url, "resized or copied boundaries")
        try check(abs(left.duration - 5) <= 0.1 && abs(right.duration - 4) <= 0.1 &&
                  cuts(left).contains { abs($0 - 2) <= 0.2 } && cuts(right).contains { abs($0 - 3) <= 0.2 },
                  "partial sources measured in their own timebase")
        try check(queue.errors.count == 1 && queue.errors[files[4]] != nil && queue.reports[files[4]] == nil,
                  "incomplete file leaked a report")
        print("PASS 320x180, 160x90, exact copy", expected, "overlap", cuts(left), cuts(right), "incomplete rejected")
        let bounded = SceneAnalysisSession(maxOpenSuggestions: hits.count)
        bounded.start([file, files[3]])
        try await wait("release") { !bounded.running }
        print("retained", bounded.reports.map { $0.key.lastPathComponent }, "released", bounded.released.map(\.lastPathComponent), "errors", bounded.errors.values)
        try check(bounded.reports.count == 1 && bounded.reports[file] != nil && bounded.released == [files[3]],
                  "preferred report or release")
        bounded.start([files[3]])
        try await wait("reuse released") { !bounded.running }
        try check(bounded.released.isEmpty && bounded.reused == 1 && bounded.reports[files[3]] != nil,
                  "reload from cache")
        print("PASS retained visible report, released excess, reloaded on request")
    }
}
