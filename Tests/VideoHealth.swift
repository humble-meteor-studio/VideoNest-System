// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Synchronization

@main enum HealthChecks {
    static func main() async throws {
        let media = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func check(_ name: String, _ expected: VideoHealthStatus) async throws -> VideoHealthResult {
            let url = media.appendingPathComponent(name)
            let stamp = CacheStamp(url)
            let updates = Mutex<[Double]>([])
            let result = try await VideoHealth.check(url) { value in updates.withLock { $0.append(value) } }
            let progress = updates.withLock { $0 }
            precondition(progress.first == 0 && progress.last == 1 && progress == progress.sorted())
            precondition(result.status == expected, "\(name) was \(result.status), expected \(expected). \(result.detail)")
            precondition((result.repair != nil) == [.recoverable, .partiallyRecoverable].contains(expected))
            precondition(stamp == CacheStamp(url))
            return result
        }

        let original = media.appendingPathComponent("interrupted.mp4")
        let bytes = try Data(contentsOf: original)
        try bytes.prefix(64).write(to: media.appendingPathComponent("truncated.mp4"), options: .withoutOverwriting)
        try FileManager.default.createSymbolicLink(at: media.appendingPathComponent("alias.mp4"), withDestinationURL: original)
        let before = try FileManager.default.contentsOfDirectory(atPath: media.path).sorted()
        _ = try await check("320x180.mp4", .healthy)
        _ = try await check("not-media.avi", .unsupported)
        _ = try await check("missing.mp4", .unchecked)
        _ = try await check("alias.mp4", .unchecked)
        _ = try await check("truncated.mp4", .damaged)
        let changes = try await check("switches.mp4", .recoverable)
        precondition(changes.damage.isEmpty && changes.repair?.resolutionChanges == true)
        let partial = try await check("interrupted.mp4", .partiallyRecoverable)
        guard let repair = partial.repair else { fatalError("Missing summary") }
        precondition(repair.skippedFrames == 25 && repair.videoGaps.count == 1 && repair.audioGaps.count == 1)
        precondition(repair.videoGaps[0].contains(4.5) && repair.audioGaps[0].contains(2.5))
        precondition(partial.damage == repair.audioGaps + repair.videoGaps)
        let planned = try await RepairExport.analyze(original)
        precondition(repair == planned, "A repair using the proposed index would differ")
        let cancelled = Task {
            try await VideoHealth.check(original) { value in
                if value > 0 && value < 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            fatalError("Cancelled health check completed")
        } catch is CancellationError {}
        let after = try FileManager.default.contentsOfDirectory(atPath: media.path).sorted()
        let unchanged = try Data(contentsOf: original)
        precondition(before == after && bytes == unchanged, "The health check modified the source folder")
        print("Video Health Check passed all six classifications, gap timing, repair parity, cancellation and source preservation.")
    }
}
