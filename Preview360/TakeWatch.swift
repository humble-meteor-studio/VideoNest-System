// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Coalesce directory events and periodically recheck in-place writes, including
/// copies that finish without a rename and media reconnected at the same path.
final class TakeWatch {
  private let task: Task<Void, Never>
  init(_ root: URL, refresh: @escaping @MainActor @Sendable () async -> Void) {
    task = Task.detached(priority: .utility) {
      let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      let fd = Darwin.open(root.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
      var source: DispatchSourceFileSystemObject?
      if fd >= 0 {
        let changes = DispatchSource.makeFileSystemObjectSource(
          fileDescriptor: fd, eventMask: [.write, .link, .rename, .attrib, .delete, .revoke],
          queue: .global(qos: .utility))
        changes.setEventHandler { signal.yield(()) }
        changes.setCancelHandler { Darwin.close(fd) }
        changes.activate()
        source = changes
      }
      let timer = Task {
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(2)) } catch { break }
          signal.yield(())
        }
      }
      defer {
        timer.cancel()
        source?.cancel()
        signal.finish()
      }
      signal.yield(())
      for await _ in events {
        do { try await Task.sleep(for: .milliseconds(180)) } catch { break }
        await refresh()
      }
    }
  }
  deinit { task.cancel() }
}
