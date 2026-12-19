// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CryptoKit
import Darwin
import Foundation

public struct Take: Identifiable, Sendable, Equatable {
  public let id: String
  public let members: [URL]
  public let master: URL?
  public let count: Int
  public let issue: String?
  public let playable: Bool
  // Local review identity survives renaming. Never authorize a move from this hash.
  public let fingerprint: String
  // Includes filenames and file identities for all roles, including the optional proxy.
  public let version: String
  // Only for migrating reviews from the old mount-dependent key, never for file operations.
  public internal(set) var legacyFingerprint: String? = nil
  public var reviewable: Bool {
    playable && issue == nil && fingerprint.utf8.count == 64 && fingerprint.allSatisfy(\.isHexDigit)
  }
}

public enum TakeScan {
  private static let changed = PreviewError(
    "Recording changed or is still copying. Wait for it to finish and try again.")
  private static let mismatch = PreviewError(
    "These lens files do not match the supported ONE R recording. Check both originals.")
  private static let unsafe = PreviewError(
    "This recording includes a link, alias or unreadable file. Check the original files.")

  // Deliberately broader than the accepted names. Include partial transfers, alternate
  // casing, duplicates and extra sidecars in collision checks, even hidden entries.
  public static func candidateID(_ name: String) -> String? {
    // A regular export can share the timestamp and sequence of the camera source.
    // Transfers (.part), ambiguous sidecars and extra INSV files still block moves.
    let upper = name.uppercased()
    guard upper.contains("VID_") || upper.contains("LRV_") else { return nil }
    if let suffix = upper.split(separator: ".").last,
      ["MP4", "MOV", "M4V", "AVI", "MKV", "WEBM", "WMV", "JPG", "JPEG"].contains(suffix)
    { return nil }
    guard
      let m = upper.firstMatch(of: /(?:VID|LRV)_([0-9]{8}_[0-9]{6})_[0-9]{2}_([0-9]+)/)
    else { return nil }
    return "\(m.1)_\(m.2)"
  }

  private static func list(_ folder: URL) throws -> [String: [URL]] {
    var groups = [String: [URL]]()
    for entry in try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    {
      let name = entry.lastPathComponent
      // Foundation can return a different spelling of the parent (e.g. /private/var).
      // Preserve the spelling used by the caller when matching a chosen member.
      let url = folder.appendingPathComponent(name, isDirectory: false)
      if let id = candidateID(name) {
        groups[id, default: []].append(url)
      } else if url.pathExtension.lowercased() == "insv", !name.hasPrefix(".") {
        groups["unknown:" + name, default: []].append(url)
      }
    }
    return groups
  }

  private struct Stamp {
    let identity: String
    let size: UInt64
    let contentStamp: String
    let changedAt: TimeInterval
    let token: String
    init(_ url: URL) throws {
      var st = stat()
      guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1
      else { throw unsafe }
      guard st.st_size > 0 else { throw changed }
      size = UInt64(st.st_size)
      identity =
        "\(st.st_dev):\(st.st_ino):\(st.st_birthtimespec.tv_sec):\(st.st_birthtimespec.tv_nsec)"
      contentStamp = "\(identity):\(size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
      changedAt = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9
      token = "\(contentStamp):\(st.st_ctimespec.tv_sec):\(st.st_ctimespec.tv_nsec)"
    }
  }

  // Keep the live device stamp for version checks. For persisted state, prefer
  // the volume UUID so remounting an external disk does not orphan its ratings.
  private struct PairHash {
    var stable = SHA256()
    var legacy = SHA256()
    mutating func begin(_ file: URL, stamp: Stamp) {
      let identity = stamp.identity
      let volume = try? file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
      let persistent = volume.map { "volume-\($0)" + identity.drop(while: { $0 != ":" }) } ?? identity
      stable.update(data: Data("\(persistent):\(stamp.size)".utf8))
      legacy.update(data: Data("\(identity):\(stamp.size)".utf8))
    }
    mutating func update(data: Data) {
      stable.update(data: data)
      legacy.update(data: data)
    }
    var fingerprint: String { TakeScan.digest(stable) }
    var legacyFingerprint: String? {
      let old = TakeScan.digest(legacy)
      return old == fingerprint ? nil : old
    }
  }

  private static func digest(_ hash: SHA256) -> String {
    hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func version(_ files: [URL]) throws -> String {
    version(files, stamps: try files.map(Stamp.init))
  }

  private static func version(_ files: [URL], stamps: [Stamp]) -> String {
    var hash = SHA256()
    for (file, stamp) in zip(files, stamps) {
      hash.update(data: Data(file.path.utf8))
      hash.update(data: Data([0]))
      hash.update(data: Data(stamp.token.utf8))
    }
    return digest(hash)
  }

  // Recent copies can receive Finder metadata after the last byte. Delay the
  // *first* probe only. No cached row, decoder or file action gets a new stamp.
  private static func settledVersion(_ files: [URL], id: String, previous: Take?) async throws -> String {
    let initial = try files.map(Stamp.init)
    let key = version(files, stamps: initial)
    guard previous?.version != key, let latest = initial.map(\.changedAt).max(),
      let first = files.first else { return key }
    let age = Date().timeIntervalSince1970 - latest
    let settleWindow: TimeInterval = 0.85
    guard age >= -1, age < settleWindow else { return key }

    try await Task.sleep(for: .seconds(settleWindow - max(0, age)))
    let settled = try files.map(Stamp.init)
    guard zip(initial, settled).allSatisfy({ $0.contentStamp == $1.contentStamp }),
      let group = try list(first.deletingLastPathComponent())[id], Set(group) == Set(files)
    else { throw changed }
    // A changed ctime always requires a full probe, even if a cached entry exists.
    return version(files, stamps: settled)
  }

  // Reuse only the open folder's verified rows. Even large folders stay warm
  // without retaining paths or metadata from earlier browsing sessions.
  public static func scan(_ folder: URL, reusing previous: [Take] = [],
                   selecting ids: Set<String>? = nil, preferred: String? = nil) async throws -> [Take] {
    var byID = [String: Take]()
    for row in previous where row.issue == nil && row.playable { byID[row.id] = row }
    let groups = try list(folder)
    var result = [Take]()
    var keys = groups.keys.filter { ids?.contains($0) ?? true }.sorted()
    if let preferred, let index = keys.firstIndex(of: preferred) {
      keys.swapAt(0, index)
    }
    for id in keys {
      try Task.checkCancellation()
      result.append(await inspect(id, groups[id]!, previous: byID[id], opening: true))
    }
    try Task.checkCancellation()
    return result
  }

  public static func stillCurrent(_ take: Take) -> Bool {
    take.reviewable && matchesVersion(take)
  }

  public static func matchesVersion(_ take: Take) -> Bool {
    !take.version.isEmpty && (try? version(take.members)) == take.version
  }

  /// Called only after GroupMover has checked and restored every member.
  static func refreshedAfterUndo(_ take: Take) throws -> Take {
    guard take.reviewable, let master = take.master, take.members.count >= 2,
      let entries = try list(master.deletingLastPathComponent())[take.id],
      Set(entries) == Set(take.members)
    else { throw changed }
    let stamp = try version(take.members)
    var hash = PairHash()
    try envelope(master, trailer: true, hash: &hash, lockedByMover: true)
    try envelope(take.members[1], trailer: false, hash: &hash, lockedByMover: true)
    guard hash.fingerprint == take.fingerprint, try version(take.members) == stamp else { throw changed }
    return Take(id: take.id, members: take.members, master: master, count: take.count,
                issue: nil, playable: true, fingerprint: take.fingerprint, version: stamp, legacyFingerprint: hash.legacyFingerprint)
  }

  public static func revalidate(_ take: Take) async throws {
    guard take.issue == nil, take.playable, let master = take.master, !take.fingerprint.isEmpty
    else { throw changed }
    let folder = master.deletingLastPathComponent()
    func members() throws -> [URL] {
      guard let entries = try list(folder)[take.id], Set(entries) == Set(take.members),
        try version(take.members) == take.version
      else { throw changed }
      return entries
    }
    _ = try members()
    try await Task.sleep(for: .milliseconds(350))
    let current = try members()
    guard await inspect(take.id, current, previous: nil) == take else { throw changed }
    try Task.checkCancellation()
    _ = try members()
  }

  private static func inspect(_ id: String, _ entries: [URL], previous: Take?,
                              opening: Bool = false) async -> Take {
    let files = entries.sorted { a, b in
      let x = a.lastPathComponent
      let y = b.lastPathComponent
      if x.hasPrefix("VID_") != y.hasPrefix("VID_") { return x.hasPrefix("VID_") }
      return x < y
    }
    let master = files.first {
      $0.lastPathComponent.hasPrefix("VID_") && $0.lastPathComponent.contains("_00_")
    }
    var key = ""
    func blocked(_ reason: String?) -> Take {
      Take(
        id: id, members: files, master: master, count: 0,
        issue: reason ?? mismatch.errorDescription,
        playable: false, fingerprint: "", version: key)
    }
    do {
      var seen = Set<String>()
      for file in files {
        guard
          let m = file.lastPathComponent.wholeMatch(
            of: /(VID|LRV)_[0-9]{8}_[0-9]{6}_(00|10|11)_[0-9]+\.(?:insv|INSV)/),
          (m.1 == "LRV") == (m.2 == "11"), seen.insert(String(m.2)).inserted,
          file.pathExtension == files.first?.pathExtension
        else {
          return blocked(
            "Unrecognized or duplicate file “\(file.lastPathComponent)”. Check names and wait for copying to finish.")
        }
      }
      if opening {
        key = try await settledVersion(files, id: id, previous: previous)
      } else {
        key = try version(files)
      }
      if let previous, previous.version == key { return previous }
      guard let master else {
        return blocked("Missing lens 00. Keep both original VID files in the same folder.")
      }
      guard seen.contains("10") else {
        return blocked("Missing lens 10. Keep both original VID files in the same folder.")
      }
      let pair = try Recording(master)
      guard pair.a == files[0], pair.b == files[1] else { throw mismatch }
      var hash = PairHash()
      try envelope(master, trailer: true, hash: &hash)
      try envelope(pair.b, trailer: false, hash: &hash)
      let fingerprint = hash.fingerprint
      let legacy = hash.legacyFingerprint
      let original = try Calibration(master)
      async let first = probe(master, proxy: false)
      async let second = probe(pair.b, proxy: false)
      let (a, b) = try await (first, second)
      guard a.count == b.count + 1 else { throw mismatch }
      async let ref = ScrubProxy.audioSamples(a.asset, b.count)
      async let other = ScrubProxy.audioSamples(b.asset, b.count)
      let (audio, partner) = try await (ref, other)
      guard audio == partner, Set(audio).count > 1 else { throw mismatch }

      var issue: String?
      if seen.contains("11") {
        do {
          let low = files[2]
          try envelope(low, trailer: true, hash: &hash)
          let calibration = try Calibration(low)
          let p = try await probe(low, proxy: true)
          guard calibration.first.centerRadius == original.first.centerRadius,
            calibration.second.centerRadius == original.second.centerRadius,
            calibration.first.rotation == original.first.rotation,
            calibration.second.rotation == original.second.rotation,
            calibration.level == original.level, p.count == b.count,
            try await ScrubProxy.audioSamples(p.asset, b.count) == audio
          else { throw mismatch }
        } catch {
          issue =
            "The LRV preview does not match. The original lenses can play. File actions are disabled."
        }
      }
      guard try version(files) == key else { throw changed }
      let take = Take(
        id: id, members: files, master: master, count: b.count, issue: issue, playable: true,
        fingerprint: fingerprint, version: key, legacyFingerprint: legacy)
      return take
    } catch { return blocked((error as? PreviewError)?.errorDescription) }
  }

  // The supported camera writes the MP4 index and a padded free box last.
  // Lens 10 ends exactly there. The other roles carry a trailing calibration block.
  private static func envelope(_ url: URL, trailer: Bool, hash: inout PairHash, lockedByMover: Bool = false) throws {
    let stamp = try Stamp(url)
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw unsafe }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    // A cooperative copy can hold an exclusive lock even between writes. Do not
    // wait on another application or rely solely on advisory locks for safety.
    if !lockedByMover && flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK { throw changed }
    func read(_ offset: UInt64, _ size: Int) throws -> Data {
      try file.seek(toOffset: offset)
      guard let data = try file.read(upToCount: size), data.count == size else { throw changed }
      return data
    }
    var offset: UInt64 = 0
    for name in ["ftyp", "mdat", "moov", "free"] {
      let header = try read(offset, 16)
      var n = UInt64(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian)
      if n == 1 {
        n =
          header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }.bigEndian
      }
      guard header[4..<8].elementsEqual(name.utf8), n >= 16, n <= stamp.size - offset else {
        throw changed
      }
      offset += n
    }
    guard trailer ? offset < stamp.size : offset == stamp.size, stamp.size >= 8192 else {
      throw changed
    }
    hash.begin(url, stamp: stamp)
    for pos in [UInt64(0), stamp.size / 2, stamp.size - 4096] {
      hash.update(data: try read(pos, 4096))
    }
  }

  private static func probe(_ url: URL, proxy: Bool) async throws -> (asset: AVURLAsset, count: Int)
  {
    let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    let tracks = try await asset.loadTracks(withMediaType: .video)
    guard tracks.count == 1, let track = tracks.first,
      let format = try await track.load(.formatDescriptions).first, format.mediaSubType == .h264,
      format.dimensions.width == (proxy ? 736 : 2880),
      format.dimensions.height == (proxy ? 368 : 2880),
      track.makeSampleCursorAtFirstSampleInDecodeOrder()?.presentationTimeStamp == .zero,
      let last = track.makeSampleCursorAtLastSampleInDecodeOrder()?.presentationTimeStamp,
      (0...86400).contains(last.seconds)
    else { throw mismatch }
    let n = Int((last.seconds * frameRate).rounded()) + 1
    guard n > 1, last == pts(n - 1) else { throw mismatch }
    for i in [1, n / 2] {
      guard track.makeSampleCursor(presentationTimeStamp: pts(i))?.presentationTimeStamp == pts(i)
      else { throw mismatch }
    }
    return (asset, n)
  }
}
