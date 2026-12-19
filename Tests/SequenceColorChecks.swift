// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main enum SequenceColorChecks {
    struct Failure: Error { let why: String }
    static func check(_ ok: Bool, _ why: String) throws { guard ok else { throw Failure(why: why) } }
    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        guard root.lastPathComponent.hasPrefix("vn-color.") else { exit(2) }
        let file = root.appendingPathComponent("ÅÄÖ.cube")
        let identity = """
        # 2 x 2 x 2, red fastest
        TITLE "Neutral"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        try Data(identity.utf8).write(to: file)
        let cube = try await SequenceColorCube.read(file)
        try SequenceColorCube.check(cube)
        guard let bytes = cube.rgba else { throw Failure(why: "missing bytes") }
        let values = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        try check(!cube.allowPortable && cube.dimension == 2 && values.count == 32 &&
                  Array(values[4..<8]) == [1,0,0,1] && Array(values[16..<20]) == [0,0,1,1], "RGB order")
        var reference = cube
        reference.rgba = nil
        let actual = try JSONDecoder().decode(NLEColorCube.self, from: JSONEncoder().encode(reference))
        try Data((identity + "\n# New comment").utf8).write(to: file, options: .atomic)
        try check(try await SequenceColorCube.read(file, replacing: actual) == cube, "matching relink")
        let different = identity.replacingOccurrences(of: "0 1 1", with: "1 1 1")
        try Data(different.utf8).write(to: file, options: .atomic)
        do {
            _ = try await SequenceColorCube.read(file, replacing: actual)
            throw Failure(why: "wrong table relink")
        } catch is SequenceColorCube.Issue {}
        print("PASS normalized 3D LUT, RGBA order, portable opt-out, missing data and digest-checked relink")
        for value in ["LUT_1D_SIZE 2", "LUT_3D_SIZE 34", "LUT_3D_SIZE 2\n0 0 1", identity + "\n1 1 1",
                      identity.replacingOccurrences(of: "0 1 1", with: "NaN 1 1"),
                      identity.replacingOccurrences(of: "DOMAIN_MIN 0", with: "DOMAIN_MIN -1")] {
            do {
                _ = try SequenceColorCube.parse(value, name: "broken")
                throw Failure(why: "invalid table accepted")
            } catch is SequenceColorCube.Issue {}
        }
        let link = root.appendingPathComponent("Link.cube")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        do {
            _ = try await SequenceColorCube.read(link)
            throw Failure(why: "symlink accepted")
        } catch is CocoaError {}
        try check(try Data(contentsOf: file) == Data(different.utf8), "source changed")
        print("PASS incomplete, oversized, malformed or linked LUT rejected, original unchanged")
    }
}
