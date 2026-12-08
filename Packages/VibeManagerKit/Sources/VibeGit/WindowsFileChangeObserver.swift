#if os(Windows)
  import Foundation
  import VibeApplication
  import WinSDK

  /// Watches folders with `ReadDirectoryChangesW`, and says only that something moved (#486), as
  /// `FSEventsFileChangeObserver` says it on the Mac.
  ///
  /// Each folder asked for is opened once and watched with its whole tree (`bWatchSubtree`), by
  /// overlapped reads that a thread of the observer's own waits on. Events are gathered within the
  /// same latency as FSEvents. When the system's buffer overflows, everything watched must be read
  /// again. A folder that is moved or deleted is said as FSEvents says it, then looked for every two
  /// seconds and said again when it is back. Paths are reported with backslashes, the folder asked
  /// for first.
  public struct WindowsFileChangeObserver: FileChangeObserving {
    private let latency: TimeInterval

    public init(latency: TimeInterval = 0.3) {
      self.latency = latency
    }

    public func signals(for paths: [String]) -> AsyncStream<FileChangeSignal> {
      let (stream, continuation) = AsyncStream.makeStream(
        of: FileChangeSignal.self, bufferingPolicy: .unbounded)
      var roots: [String] = []
      for path in paths.map(Self.native) where !roots.contains(path) { roots.append(path) }
      // A thread waits on at most 64 handles, one of which says to stop.
      let groups = stride(from: 0, to: roots.count, by: 63).map {
        Array(roots[$0..<min($0 + 63, roots.count)])
      }
      let watches = groups.map {
        DirectoryChangesWatch(
          roots: $0, latency: .milliseconds(Int(latency * 1000)), continuation: continuation)
      }
      continuation.onTermination = { _ in
        for watch in watches { watch.stop() }
      }
      for watch in watches { watch.start() }
      return stream
    }

    /// `C:\Users\me\repo`, however it was written: Foundation writes `C:/Users/me/repo`, and a URL's
    /// path `/C:/Users/me/repo`.
    static func native(_ path: String) -> String {
      var path = path.replacingOccurrences(of: "/", with: "\\")
      let scalars = Array(path.unicodeScalars)
      if scalars.count >= 3, scalars[0] == "\\", scalars[2] == ":",
        CharacterSet.letters.contains(scalars[1])
      {
        path.removeFirst()
      }
      while path.hasSuffix("\\"), path.count > 1, !path.hasSuffix(":\\") { path.removeLast() }
      return path
    }
  }

  private let notifyFilter =
    DWORD(FILE_NOTIFY_CHANGE_FILE_NAME) | DWORD(FILE_NOTIFY_CHANGE_DIR_NAME)
    | DWORD(FILE_NOTIFY_CHANGE_ATTRIBUTES) | DWORD(FILE_NOTIFY_CHANGE_SIZE)
    | DWORD(FILE_NOTIFY_CHANGE_LAST_WRITE) | DWORD(FILE_NOTIFY_CHANGE_CREATION)
    | DWORD(FILE_NOTIFY_CHANGE_SECURITY)

  /// The size of each read's buffer: the most a read may ask of a folder on a network share.
  private let bufferSize = 64 * 1024

  /// One folder opened for reading its changes, and the read pending on it.
  private final class OpenFolder {
    let root: String
    let handle: HANDLE
    let overlapped: UnsafeMutablePointer<OVERLAPPED>
    let buffer: UnsafeMutableRawPointer
    var reading = false

    init?(root: String) {
      let opened = root.withCString(encodedAs: UTF16.self) { name in
        CreateFileW(
          name, DWORD(FILE_LIST_DIRECTORY),
          DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
          DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED), nil)
      }
      guard let opened, opened != INVALID_HANDLE_VALUE else { return nil }
      guard let event = CreateEventW(nil, true, false, nil) else {
        CloseHandle(opened)
        return nil
      }
      self.root = root
      handle = opened
      overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
      overlapped.initialize(to: OVERLAPPED())
      overlapped.pointee.hEvent = event
      buffer = UnsafeMutableRawPointer.allocate(
        byteCount: bufferSize, alignment: MemoryLayout<DWORD>.alignment)
    }

    var event: HANDLE { overlapped.pointee.hEvent }

    /// Asks for the next changes. False when the folder can no longer be read.
    func read() -> Bool {
      _ = ResetEvent(event)
      reading = ReadDirectoryChangesW(
        handle, buffer, DWORD(bufferSize), true, notifyFilter, nil, overlapped, nil)
      return reading
    }

    /// Cancels the read pending, waits for the system to let go of the buffer, and closes.
    func close() {
      if reading {
        _ = CancelIoEx(handle, overlapped)
        var transferred: DWORD = 0
        _ = GetOverlappedResult(handle, overlapped, &transferred, true)
        reading = false
      }
      CloseHandle(handle)
      CloseHandle(event)
      overlapped.deinitialize(count: 1)
      overlapped.deallocate()
      buffer.deallocate()
    }
  }

  /// Up to 63 folders and the thread that waits on them, owned by the `AsyncStream` it feeds.
  ///
  /// Everything but `stop` happens on that thread. `stop` sets an event the thread waits on.
  private final class DirectoryChangesWatch: @unchecked Sendable {
    private let roots: [String]
    private let latency: Duration
    private let continuation: AsyncStream<FileChangeSignal>.Continuation
    private let clock = ContinuousClock()
    private let lookInterval = Duration.seconds(2)
    private let stopEvent: HANDLE?

    // The thread's own.
    private var open: [OpenFolder] = []
    private var missing: [String] = []
    private var nextLook: ContinuousClock.Instant
    private var batch = FileChangeBatch()

    init(
      roots: [String], latency: Duration, continuation: AsyncStream<FileChangeSignal>.Continuation
    ) {
      self.roots = roots
      self.latency = latency
      self.continuation = continuation
      stopEvent = CreateEventW(nil, true, false, nil)
      nextLook = clock.now
    }

    func start() {
      guard !roots.isEmpty, stopEvent != nil else { return }
      let thread = Thread { [self] in run() }
      thread.name = "com.hadrienl.VibeManager.directoryChanges"
      thread.qualityOfService = .utility
      thread.start()
    }

    func stop() {
      if let stopEvent { _ = SetEvent(stopEvent) }
    }

    /// Once the thread is done with it and nobody can call `stop` any more.
    deinit {
      if let stopEvent { CloseHandle(stopEvent) }
    }

    private func run() {
      defer {
        for folder in open { folder.close() }
        open = []
      }
      for root in roots { watch(root, announce: false) }
      nextLook = clock.now + lookInterval

      while true {
        let handles: [HANDLE?] = [stopEvent] + open.map { Optional($0.event) }
        let result = handles.withUnsafeBufferPointer {
          WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, timeout())
        }
        // `WAIT_OBJECT_0` is 0 and `WAIT_FAILED` all ones; Swift imports neither macro.
        if result == 0 || result == DWORD.max { return }
        // Every folder whose read completed, not only the first: `WaitForMultipleObjects` names the
        // lowest, and a busy folder would otherwise keep the others waiting until they overflow.
        for folder in open where WaitForSingleObject(folder.event, 0) == 0 { completed(folder) }
        let now = clock.now
        if now >= nextLook {
          // A watched folder renamed says nothing through its own handle, which follows it: its
          // path is looked at, as FSEvents' `WatchRoot` would say it moved.
          for folder in open where !Self.isFolder(folder.root) { lost(folder, at: now) }
          for root in missing { watch(root, announce: true) }
          nextLook = now + lookInterval
        }
        if let due = batch.deadline(latency: latency), clock.now >= due {
          for signal in batch.take(at: clock.now) { continuation.yield(signal) }
        }
      }
    }

    /// Milliseconds until something is due, `INFINITE` for nothing.
    private func timeout() -> DWORD {
      var deadlines: [ContinuousClock.Instant] = []
      if let due = batch.deadline(latency: latency) { deadlines.append(due) }
      if !open.isEmpty || !missing.isEmpty { deadlines.append(nextLook) }
      guard let first = deadlines.min() else { return INFINITE }
      let left = (first - clock.now).components
      let milliseconds = left.seconds * 1000 + left.attoseconds / 1_000_000_000_000_000
      return milliseconds <= 0 ? 0 : DWORD(clamping: milliseconds + 1)
    }

    private func watch(_ root: String, announce: Bool) {
      let opened = Self.isFolder(root) ? OpenFolder(root: root) : nil
      guard let folder = opened, folder.read() else {
        // A folder Windows cannot watch, on a share without change notifications, is closed and
        // looked for again: nothing stays open from one attempt to the next.
        opened?.close()
        if !missing.contains(root) { missing.append(root) }
        return
      }
      missing.removeAll { $0 == root }
      open.append(folder)
      if announce { batch.rootChanged(root, at: clock.now) }
    }

    private func completed(_ folder: OpenFolder) {
      let now = clock.now
      var transferred: DWORD = 0
      let succeeded = GetOverlappedResult(folder.handle, folder.overlapped, &transferred, false)
      folder.reading = false
      if succeeded, transferred > 0 {
        for name in Self.names(in: folder.buffer, count: Int(transferred)) {
          batch.change(folder.root + "\\" + name, at: now)
        }
      } else if succeeded || GetLastError() == DWORD(ERROR_NOTIFY_ENUM_DIR) {
        // The system's buffer overflowed: what changed is not known.
        batch.mustRescan(at: now)
      }
      guard Self.isFolder(folder.root), folder.read() else {
        lost(folder, at: now)
        return
      }
    }

    /// FSEvents' `RootChanged`: the folder itself was moved or deleted. It is looked for again.
    private func lost(_ folder: OpenFolder, at now: ContinuousClock.Instant) {
      open.removeAll { $0 === folder }
      folder.close()
      batch.rootChanged(folder.root, at: now)
      if !missing.contains(folder.root) { missing.append(folder.root) }
      nextLook = now + lookInterval
    }

    /// The relative names of a `FILE_NOTIFY_INFORMATION` chain.
    static func names(in buffer: UnsafeMutableRawPointer, count: Int) -> [String] {
      var names: [String] = []
      var offset = 0
      while offset + 12 <= count {
        let next = Int(buffer.loadUnaligned(fromByteOffset: offset, as: DWORD.self))
        let length = Int(buffer.loadUnaligned(fromByteOffset: offset + 8, as: DWORD.self))
        if offset + 12 + length <= count {
          let units = (0..<(length / 2)).map {
            buffer.loadUnaligned(fromByteOffset: offset + 12 + $0 * 2, as: UInt16.self)
          }
          names.append(String(decoding: units, as: UTF16.self))
        }
        guard next > 0 else { break }
        offset += next
      }
      return names
    }

    private static func isFolder(_ path: String) -> Bool {
      let attributes = path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
      // `INVALID_FILE_ATTRIBUTES`, all ones.
      return attributes != DWORD.max
        && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
    }
  }
#endif
