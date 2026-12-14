// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Darwin

/// A QuickTime/MP4 view consisting of ftyp + mdat header, the source file,
/// optional generated subtitle samples and moov. The video/audio sample tables
/// point inside the original bytes. Only metadata and requested ranges enter
/// memory. pread permits concurrent requests without shared seek state.
final class VirtualRemux: Sendable {
    private let file: FileHandle
    private let header, trailer: Data
    private let sourceSize: Int
    private let modified: timespec
    let length: Int64

    private init(file: FileHandle, info: stat, parts: (Data, Data)) {
        self.file = file
        self.sourceSize = Int(info.st_size)
        self.modified = info.st_mtimespec
        (header, trailer) = parts
        length = info.st_size + Int64(parts.0.count + parts.1.count)
    }

    @concurrent static func open(_ source: URL, route: ContainerRoute, videoOnly: Bool) async throws -> VirtualRemux {
        try Task.checkCancellation()
        guard source.isFileURL, !source.path.utf8.contains(0),
              source.host().map({ $0.isEmpty || $0 == "localhost" }) ?? true else { throw badInput }
        let fd = Darwin.open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (12...68_719_476_736).contains(info.st_size) else { throw badInput }
        let size = Int(info.st_size)
        let parts: (Data, Data)
        switch route {
        case .avi where !videoOnly:
            parts = try await AVIContainer.virtualMovie(input: fd, size: size)
        case .matroska:
            parts = try await SystemRemux.virtualMovie(input: fd, size: size, videoOnly: videoOnly)
        default:
            throw badInput
        }
        try Task.checkCancellation()
        let movie = VirtualRemux(file: file, info: info, parts: parts)
        try movie.verify()
        return movie
    }

    private static let badInput = CocoaError(.fileReadCorruptFile)

    private func verify() throws {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0,
              info.st_size == sourceSize, modified.tv_sec == info.st_mtimespec.tv_sec,
              modified.tv_nsec == info.st_mtimespec.tv_nsec else { throw Self.badInput }
    }

    func read(offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, (0...16_777_216).contains(count), offset <= length - Int64(count)
        else { throw Self.badInput }
        try Task.checkCancellation()
        try verify()
        var start = Int(offset)
        let end = start + count
        let trailerStart = header.count + sourceSize
        var result = Data(count: count)
        try result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            if start < header.count {
                let until = min(end, header.count)
                header.copyBytes(to: out, from: start..<until)
                start = until
            }
            let until = min(end, trailerStart)
            while start < until {
                let pointer = out.baseAddress!.advanced(by: start - Int(offset))
                let n = pread(file.fileDescriptor, pointer, until - start, off_t(start - header.count))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw CocoaError(.fileReadUnknown) }
                start += n
            }
            if start < end {
                let destination = UnsafeMutableRawBufferPointer(rebasing: out[(start - Int(offset))...])
                trailer.copyBytes(to: destination, from: (start - trailerStart)..<(end - trailerStart))
            }
        }
        return result
    }
}
