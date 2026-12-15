// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import simd

public struct PreviewError: LocalizedError {
  public let errorDescription: String?
  public init(_ message: String) { errorDescription = message }
  public static let unsupported = PreviewError(
    "This recording needs a matching pair of ONE R 5.7K videos at 29.97 fps.")
  public static let invalid = PreviewError("The ONE R lens calibration is missing or unsupported.")
}

public struct Recording: Sendable {
  public let a: URL
  public let b: URL

  // Only the two original files are needed. Never treat a lower-resolution file as a lens.
  public init(_ url: URL) throws {
    let name = url.lastPathComponent
    guard
      let match = name.wholeMatch(
        of: /(?:VID|LRV)_([0-9]{8}_[0-9]{6})_(?:00|10|11)_([0-9]+)\.(?:insv|INSV)/),
      name.hasPrefix("LRV_") == name.contains("_11_")
    else { throw PreviewError.unsupported }
    func member(_ role: String) throws -> URL {
      let path = url.deletingLastPathComponent().appendingPathComponent(
        "VID_\(match.1)_\(role)_\(match.2).\(url.pathExtension)")
      guard let attrs = try? path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
        attrs.isRegularFile == true, attrs.isSymbolicLink == false
      else {
        throw PreviewError(
          "Missing lens \(role). Keep both original VID files in the same folder with their camera names."
        )
      }
      return path
    }
    a = try member("00")
    b = try member("10")
  }
}

public struct Lens: Sendable {
  public let centerRadius: SIMD4<Float>
  public let rotation: simd_float3x3
  public init(_ v: [Float], second: Bool) throws {
    let center = SIMD2(v[1] - (second ? 3040 : 0), v[2]) - 80
    guard abs(center.x - 1440) < 100, abs(center.y - 1440) < 100, (1400...1520).contains(v[0]),
      v.suffix(3).allSatisfy({ abs($0) <= 360 })
    else { throw PreviewError.invalid }
    centerRadius = SIMD4(center.x, center.y, v[0], 0)
    let d = Float.pi / 180
    let z = SIMD3<Float>(0, 0, 1)
    let pitch = simd_quatf(angle: (v[4] + 90) * d, axis: [0, 1, 0])
    let yaw = simd_quatf(angle: v[3] * d, axis: z)
    let roll = simd_quatf(angle: v[5] * d, axis: [1, 0, 0])
    rotation = simd_float3x3(pitch * yaw * roll * simd_quatf(angle: second ? 0 : .pi, axis: z))
  }
}

public struct Calibration: Sendable {
  public let first: Lens
  public let second: Lens
  public let level: simd_float3x3
  fileprivate let motion: MotionLocation?
  public var hasMotion: Bool { motion != nil }

  // Estimate a fixed horizon from one second of acceleration at open.
  // Axis convention for the tested ONE R mount. This is not a gyro stabilizer.
  static func basis(_ imu: Data?) -> simd_float3x3 {
    var up = SIMD3<Float>(0, 0, 1)
    if let imu {
      var sum = SIMD3<Double>.zero
      for offset in stride(from: 0, to: imu.count - 55, by: 56) {
        func axis(_ i: Int) -> Double {
          Double(
            bitPattern: UInt64(
              littleEndian: imu.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset + i * 8, as: UInt64.self)
              }))
        }
        sum += SIMD3(-axis(2), axis(3), axis(1))
      }
      if (0.85...1.15).contains(simd_length(sum) / Double(imu.count / 56)) {
        up = SIMD3<Float>(simd_normalize(sum))
      }
    }
    let axis: SIMD3<Float> = abs(up.x) > 0.95 ? [0, 1, 0] : [1, 0, 0]
    let right = simd_normalize(simd_cross(axis, up))
    return simd_float3x3(columns: (simd_cross(up, right), -up, -right))
  }

  public init(_ url: URL) throws {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    func read(_ pos: UInt64, _ count: Int) throws -> Data {
      guard (1...65536).contains(count) else { throw PreviewError.invalid }
      try file.seek(toOffset: pos)
      guard let b = try file.read(upToCount: count), b.count == count else {
        throw PreviewError.invalid
      }
      return b
    }
    func u32(_ data: Data, _ offset: Int) -> UInt64 {
      UInt64(
        data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
          .littleEndian)
    }
    let end = try file.seekToEnd()
    guard end >= 78 else { throw PreviewError.invalid }
    let footer = try read(end - 40, 40)
    let length = u32(footer, 0)
    guard (78...end).contains(length), u32(footer, 4) == 3,
      footer.suffix(32).elementsEqual("8db42d694ccc418790edff439fe026bf".utf8)
    else { throw PreviewError.invalid }
    var position = end - 72
    var info: Data?
    var imu: Data?
    var samples: (UInt64, UInt64)?
    var seen = Set<UInt8>()
    while position > end - length {
      guard position >= end - length + 6, seen.count < 64 else { throw PreviewError.invalid }
      let record = try read(position - 6, 6)
      let size = u32(record, 2)
      guard seen.insert(record[1]).inserted, size <= position - 6 - (end - length) else {
        throw PreviewError.invalid
      }
      position -= 6 + size
      if record[1] == 3 && record[0] == 0 && size >= 28000 && size % 56 == 0 {
        imu = try read(position, 28000)
        samples = (position, size)
      }
      if record[1] == 1 && record[0] == 1 { info = try read(position, Int(size)) }
    }
    guard let info else { throw PreviewError.invalid }
    let fields = try Self.fields(info)
    guard fields[2] == Data("Insta360 OneR".utf8), let data = fields[5], data.count < 512 else {
      throw PreviewError.invalid
    }
    let v = try String(decoding: data, as: UTF8.self).split(
      separator: "_", omittingEmptySubsequences: false
    ).map {
      guard let f = Float($0), f.isFinite else { throw PreviewError.invalid }
      return f
    }
    guard v.count == 16, v[0] == 2, Array(v.suffix(3)) == [6080, 3040, 3105] else {
      throw PreviewError.invalid
    }
    motion = MotionLocation(samples, end: end, fields: fields)
    level = Self.basis(imu)
    first = try Lens(Array(v[1...6]), second: false)
    second = try Lens(Array(v[7...12]), second: true)
  }

  private static func fields(_ data: Data) throws -> [Int: Data] {
    var i = 0
    func number() throws -> UInt64 {
      var n: UInt64 = 0
      for shift in stride(from: 0, through: 63, by: 7) {
        guard i < data.count else { throw PreviewError.invalid }
        let c = data[i]
        i += 1
        if shift == 63 && c > 1 { throw PreviewError.invalid }
        n |= UInt64(c & 127) << shift
        if c < 128 { return n }
      }
      throw PreviewError.invalid
    }
    var result = [Int: Data]()
    while i < data.count {
      let key = try number()
      guard key >= 8, key <= UInt32.max else { throw PreviewError.invalid }
      let field = Int(key >> 3)
      let size: UInt64
      switch key & 7 {
      case 0:
        let n = try number()
        if field == 24 { result[field] = withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        continue
      case 1: size = 8
      case 2: size = try number()
      case 5: size = 4
      default: throw PreviewError.invalid
      }
      guard size <= data.count - i else { throw PreviewError.invalid }
      if (field == 28 && key & 7 == 1) || (field == 3 && key & 7 == 2) {
        result[field] = data.subdata(in: i..<(i + Int(size)))
      }
      if field == 2 || field == 5 {
        guard result[field] == nil, key & 7 == 2 else { throw PreviewError.invalid }
        result[field] = data.subdata(in: i..<(i + Int(size)))
      }
      i += Int(size)
    }
    return result
  }
}

// An optional, local correction. No heading is integrated across a recording.
// Only the measured ONE R firmware, time shift, cadence and 5.7K calibration
// are eligible. A malformed trace must not disable ordinary playback.
public struct MotionTrack: Sendable {
  private let rotations: [simd_quatf]
  #if GYRO_PROBE
    let sensor: Sensor
  #endif

  public init(_ url: URL, calibration: Calibration, count: Int) throws {
    guard let location = calibration.motion, (2...130_000).contains(count) else {
      throw PreviewError.invalid
    }
    let trace = try Sensor(url, location)
    #if GYRO_PROBE
      sensor = trace
    #endif
    var angles = [simd_quatf]()
    angles.reserveCapacity(count)
    // Subtract a centered triangular moving average of orientation.
    // The resulting gyro weights decay quadratically. Symmetric support
    // rejects constant bias and tapers near the last frame.
    let radius = 500
    let weights = (0..<radius).map { k -> Float in
      let f = 1 - (Float(k) + 0.5) / Float(radius)
      return f * f * 0.001
    }
    for n in 0..<count {
      if n % 512 == 0 { try Task.checkCancellation() }
      let time = (pts(n).seconds * 1000 - trace.ms) / 2
      let i = Int(time)
      guard i >= radius, i + 150 < trace.rates.count else { throw PreviewError.invalid }
      let fraction = Float(time - Double(i))
      func offset(_ index: Int) -> SIMD3<Float> {
        var result = SIMD3<Float>.zero
        let span = min(radius, trace.rates.count - index)
        for k in 0..<span {
          let weight: Float
          if span == radius {
            weight = weights[k]
          } else {
            let f = 1 - (Float(k) + 0.5) / Float(span)
            weight = f * f * 0.001
          }
          result += (trace.rates[index - k - 1] - trace.rates[index + k]) * weight
        }
        return result
      }
      let delta = offset(i) * (1 - fraction) + offset(i + 1) * fraction
      let size = simd_length(delta)
      // Bound the small-angle estimate smoothly during fast turns.
      let cap = Float.pi / 18
      angles.append(
        size > 0.000001
          ? simd_quatf(angle: cap * tanh(size / cap), axis: delta / size)
          : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
    }
    rotations = angles
  }

  public func transform(_ index: Int) -> simd_float3x3 {
    rotations.indices.contains(index) ? simd_float3x3(rotations[index]) : matrix_identity_float3x3
  }

  public struct Sensor: Sendable {
    let ms: Double
    let rates: [SIMD3<Float>]

    fileprivate init(_ url: URL, _ location: MotionLocation) throws {
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      guard try file.seekToEnd() == location.fileSize else { throw PreviewError.invalid }
      try file.seek(toOffset: location.position)
      var samples = [SIMD3<Float>]()
      samples.reserveCapacity(location.length / 56)
      var start: Double = 0
      for offset in stride(from: 0, to: location.length, by: 56000) {
        try Task.checkCancellation()
        let length = min(56000, location.length - offset)
        guard let chunk = try file.read(upToCount: length), chunk.count == length else {
          throw PreviewError.invalid
        }
        try chunk.withUnsafeBytes { bytes in
          for j in stride(from: 0, to: chunk.count, by: 56) {
            func u64(_ i: Int) -> UInt64 {
              bytes.loadUnaligned(fromByteOffset: j + i * 8, as: UInt64.self).littleEndian
            }
            let stamp = Double(u64(0))
            if samples.isEmpty { start = stamp }
            guard stamp - start == Double(2 * samples.count) else { throw PreviewError.invalid }
            func axis(_ i: Int) -> Float { Float(Double(bitPattern: u64(i))) }
            // Camera-space rotation of a scene ray, in radians per second.
            let rate = SIMD3(-axis(5), -axis(6), -axis(4))
            guard simd_length(rate) < 40 else { throw PreviewError.invalid }
            samples.append(rate)
          }
        }
      }
      ms = start - location.origin
      guard (-1600 ... -1400).contains(ms) else { throw PreviewError.invalid }
      rates = samples
    }
  }
}

private struct MotionLocation: Sendable {
  let position: UInt64
  let length: Int
  let fileSize: UInt64
  let origin: Double

  init?(_ block: (UInt64, UInt64)?, end: UInt64, fields: [Int: Data]) {
    guard let (position, length) = block, length <= 128 * 1024 * 1024,
      fields[3] == Data("v1.2.64_build1".utf8),
      let epoch = fields[24], let shift = fields[28]
    else { return nil }
    func u64(_ d: Data) -> UInt64 {
      d.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).littleEndian }
    }
    guard Double(bitPattern: u64(shift)) == -6, u64(epoch) < 1 << 53 else { return nil }
    self.position = position
    self.length = Int(length)
    fileSize = end
    origin = Double(u64(epoch)) - 6
  }
}
