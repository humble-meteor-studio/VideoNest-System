// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
@testable import PlayerCore
import Foundation

@main enum DeepVisual56 {
  static func main() async throws {
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    guard dir.lastPathComponent.hasPrefix("vn-protect.") else { exit(2) }
    var seed: UInt64 = 939
    func sample() -> DuplicateFingerprint {
      let frames = (1...5).map { tick in
        let pixels: [UInt8] = (0..<256).map { _ in
          seed = seed &* 6364136223846793005 &+ 1442695040888963407
          return UInt8(seed >> 56)
        }
        return DuplicateFingerprint.Frame(tick, pixels)
      }
      return .init(duration:0.75, step:1, frames:frames, audio:nil)
    }
    let files = try ["first","last","placeholder"].map { name in
      let url = dir.appendingPathComponent(name)
      try Data(name.utf8).write(to:url, options:.withoutOverwriting)
      return DuplicateFile(url)!
    }
    let same = sample()
    var deep = DuplicateFingerprintIndex(), fast = DuplicateFingerprintIndex()
    try deep.enableDeepScan()
    try deep.insert(files[0], sample:same)
    try fast.insert(files[0], sample:same)
    for _ in 0..<4096 {
        let middle = sample()
        try deep.insert(files[2], sample:middle)
        try fast.insert(files[2], sample:middle)
    }
    try deep.insert(files[1], sample:same)
    try fast.insert(files[1], sample:same)
    let matches = try deep.groups()
    let quick = try fast.groups()
    precondition(matches.count == 1 && matches[0].files.map(\.url) == [files[0].url, files[1].url])
    precondition(quick.isEmpty)
    print("PASS deep index recovers match across 4,096 unrelated fingerprints, fast scan remains bounded")
    let cancelled = Task {
        var index = DuplicateFingerprintIndex()
        try index.enableDeepScan()
        withUnsafeCurrentTask { $0?.cancel() }
        try index.insert(files[0], sample:same)
    }
    do {
        try await cancelled.value
        fatalError("Cancellation ignored")
    } catch is CancellationError {
        print("PASS deep index cancellation")
    }
    let scan = try await DuplicateScan.scan([dir.appendingPathComponent("clip.mov")], visual:true, deep:true)
    precondition(scan.visualCandidates == 1 && scan.deepVisual == true && scan.unavailableSamples == 0)
    print("PASS synthetic clip sampled and coverage reported")
  }
}
