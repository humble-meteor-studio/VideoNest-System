// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Synchronization
import Darwin

/// A single reader (LocalMovie's serial queue) owns stdout. The UI can
/// interrupt an obsolete request without closing the file or losing its index.
final class DecoderWorker: Sendable {
    typealias Failure = DecoderPlayback.Failure
    struct Superseded: Error {}

    private struct Child: Sendable {
        let process: Process
        let output: FileHandle
        let commands: FileHandle

        // One atomic, nonblocking pipe write. Never stall the UI on a decoder.
        func send(_ line: String) -> Bool {
            return line.utf8CString.withUnsafeBufferPointer { bytes in
                let count = bytes.count - 1
                while Darwin.write(commands.fileDescriptor, bytes.baseAddress!, count) != count {
                    if errno != EINTR { return false }
                }
                return true
            }
        }
    }

    private struct State {
        var stopped = false
        var child: Child?
        var reading: Int?
        var readingAudio = false
        var interrupted = false
        var priority: Int?
        var prepared: (frame: Int, deadline: ContinuousClock.Instant)?
        var prediction: (forward: Bool, started: ContinuousClock.Instant)?
    }
    private let state = Mutex(State())
    private let stamp: CacheStamp
    private let source: URL
    let route: ContainerRoute

    init(source: URL, stamp: CacheStamp, route: ContainerRoute) {
        self.route = route
        self.source = source
        self.stamp = stamp
    }

    var sourceUnchanged: Bool { CacheStamp(source) == stamp }

    deinit { stop() }

    func stop() {
        let child = state.withLock {
            $0.stopped = true
            defer { $0.child = nil }
            return $0.child
        }
        if let process = child?.process, process.isRunning { process.terminate() }
    }

    private func start() throws -> Child {
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AVIDecoder")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw Failure.missing }
        let descriptor = Darwin.open(source.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw PlaybackError.unavailable }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              CacheStamp(info) == stamp else { throw PlaybackError.unavailable }
        let process = Process()
        let output = Pipe()
        let commands = Pipe()
        defer { try? commands.fileHandleForReading.close() }
        let fd = commands.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1,
              fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.io }
        process.executableURL = tool
        process.arguments = ["--serve", route.rawValue]
        process.standardInput = input
        process.environment = [:]
        process.standardOutput = output
        process.standardError = commands.fileHandleForReading
        let child = Child(process: process, output: output.fileHandleForReading,
                          commands: commands.fileHandleForWriting)
        guard !state.withLock({ $0.stopped }) else { throw CancellationError() }
        try process.run()
        let stopped = state.withLock {
            if !$0.stopped { $0.child = child }
            return $0.stopped
        }
        if stopped {
            if process.isRunning { process.terminate() }
            throw CancellationError()
        }
        return child
    }

    private func finish(_ child: Child) throws {
        child.process.waitUntilExit()
        let stopped = state.withLock {
            $0.child = nil
            return $0.stopped
        }
        guard !stopped else { throw CancellationError() }
        guard child.process.terminationReason == .exit else { throw Failure.io }
        switch child.process.terminationStatus {
        case 0: break
        case 2: throw Failure.unsupported
        case 3: throw Failure.limit
        default: throw Failure.io
        }
    }

    private static func receive(_ fd: Int32, _ dst: UnsafeMutableRawPointer, _ count: Int) throws {
        var used = 0
        while used < count {
            let n = Darwin.read(fd, dst + used, count - used)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw Failure.io }
            used += n
        }
    }

    func probe() throws -> Data {
        let child = try start()
        do {
            var result = Data()
            while result.count < 256 {
                var byte: UInt8 = 0
                let n = Darwin.read(child.output.fileDescriptor, &byte, 1)
                if n < 0 && errno == EINTR { continue }
                if n == 0 { try finish(child); throw Failure.io }
                guard n == 1 else { throw Failure.io }
                if byte == 10 { return result }
                result.append(byte)
            }
            throw Failure.io
        } catch {
            stop()
            throw error
        }
    }

    func prioritize(_ frame: Int, forward: Bool) {
        state.withLock {
            guard !$0.stopped else { return }
            $0.priority = frame
            $0.prepared = nil
            $0.prediction = (forward, .now)
            if let reading = $0.reading, reading != frame || $0.readingAudio, !$0.interrupted {
                $0.interrupted = $0.child?.send("X\n") == true
            }
        }
    }

    func takePriority(_ frame: Int) -> Bool {
        state.withLock {
            guard !$0.stopped, $0.priority == frame else { return false }
            $0.priority = nil
            return true
        }
    }

    // AVFoundation can deliver a read for the previous target just after a
    // skip. Give it one cancellation window before displacing the new block.
    func didPrepare(_ frame: Int) {
        state.withLock {
            if $0.priority == nil { $0.prepared = (frame, .now + .milliseconds(20)) }
        }
    }

    func checkPriority(_ block: AVIMovieLayout.Block) throws {
        try state.withLock {
            if let priority = $0.priority, priority != block.startFrame { throw Superseded() }
            if let recent = $0.prepared, abs(recent.frame - block.startFrame) > block.count,
               .now < recent.deadline { throw Superseded() }
        }
    }

    // Only the serial reader issues W, P, A or V. The UI can send a single
    // cancellation while the reader is waiting for a response.
    func warm(next: Int?, previous: Int?, scheduled: ContinuousClock.Instant) {
        state.withLock {
            guard !$0.stopped, $0.priority == nil, $0.reading == nil else { return }
            if let hint = $0.prediction, scheduled < hint.started { return }
            if let next { _ = $0.child?.send("W \(next)\n") }
            if let previous { _ = $0.child?.send("W \(previous)\n") }
            // Only prepare reference frames during active skipping. Regular
            // viewing uses inexpensive file-cache hints in both directions.
            if let hint = $0.prediction, .now - hint.started < .seconds(5),
               let frame = hint.forward ? next : previous {
                _ = $0.child?.send("P \(frame)\n")
            }
        }
    }

    func decode(_ block: AVIMovieLayout.Block, into data: inout Data, audioOnly: Bool) throws {
        let child = try state.withLock {
            guard !$0.stopped else { throw CancellationError() }
            if let priority = $0.priority, priority != block.startFrame { throw Superseded() }
            let kind = audioOnly ? "A" : "V"
            guard let child = $0.child,
                  child.send("\(kind) \(block.startFrame) \(block.count)\n") else { throw Failure.io }
            $0.reading = block.startFrame
            $0.readingAudio = audioOnly
            $0.interrupted = false
            return child
        }
        defer { state.withLock { $0.reading = nil } }
        let fd = child.output.fileDescriptor
        do {
            data.count = audioOnly ? block.length - block.videoBytes : block.videoBytes
            try data.withUnsafeMutableBytes { raw in
                var offset = 0
                while offset < raw.count {
                    var header: UInt32 = 0
                    try Self.receive(fd, &header, 4)
                    let size = Int(UInt32(littleEndian: header))
                    if size == 0 { throw Superseded() }
                    guard size <= raw.count - offset else { throw Failure.io }
                    try Self.receive(fd, raw.baseAddress! + offset, size)
                    offset += size
                }
            }
        } catch let interrupted as Superseded {
            throw interrupted
        } catch {
            stop()
            throw error
        }
    }
}
