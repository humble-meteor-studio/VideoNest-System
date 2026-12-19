// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Darwin
import Foundation

/// Strict .cube reader for normalized RGB. Hash the canonical RGBA float
/// data, not comments, line endings, paths or locale-dependent source text.
enum SequenceColorCube {
    struct Issue: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static let limit = 8 * 1024 * 1024

    static func digest(_ rgba: Data) -> String {
        SHA256.hash(data: rgba).map { String(format: "%02x", $0) }.joined()
    }

    static func check(_ cube: NLEColorCube) throws {
        guard (2...33).contains(cube.dimension), let bytes = cube.rgba,
              bytes.count == cube.dimension * cube.dimension * cube.dimension * 16,
              digest(bytes) == cube.digest else { throw Issue("The LUT is missing or changed. Locate the original .cube file.") }
        try bytes.withUnsafeBytes { raw in
            for i in 0..<(raw.count / 4) {
                let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
                guard (0...1).contains(Float(bitPattern: bits)), i % 4 != 3 || bits == Float(1).bitPattern
                else { throw Issue("The LUT contains invalid or unbounded values.") }
            }
        }
    }

    @concurrent static func read(_ url: URL, replacing prior: NLEColorCube? = nil) async throws -> NLEColorCube {
        guard url.isFileURL, url.pathExtension.lowercased() == "cube", !url.path.utf8.contains(0),
              url.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw Issue("Choose a local .cube file.") }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...limit).contains(Int(info.st_size)),
              let data = try handle.read(upToCount: limit + 1), data.count == info.st_size,
              let text = String(data: data, encoding: .utf8), !text.contains("\0")
        else { throw Issue("Choose a UTF-8 LUT up to 8 MiB.") }
        let result = try parse(text, name: url.lastPathComponent)
        if let prior {
            guard result.dimension == prior.dimension, result.digest == prior.digest else {
                throw Issue("This LUT does not match the saved values. Choose the original file.")
            }
            var restored = prior
            restored.rgba = result.rgba
            return restored
        }
        return result
    }

    static func parse(_ text: String, name: String) throws -> NLEColorCube {
        var dimension = 0, count = 0
        var rgba = Data()
        var headers = Set<String>()
        let start = text.first == "\u{feff}" ? text.dropFirst() : text[...]
        for (index, line) in start.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            try Task.checkCancellation()
            let columns = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            guard let first = columns.first else { continue }
            let key = first.uppercased()
            let invalid = Issue("Check line \(index+1). Use a 2–33 point 3D RGB LUT with values and domain from 0 to 1.")
            if ["TITLE", "LUT_3D_SIZE", "DOMAIN_MIN", "DOMAIN_MAX"].contains(key) {
                guard count == 0, headers.insert(key).inserted else { throw invalid }
                switch key {
                case "TITLE": break
                case "LUT_3D_SIZE":
                    guard columns.count == 2, let size = Int(columns[1]), (2...33).contains(size) else { throw invalid }
                    dimension = size
                    rgba.reserveCapacity(size * size * size * 16)
                default:
                    let endpoint: Double = key == "DOMAIN_MIN" ? 0 : 1
                    guard columns.count == 4, columns.dropFirst().allSatisfy({ Double($0) == endpoint }) else { throw invalid }
                }
                continue
            }
            guard dimension > 0, columns.count == 3, count < dimension * dimension * dimension else { throw invalid }
            for field in columns {
                guard let value = Float(field), (0...1).contains(value) else { throw invalid }
                withUnsafeBytes(of: value.bitPattern.littleEndian) { rgba.append(contentsOf: $0) }
            }
            withUnsafeBytes(of: Float(1).bitPattern.littleEndian) { rgba.append(contentsOf: $0) }
            count += 1
        }
        guard dimension > 0, count == dimension * dimension * dimension else { throw Issue("The LUT is incomplete.") }
        return NLEColorCube(dimension: dimension, rgba: rgba, name: name, digest: digest(rgba))
    }
}
