// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import Darwin
@testable import PlayerCore

@main enum RC84 {
    @MainActor static func main() async throws {
        let cwd = URL.currentDirectory()
        guard ProcessInfo.processInfo.environment["VIDEONEST_REGRESSION_DIR"] == cwd.appending(path:"profile").path else { exit(2) }
        let bytes = Data(repeating: 81, count: (2 << 20) + 1)
        let hash = SHA256.hash(data: bytes).map { String(format:"%02x", $0) }.joined()
        let url = cwd.appending(path:"Source.mov")
        try bytes.write(to: url, options: .withoutOverwriting)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        precondition(fd >= 0)
        defer { close(fd) }
        var progress = 0
        try NLEPortable.stream(fd, expected: hash, name: "Source.mov") { n in
            if progress == 0 {
                usleep(10000)
                precondition(fchmod(fd, 0o400) == 0)
            }
            progress += n
        }
        precondition(progress == bytes.count && fchmod(fd, 0o600) == 0)
        try Data(repeating: 82, count: bytes.count).write(to: url)
        precondition(lseek(fd, 0, SEEK_SET) == 0)
        do {
            try NLEPortable.stream(fd, expected: hash, name: "Source.mov")
            fatalError("Changed file accepted")
        } catch let error as NLEPortable.Issue { precondition(error.localizedDescription.contains("SHA-256")) }
        try FileManager.default.linkItem(at: url, to: cwd.appending(path:"Alias.mov"))
        do {
            try NLEPortable.stream(fd, expected: hash, name: "Source.mov")
            fatalError("Hard link accepted")
        } catch let error as NLEPortable.Issue { precondition(error.localizedDescription.contains("Unsafe")) }
        print("PASS metadata, progress, changed content and hard link")
        let app = cwd.appending(path:"New.app"), old = cwd.appending(path:"Old.app")
        for (cancel, expectedLookups) in [(true,1),(false,3),(false,5)] {
            var n = 0
            let result = await FinderPlayer65.confirmedHandler(for: app, cancelled: cancel) {
                n += 1
                if n == 1 { return nil }
                return n >= 3 && expectedLookups == 3 ? app : old
            }
            precondition(n == expectedLookups && result == (cancel ? nil : (n == 3 ? app : old)))
        }
        let plist = try Data(contentsOf: URL(fileURLWithPath:CommandLine.arguments[1]))
        let info = try PropertyListSerialization.propertyList(from: plist, format:nil) as! [String:Any]
        let types = info["CFBundleDocumentTypes"] as! [[String:Any]]
        precondition(Set(types[0]["CFBundleTypeExtensions"] as! [String]) == Set(FinderPlayer65.video))
        print("PASS Finder cancellation, delayed confirmation, timeout and video types")
    }
}
