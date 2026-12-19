// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import Foundation

/// One audio-only item owns the timeline. No extra video decoder is started.
@MainActor public final class AudioClock {
  private var player: AVPlayer?
  private var closed = false
  let timeline: AVComposition
  private let end: Double
  private let audioEnd: Double
  private let count: Int
  private var ticket: UInt64 = 0
  private var seekResult: Bool?
  private var active = false
  private var starting = false
  private var position = 0.0
  private var silentOrigin: (media: Double, host: Double)?
  private static let unavailable = PreviewError("Cannot play the recording’s audio.")

  public static func open(_ url: URL, count: Int) async throws -> AudioClock {
    let source = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: "video/mp4"])
    guard count > 0, let track = try await source.loadTracks(withMediaType: .audio).first
    else { throw unavailable }
    let duration = pts(count)
    let available = try await track.load(.timeRange)
    let interval = CMTimeRange(start: .zero, duration: duration).intersection(available)
    let composition = AVMutableComposition()
    guard interval.isValid, !interval.isEmpty,
      let dst = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw unavailable }
    // Preserve the original media timestamps (including any leading gap). A small
    // uncovered tail is expected after AAC priming and end trimming.
    try dst.insertTimeRange(interval, of: track, at: interval.start)
    if interval.end < duration {
      dst.insertEmptyTimeRange(CMTimeRange(start: interval.end, end: duration))
    }
    try Task.checkCancellation()
    return AudioClock(composition, count: count, audioEnd: interval.end.seconds)
  }

  private init(_ asset: AVComposition, count: Int, audioEnd: Double) {
    timeline = asset
    self.count = count
    self.end = pts(count).seconds
    self.audioEnd = audioEnd
  }

  // Browsing paused recordings needs accurate timestamps and audio availability,
  // but no device-backed player. Keep playback settings through the first start.
  private func playbackPlayer() -> AVPlayer {
    if let player { return player }
    let item = AVPlayerItem(asset: timeline)
    item.forwardPlaybackEndTime = pts(count)
    let player = AVPlayer(playerItem: item)
    player.volume = volume
    player.isMuted = muted
    player.automaticallyWaitsToMinimizeStalling = false
    player.actionAtItemEnd = .pause
    self.player = player
    return player
  }

  public var volume: Float = 1 {
    didSet { player?.volume = volume }
  }

  public var muted = false {
    didSet { player?.isMuted = muted }
  }

  public var isRunning: Bool { active && seconds < end }
  public var seconds: Double {
    guard active, let player else { return position }
    let now = ProcessInfo.processInfo.systemUptime
    if let tail = silentOrigin {
      position = min(end, tail.media + now - tail.host)
    } else {
      let t = player.currentTime().seconds
      if t.isFinite { position = min(end, max(position, t)) }
      if position >= audioEnd - 1.0 / 48000, position < end {
        silentOrigin = (position, now)
      }
    }
    return position
  }

  public func pause() {
    // close() may immediately follow pause(). Avoid issuing the same commands
    // twice, but still invalidate any in-flight seek or audio startup.
    guard starting || active else { return }
    starting = false
    if active { position = seconds }
    active = false
    ticket &+= 1
    silentOrigin = nil
    player?.pause()
    player?.currentItem?.cancelPendingSeeks()
  }

  public func close() {
    pause()
    closed = true
    player?.replaceCurrentItem(with: nil)
    player = nil
  }

  public func start(at frame: Int) async throws {
    try Task.checkCancellation()
    guard !closed, (0..<count).contains(frame) else { throw Self.unavailable }
    let player = playbackPlayer()
    guard let item = player.currentItem else { throw Self.unavailable }
    pause()
    let id = ticket
    starting = true
    defer { if ticket == id { starting = false } }
    let target = pts(frame)
    position = target.seconds
    if position >= audioEnd - 1.0 / 48000 {
      silentOrigin = (position, ProcessInfo.processInfo.systemUptime)
      active = true
      return
    }

    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    func poll() async throws {
      try await Task.sleep(for: .milliseconds(2))
      guard ticket == id else { throw CancellationError() }
      guard item.status != .failed, player.status != .failed, ContinuousClock.now < deadline
      else { throw Self.unavailable }
    }
    do {
      while item.status != .readyToPlay { try await poll() }
      seekResult = nil
      player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
        Task { @MainActor in
          guard let self, self.ticket == id else { return }
          self.seekResult = done
        }
      }
      while seekResult == nil { try await poll() }
      guard seekResult == true else { throw Self.unavailable }
      try Task.checkCancellation()
      player.playImmediately(atRate: 1)
      while !(player.currentTime().seconds > target.seconds + 0.0001) { try await poll() }
      active = true
    } catch {
      if ticket == id { pause() }
      throw error
    }
  }
}
