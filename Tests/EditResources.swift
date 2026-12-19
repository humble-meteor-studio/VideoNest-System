// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Darwin

/// One process per resolution so the peak RSS belongs to this job.
@main enum EditResources {
    enum Failure: Error { case input, space, output, budget }
    static let gib: Int64 = 1 << 30

    static func main() async throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let sources = ["first.mp4", "second.mp4"].map { directory.appendingPathComponent($0) }
        guard CommandLine.arguments.count == 2, let height = Int(CommandLine.arguments[1]),
              [1080, 2160].contains(height) else { throw Failure.input }
        let pieces = try (0..<8).map { index -> ClipExport.Segment in
            let url = sources[index % 2]
            guard let stamp = CacheStamp(url) else { throw Failure.input }
            return .init(url: url, stamp: stamp, startSeconds: 0, endSeconds: 1)
        }
        let plan = try await ClipExport.prepare(pieces, settings: .init(forceEncoding: true))
        let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard let free = capacity.volumeAvailableCapacity, let estimate = plan.estimatedBytes,
              estimate > 0, Int64(free) - estimate >= 5 * gib else { throw Failure.space }
        let target = directory.appendingPathComponent("joined.mp4")
        try await ClipExport.save(plan, to: target, allowReencoding: true)
        guard let size = CacheStamp(target)?.size, size > 0, !plan.isPassthrough,
              plan.outputSize?.height == CGFloat(height), abs(plan.duration - 8) < 0.001,
              pieces.allSatisfy({ CacheStamp($0.url) == $0.stamp }) else { throw Failure.output }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else { throw Failure.budget }
        print("EXPORT", height, "estimatedBytes", estimate, "outputBytes", size, "peakRSSBytes", usage.ru_maxrss)
        guard Int64(usage.ru_maxrss) <= (height == 1080 ? gib : 2 * gib) else { throw Failure.budget }
    }
}
