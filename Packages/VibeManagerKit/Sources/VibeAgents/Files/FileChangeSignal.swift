import Foundation

#if os(Linux)
  import Glibc
#endif

/// How files followed on `vnode` events are looked at again when no event came.
public enum FileWatching {
  /// The safety net under a file already watched: events carry every change on a local disk, so
  /// this only catches the rare one lost. Shared by every follower of a watched file.
  public static let safetyNet: Duration = .seconds(30)
}

/// Wakes a waiting reader, or lets it go after a timeout.
final class WakeSignal: @unchecked Sendable {
  private let lock = NSLock()
  private var pending = false
  private var waiter: CheckedContinuation<Void, Never>?

  func fire() {
    lock.lock()
    if let waiter {
      self.waiter = nil
      lock.unlock()
      waiter.resume()
    } else {
      pending = true
      lock.unlock()
    }
  }

  /// Returns at the next `fire()`, or once `timeout` has passed; without a timeout, no timer runs
  /// at all and only a fire — or cancellation — ends the wait.
  func wait(timeout: Duration?) async {
    // A timer cancelled because the disk woke the reader first must not fire as well: it would
    // leave a wake pending, the next wait would return at once, and the reader would spin.
    let timer = timeout.map { timeout in
      Task {
        do {
          try await Task.sleep(for: timeout, tolerance: timeout / 10)
          self.fire()
        } catch {}
      }
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        lock.lock()
        if pending {
          pending = false
          lock.unlock()
          continuation.resume()
        } else {
          waiter = continuation
          lock.unlock()
        }
      }
    } onCancel: {
      self.fire()
    }
    timer?.cancel()
    clearPending()
  }

  private func clearPending() {
    lock.withLock { pending = false }
  }
}

#if canImport(Darwin)
  /// A `vnode` source on one file: fires when it grows, is written, renamed or deleted. On a folder,
  /// it fires when an entry is added, removed or renamed in it.
  final class FileWatcher: @unchecked Sendable {
    let inode: UInt64?
    private let source: DispatchSourceFileSystemObject

    init?(path: String, wake: WakeSignal) {
      let descriptor = open(path, O_EVTONLY)
      guard descriptor >= 0 else { return nil }
      var status = stat()
      inode = fstat(descriptor, &status) == 0 ? UInt64(status.st_ino) : nil
      source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor, eventMask: [.extend, .write, .delete, .rename],
        queue: DispatchQueue.global(qos: .utility))
      source.setEventHandler { wake.fire() }
      source.setCancelHandler { close(descriptor) }
      source.resume()
    }

    func cancel() {
      source.cancel()
    }

    deinit {
      source.cancel()
    }
  }
#elseif os(Linux)
  /// The same on Linux (#487), through inotify: one instance per watcher, read when the kernel has
  /// events for it. A file fires when it is written, moved or deleted; a folder when an entry is
  /// created, moved or deleted in it.
  final class FileWatcher: @unchecked Sendable {
    let inode: UInt64?
    private let source: DispatchSourceRead

    init?(path: String, wake: WakeSignal) {
      let descriptor = inotify_init1(Int32(IN_CLOEXEC | IN_NONBLOCK))
      guard descriptor >= 0 else { return nil }
      let mask =
        UInt32(IN_MODIFY) | UInt32(IN_ATTRIB) | UInt32(IN_MOVE_SELF) | UInt32(IN_DELETE_SELF)
        | UInt32(IN_CREATE) | UInt32(IN_DELETE) | UInt32(IN_MOVED_FROM) | UInt32(IN_MOVED_TO)
      guard inotify_add_watch(descriptor, path, mask) >= 0 else {
        close(descriptor)
        return nil
      }
      var status = stat()
      inode = stat(path, &status) == 0 ? UInt64(status.st_ino) : nil
      source = DispatchSource.makeReadSource(
        fileDescriptor: descriptor, queue: DispatchQueue.global(qos: .utility))
      source.setEventHandler {
        // Drained, so that the source does not fire again for the same events.
        var buffer = [UInt8](repeating: 0, count: 4096)
        while read(descriptor, &buffer, buffer.count) > 0 {}
        wake.fire()
      }
      source.setCancelHandler { close(descriptor) }
      source.resume()
    }

    func cancel() {
      source.cancel()
    }

    deinit {
      source.cancel()
    }
  }
#else
  /// Windows has no source to arm here yet (#487): no watcher, and every reader looks at its file
  /// again at its own pace — every second for a conversation, from half a second for appended
  /// lines — as on the Mac when a source cannot be armed.
  final class FileWatcher: @unchecked Sendable {
    let inode: UInt64? = nil

    init?(path: String, wake: WakeSignal) {
      return nil
    }

    func cancel() {
      // Nothing is armed.
    }
  }
#endif
