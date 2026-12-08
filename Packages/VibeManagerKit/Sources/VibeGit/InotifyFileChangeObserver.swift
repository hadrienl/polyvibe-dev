#if os(Linux)
  import Foundation
  import Glibc
  import VibeApplication

  /// Watches folders with inotify, and says only that something moved (#486), as
  /// `FSEventsFileChangeObserver` says it on the Mac.
  ///
  /// inotify is not recursive: every folder of the tree gets a watch of its own, added when the
  /// folder appears and dropped when it goes. A folder created with files already in it has them
  /// reported, since they were made before its watch could see them. Links are not followed below
  /// the folders asked for. Events are gathered within the same latency as FSEvents.
  ///
  /// When the kernel drops events (`IN_Q_OVERFLOW`), everything watched must be read again. When
  /// the user's watches run out (`ENOSPC`, `max_user_watches`), the observer looks instead: it
  /// compares the trees every two seconds, and says so in the diagnostic log.
  public struct InotifyFileChangeObserver: FileChangeObserving {
    private let latency: TimeInterval
    private let diagnostics: any DiagnosticLog
    private let watchLimit: Int?
    private let pollInterval: Duration

    public init(latency: TimeInterval = 0.3, diagnostics: any DiagnosticLog = NullDiagnosticLog()) {
      self.init(latency: latency, diagnostics: diagnostics, watchLimit: nil)
    }

    /// `watchLimit`, for the tests: the watches this observer may hold before it is refused as by
    /// a kernel whose `max_user_watches` is reached.
    init(
      latency: TimeInterval, diagnostics: any DiagnosticLog, watchLimit: Int?,
      pollInterval: Duration = .seconds(2)
    ) {
      self.latency = latency
      self.diagnostics = diagnostics
      self.watchLimit = watchLimit
      self.pollInterval = pollInterval
    }

    public func signals(for paths: [String]) -> AsyncStream<FileChangeSignal> {
      let (stream, continuation) = AsyncStream.makeStream(
        of: FileChangeSignal.self, bufferingPolicy: .unbounded)
      let watch = InotifyWatch(
        roots: paths.map(Self.trimmed), latency: .milliseconds(Int(latency * 1000)),
        pollInterval: pollInterval, watchLimit: watchLimit, diagnostics: diagnostics,
        continuation: continuation)
      continuation.onTermination = { _ in watch.stop() }
      watch.start()
      return stream
    }

    static func trimmed(_ path: String) -> String {
      var path = path
      while path.count > 1, path.hasSuffix("/") { path.removeLast() }
      return path
    }
  }

  private let watchedEvents =
    UInt32(IN_CREATE | IN_DELETE | IN_MODIFY | IN_ATTRIB | IN_MOVED_FROM | IN_MOVED_TO)
    | UInt32(IN_DELETE_SELF | IN_MOVE_SELF | IN_ONLYDIR | IN_EXCL_UNLINK)

  /// One inotify instance and the thread that reads it, owned by the `AsyncStream` it feeds.
  ///
  /// Everything but `stop` happens on that thread. `stop` writes to a pipe the thread waits on.
  private final class InotifyWatch: @unchecked Sendable {
    private let roots: [String]
    private let latency: Duration
    private let pollInterval: Duration
    private let watchLimit: Int?
    private let diagnostics: any DiagnosticLog
    private let continuation: AsyncStream<FileChangeSignal>.Continuation
    private let clock = ContinuousClock()

    private let lock = NSLock()
    private var stopped = false
    private var wakeWriter: Int32 = -1

    // The thread's own.
    private var inotify: Int32 = -1
    private var folders: [Int32: String] = [:]
    private var descriptors: [String: Int32] = [:]
    /// Roots that are not folders at the moment, looked for again every `pollInterval`.
    private var missing: Set<String> = []
    /// Set once the watches ran out: each root's tree, as last looked at.
    private var snapshots: [String: DirectorySnapshot?]?
    private var nextLook: ContinuousClock.Instant
    private var batch = FileChangeBatch()

    init(
      roots: [String], latency: Duration, pollInterval: Duration, watchLimit: Int?,
      diagnostics: any DiagnosticLog, continuation: AsyncStream<FileChangeSignal>.Continuation
    ) {
      var unique: [String] = []
      for root in roots where !unique.contains(root) { unique.append(root) }
      self.roots = unique
      self.latency = latency
      self.pollInterval = pollInterval
      self.watchLimit = watchLimit
      self.diagnostics = diagnostics
      self.continuation = continuation
      nextLook = clock.now
    }

    func start() {
      guard !roots.isEmpty else { return }
      var ends: [Int32] = [-1, -1]
      guard pipe(&ends) == 0 else {
        continuation.finish()
        return
      }
      for end in ends {
        _ = fcntl(end, F_SETFD, FD_CLOEXEC)
        _ = fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK)
      }
      let (reader, writer) = (ends[0], ends[1])
      lock.withLock { wakeWriter = writer }
      let thread = Thread { [self] in run(wakeReader: reader) }
      thread.name = "com.hadrienl.VibeManager.inotify"
      thread.qualityOfService = .utility
      thread.start()
    }

    func stop() {
      lock.withLock {
        guard !stopped else { return }
        stopped = true
        var byte: UInt8 = 1
        if wakeWriter >= 0 { _ = write(wakeWriter, &byte, 1) }
      }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    // MARK: - The loop

    private func run(wakeReader: Int32) {
      let buffer = UnsafeMutableRawPointer.allocate(byteCount: 64 * 1024, alignment: 8)
      defer {
        buffer.deallocate()
        if inotify >= 0 { close(inotify) }
        close(wakeReader)
        lock.withLock {
          close(wakeWriter)
          wakeWriter = -1
        }
      }
      inotify = inotify_init1(Int32(IN_NONBLOCK) | Int32(IN_CLOEXEC))
      if inotify < 0 {
        // `EMFILE`: the user's inotify instances (`max_user_instances`) are used up.
        fallBack(errno)
      } else {
        for root in roots { watchRoot(root, announce: false) }
      }
      nextLook = clock.now + pollInterval

      while !isStopped {
        var waits = [pollfd(fd: wakeReader, events: Int16(POLLIN), revents: 0)]
        if inotify >= 0 { waits.append(pollfd(fd: inotify, events: Int16(POLLIN), revents: 0)) }
        let ready = poll(&waits, nfds_t(waits.count), timeout())
        if ready < 0, errno != EINTR { break }
        if isStopped { break }
        if waits.count > 1, waits[1].revents != 0 { readEvents(into: buffer) }
        let now = clock.now
        if (snapshots != nil || !missing.isEmpty), now >= nextLook {
          look()
          nextLook = now + pollInterval
        }
        if let due = batch.deadline(latency: latency), clock.now >= due {
          for signal in batch.take(at: clock.now) { continuation.yield(signal) }
        }
      }
    }

    /// Milliseconds until something is due, -1 for nothing.
    private func timeout() -> Int32 {
      var deadlines: [ContinuousClock.Instant] = []
      if let due = batch.deadline(latency: latency) { deadlines.append(due) }
      if snapshots != nil || !missing.isEmpty { deadlines.append(nextLook) }
      guard let first = deadlines.min() else { return -1 }
      let left = (first - clock.now).components
      let milliseconds = left.seconds * 1000 + left.attoseconds / 1_000_000_000_000_000
      return milliseconds <= 0 ? 0 : Int32(clamping: milliseconds + 1)
    }

    // MARK: - Watches

    private func watchRoot(_ root: String, announce: Bool) {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        missing.insert(root)
        return
      }
      guard descriptors[root] != nil || watch(root, followingLink: true) else {
        // Closed to us, or gone since: looked for again, unless the watches ran out.
        if snapshots == nil { missing.insert(root) }
        return
      }
      missing.remove(root)
      watchTree(root, reporting: false)
      if announce { batch.rootChanged(root, at: clock.now) }
    }

    /// Watches `top` and every folder below it. With `reporting`, everything found is reported as
    /// changed: it was made before the watch could see it.
    private func watchTree(_ top: String, reporting: Bool) {
      var pending = [top]
      while let folder = pending.popLast() {
        guard snapshots == nil else { return }
        guard watch(folder, followingLink: roots.contains(folder)) else { continue }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
          continue
        }
        for name in names {
          let path = DirectorySnapshot.joined(folder, name)
          if reporting { batch.change(path, at: clock.now) }
          if Self.isFolder(path) { pending.append(path) }
        }
      }
    }

    private func watch(_ folder: String, followingLink: Bool) -> Bool {
      if let watchLimit, descriptors[folder] == nil, descriptors.count >= watchLimit {
        fallBack(ENOSPC)
        return false
      }
      let mask = watchedEvents | (followingLink ? 0 : UInt32(IN_DONT_FOLLOW))
      let descriptor = inotify_add_watch(inotify, folder, mask)
      guard descriptor >= 0 else {
        let code = errno
        // A folder gone or closed meanwhile is simply not watched; running out of watches, or of
        // the kernel memory they take, is what the fallback is for.
        if code == ENOSPC || code == ENOMEM { fallBack(code) }
        return false
      }
      if let previous = folders[descriptor], previous != folder, descriptors[previous] == descriptor
      {
        descriptors[previous] = nil
      }
      folders[descriptor] = folder
      descriptors[folder] = descriptor
      return true
    }

    /// Drops the watches of `top` and of every folder below it.
    private func forgetTree(_ top: String) {
      let prefix = top + "/"
      for (path, descriptor) in descriptors where path == top || path.hasPrefix(prefix) {
        _ = inotify_rm_watch(inotify, descriptor)
        folders[descriptor] = nil
        descriptors[path] = nil
      }
    }

    private static func isFolder(_ path: String) -> Bool {
      var status = stat()
      return lstat(path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFDIR
    }

    // MARK: - Events

    private func readEvents(into buffer: UnsafeMutableRawPointer) {
      let header = 16  // wd, mask, cookie, len: what precedes each name.
      while snapshots == nil {
        let count = read(inotify, buffer, 64 * 1024)
        guard count > 0 else { return }
        var offset = 0
        while offset + header <= count {
          let descriptor = buffer.loadUnaligned(fromByteOffset: offset, as: Int32.self)
          let mask = buffer.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
          let length = Int(buffer.loadUnaligned(fromByteOffset: offset + 12, as: UInt32.self))
          let name =
            length > 0
            ? String(cString: (buffer + offset + header).assumingMemoryBound(to: CChar.self)) : ""
          offset += header + length
          handle(descriptor: descriptor, mask: mask, name: name)
          if snapshots != nil { return }
        }
      }
    }

    private func handle(descriptor: Int32, mask: UInt32, name: String) {
      let now = clock.now
      if mask & UInt32(IN_Q_OVERFLOW) != 0 {
        batch.mustRescan(at: now)
        resynchronize()
        return
      }
      guard let folder = folders[descriptor] else { return }
      let isRoot = roots.contains(folder)
      if mask & UInt32(IN_IGNORED) != 0 {
        folders[descriptor] = nil
        if descriptors[folder] == descriptor { descriptors[folder] = nil }
        if isRoot, !missing.contains(folder) { rootGone(folder) }
        return
      }
      if mask & UInt32(IN_DELETE_SELF | IN_MOVE_SELF) != 0 {
        // A folder below is reported by its parent, by name; the root has no parent watched.
        if isRoot { rootGone(folder) }
        return
      }
      let path = name.isEmpty ? folder : DirectorySnapshot.joined(folder, name)
      batch.change(path, at: now)
      guard mask & UInt32(IN_ISDIR) != 0 else { return }
      if mask & UInt32(IN_DELETE | IN_MOVED_FROM) != 0 { forgetTree(path) }
      if mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0 { watchTree(path, reporting: true) }
    }

    /// FSEvents' `RootChanged`: the root was moved or deleted. It is looked for again, and said
    /// again when it is back.
    private func rootGone(_ root: String) {
      batch.rootChanged(root, at: clock.now)
      forgetTree(root)
      missing.insert(root)
      nextLook = clock.now + pollInterval
    }

    /// After dropped events: folders made meanwhile get their watch, folders gone lose theirs.
    private func resynchronize() {
      for (path, descriptor) in descriptors where !Self.isFolder(path) && !roots.contains(path) {
        _ = inotify_rm_watch(inotify, descriptor)
        folders[descriptor] = nil
        descriptors[path] = nil
      }
      for root in roots where !missing.contains(root) { watchRoot(root, announce: false) }
    }

    // MARK: - Looking instead of being told

    private func fallBack(_ code: Int32) {
      guard snapshots == nil else { return }
      let watches = descriptors.count
      if inotify >= 0 { close(inotify) }
      inotify = -1
      folders = [:]
      descriptors = [:]
      missing = []
      var taken: [String: DirectorySnapshot?] = [:]
      for root in roots { taken[root] = DirectorySnapshot.take(of: root) }
      snapshots = taken
      diagnostics.record(
        .git, .notice, "watch.pollingFallback",
        ["errno": .code(code), "watches": .count(watches), "interval": .duration(pollInterval)])
      // What happened while the watches were being set up or dropped is not known.
      batch.mustRescan(at: clock.now)
    }

    /// Every `pollInterval`: roots that came back, or, once the watches ran out, every tree.
    private func look() {
      guard var snapshots else {
        for root in missing { watchRoot(root, announce: true) }
        return
      }
      let now = clock.now
      for root in roots {
        let previous = snapshots[root] ?? nil
        let current = DirectorySnapshot.take(of: root)
        switch (previous, current) {
        case (nil, nil): break
        case (nil, .some), (.some, nil): batch.rootChanged(root, at: now)
        case (let before?, let after?):
          for path in before.changes(to: after) { batch.change(path, at: now) }
        }
        snapshots[root] = current
      }
      self.snapshots = snapshots
    }
  }
#endif
