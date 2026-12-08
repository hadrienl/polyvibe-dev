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
  /// The same on Linux (#487), through inotify. A file fires when it is written, moved or deleted;
  /// a folder when an entry is created, moved or deleted in it.
  ///
  /// Every watcher shares one inotify instance: Linux allows a user 128 of them by default
  /// (`max_user_instances`), and VibeGit's tree observer (#486) needs its own. Watches are cheaper
  /// (`max_user_watches`, tens of thousands).
  final class FileWatcher: @unchecked Sendable {
    let inode: UInt64?
    private let watch: InotifyHub.Watch

    init?(path: String, wake: WakeSignal) {
      guard let watch = InotifyHub.shared?.add(path: path, wake: wake) else { return nil }
      self.watch = watch
      var status = stat()
      inode = stat(path, &status) == 0 ? UInt64(status.st_ino) : nil
    }

    func cancel() {
      InotifyHub.shared?.remove(watch)
    }

    deinit {
      cancel()
    }
  }

  /// The one inotify instance of `FileWatcher`, read on a dispatch source, and who waits on each of
  /// its watches. Adding a path watched already gives back the same watch descriptor: it is
  /// removed from the kernel once its last watcher goes.
  final class InotifyHub: @unchecked Sendable {
    struct Watch: Hashable {
      let descriptor: Int32
      let token: UUID
    }

    static let shared = InotifyHub()

    private let lock = NSLock()
    private let instance: Int32
    private let source: DispatchSourceRead
    private var waiting: [Int32: [UUID: WakeSignal]] = [:]
    private static let mask =
      UInt32(IN_MODIFY) | UInt32(IN_ATTRIB) | UInt32(IN_MOVE_SELF) | UInt32(IN_DELETE_SELF)
      | UInt32(IN_CREATE) | UInt32(IN_DELETE) | UInt32(IN_MOVED_FROM) | UInt32(IN_MOVED_TO)

    private init?() {
      instance = inotify_init1(Int32(IN_CLOEXEC | IN_NONBLOCK))
      guard instance >= 0 else { return nil }
      source = DispatchSource.makeReadSource(
        fileDescriptor: instance, queue: DispatchQueue.global(qos: .utility))
      source.setEventHandler { [weak self] in self?.drain() }
      source.resume()
    }

    func add(path: String, wake: WakeSignal) -> Watch? {
      lock.withLock {
        let descriptor = inotify_add_watch(instance, path, Self.mask)
        guard descriptor >= 0 else { return nil }
        let watch = Watch(descriptor: descriptor, token: UUID())
        waiting[descriptor, default: [:]][watch.token] = wake
        return watch
      }
    }

    func remove(_ watch: Watch) {
      lock.withLock {
        guard waiting[watch.descriptor]?.removeValue(forKey: watch.token) != nil else { return }
        if waiting[watch.descriptor]?.isEmpty == true {
          waiting[watch.descriptor] = nil
          _ = inotify_rm_watch(instance, watch.descriptor)
        }
      }
    }

    /// Reads every pending event and wakes who waits on its watch. A watch the kernel dropped —
    /// its file deleted — is forgotten; its watchers are woken one last time.
    private func drain() {
      let size = 64 * 1024
      let buffer = UnsafeMutableRawPointer.allocate(
        byteCount: size, alignment: MemoryLayout<inotify_event>.alignment)
      defer { buffer.deallocate() }
      var woken: [WakeSignal] = []
      while true {
        let count = read(instance, buffer, size)
        guard count > 0 else { break }
        var offset = 0
        lock.withLock {
          while offset + MemoryLayout<inotify_event>.size <= count {
            let event = buffer.load(fromByteOffset: offset, as: inotify_event.self)
            woken += waiting[event.wd]?.values.map { $0 } ?? []
            if event.mask & UInt32(IN_IGNORED) != 0 { waiting[event.wd] = nil }
            offset += MemoryLayout<inotify_event>.size + Int(event.len)
          }
        }
      }
      for wake in woken { wake.fire() }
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
