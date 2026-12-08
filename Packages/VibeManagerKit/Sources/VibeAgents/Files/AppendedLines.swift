import Foundation
import VibeApplication

#if os(Windows)
  import WinSDK
#endif

/// Follows the lines appended to one file, woken by the file's own `vnode` events: an idle file
/// costs a descriptor and nothing else, and a line is handed out as soon as it is written.
///
/// The file may not exist yet — a Claude Code transcript is only written at the first exchange —
/// in which case its folder is watched until it appears. A file cut short or replaced (another
/// inode) is read again from its beginning. Reading goes by blocks of `blockSize`, so that a long
/// catch-up, after the Mac slept, never holds more than a block and the incomplete line.
/// Follows a file an agent appends to, line by line: only whole lines, from where the reading
/// started, and from the beginning again when the file was replaced or cut short. It wakes when the
/// file, or the folder it will appear in, changes, never on a clock but for a long safety net.
struct AppendedLines: Sendable {
  enum Start: Sendable {
    /// What the file holds already belongs to the past.
    case end
    case beginning
    /// From this offset, what was before having been read otherwise.
    case offset(UInt64)
  }

  /// What a `vnode` source was just armed on.
  enum Watching: Sendable {
    case file
    case folder
  }

  static let blockSize = 1024 * 1024

  let file: URL
  let start: Start
  /// When not empty, only the lines that hold one of these bytes are handed out: the others are
  /// never decoded by the readers, who look for these very words first.
  var needles: [Data] = []
  /// The wait under a watched file or folder, should an event be lost.
  var safetyNet: Duration = FileWatching.safetyNet
  /// Only while neither the file nor its folder can be watched: the first pace for 30 s, then
  /// twice as slow for every further 30 s, up to the upper bound.
  var absentRetry: ClosedRange<Duration> = .milliseconds(500)...(.seconds(30))
  /// Told each time a `vnode` source is armed — what a test waits for before writing.
  var onWatching: (@Sendable (Watching) -> Void)?

  init(file: URL, start: Start, needles: [Data] = []) {
    self.file = file
    self.start = start
    self.needles = needles
  }

  func lines() -> AsyncStream<Data> {
    let follower = self
    return AsyncStream { continuation in
      let task = Task.detached(priority: .utility) {
        await follower.follow { continuation.yield($0) }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func follow(_ yield: (Data) -> Void) async {
    let wake = WakeSignal()
    var watcher: FileWatcher?
    var watching: Watching?
    var splitter = LineSplitter()
    var inode: UInt64?
    var offset: UInt64
    switch start {
    case .end: offset = Self.size(of: file) ?? 0
    case .beginning: offset = 0
    case .offset(let value): offset = value
    }
    var absentSince: ContinuousClock.Instant?
    var folder: String?

    while !Task.isCancelled {
      let descriptor = Self.openForReading(file.path)
      guard descriptor >= 0 else {
        // Watches the nearest folder that exists: the file's own, or an ancestor until the missing
        // folders appear. Armed again whenever that folder changes or is replaced, then `open` is
        // tried once more, for a file created before the source was armed would send no event.
        if let nearest = Self.nearestFolder(above: file),
          watching != .folder || folder != nearest.path
            || (watcher?.inode != nil && watcher?.inode != nearest.inode)
        {
          watcher = FileWatcher(path: nearest.path, wake: wake)
          watching = watcher == nil ? nil : .folder
          folder = watching == .folder ? nearest.path : nil
          if watching == .folder {
            onWatching?(.folder)
            continue
          }
        }
        if watching == .folder {
          await wake.wait(timeout: safetyNet)
        } else {
          let since = absentSince ?? .now
          absentSince = since
          try? await Task.sleep(for: absentInterval(after: .now - since))
        }
        continue
      }
      absentSince = nil
      guard let found = Self.identity(of: descriptor) else {
        close(descriptor)
        continue
      }
      let identifier = found.identifier
      let size = found.size
      if let inode, inode != identifier || size < offset {
        offset = 0
        splitter.reset()
      } else if inode == nil, size < offset {
        offset = 0
      }
      inode = identifier
      // Armed before the size is taken: whatever is written while the file is read wakes the next
      // wait. A source just armed makes the file be looked at once more, for what was written
      // between `fstat` and the arming — the line of a file created empty, then written — would
      // send no event and wait for the safety net.
      if watching != .file || watcher?.inode != identifier {
        watcher = FileWatcher(path: file.path, wake: wake)
        watching = watcher == nil ? nil : .file
        folder = nil
        if watching == .file {
          onWatching?(.file)
          close(descriptor)
          continue
        }
      }

      var read = 0
      var handed = 0
      while offset < size, !Task.isCancelled {
        var block = Data(count: Int(min(UInt64(Self.blockSize), size - offset)))
        let count = block.withUnsafeMutableBytes {
          Self.read(descriptor, into: $0, at: offset)
        }
        guard count > 0 else { break }
        if count < block.count { block.removeSubrange(count...) }
        offset += UInt64(count)
        read += count
        splitter.append(block) { line in
          guard needles.isEmpty || LineSplitter.contains(line, anyOf: needles) else { return }
          handed += 1
          yield(line)
        }
      }
      close(descriptor)
      #if canImport(os)
        Signposts.signposter.emitEvent("agents.appendedLines", "\(read) bytes, \(handed) lines")
      #else
        Signposts.event("agents.appendedLines")
      #endif

      if watching == .file {
        await wake.wait(timeout: safetyNet)
      } else {
        try? await Task.sleep(for: absentRetry.lowerBound)
      }
    }
    watcher?.cancel()
  }

  func absentInterval(after elapsed: Duration) -> Duration {
    let period = Duration.seconds(30)
    guard elapsed >= period else { return absentRetry.lowerBound }
    let periods = min(Int(elapsed / period), 16)
    return min(absentRetry.lowerBound * (1 << periods), absentRetry.upperBound)
  }

  /// The closest folder above `file` that exists, with its inode.
  static func nearestFolder(above file: URL) -> (path: String, inode: UInt64)? {
    var folder = file.deletingLastPathComponent()
    while true {
      #if os(Windows)
        // No source is armed on a folder there: its identity is never asked.
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder),
          isFolder.boolValue
        {
          return (folder.path, 0)
        }
      #else
        var status = stat()
        if stat(folder.path, &status) == 0, Int(status.st_mode) & Int(S_IFMT) == Int(S_IFDIR) {
          return (folder.path, UInt64(status.st_ino))
        }
      #endif
      let parent = folder.deletingLastPathComponent()
      guard parent.path != folder.path, !folder.path.isEmpty, folder.path != "/" else { return nil }
      folder = parent
    }
  }

  /// A descriptor that a launched agent does not inherit, read as bytes.
  static func openForReading(_ path: String) -> Int32 {
    #if os(Windows)
      // Opened by its UTF-16 name, a home such as `C:\Users\Hélène` being no narrow path; shared
      // for deletion and renaming, so that the agent may replace its file while it is read; not
      // inherited. Then a C runtime descriptor in binary, or CRLF would turn into LF and offsets
      // would drift (#487).
      let handle = path.withCString(encodedAs: UTF16.self) {
        CreateFileW(
          $0, GENERIC_READ, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
          DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return -1 }
      let descriptor = _open_osfhandle(Int(bitPattern: handle), _O_RDONLY | _O_BINARY)
      if descriptor < 0 { CloseHandle(handle) }
      return descriptor
    #else
      return open(path, O_RDONLY | O_CLOEXEC)
    #endif
  }

  /// Up to `buffer.count` bytes at `offset`; 0 at the end, negative on failure.
  static func read(
    _ descriptor: Int32, into buffer: UnsafeMutableRawBufferPointer, at offset: UInt64
  )
    -> Int
  {
    #if os(Windows)
      // No `pread` in the C runtime: the descriptor is this follower's own, so seeking it is safe.
      guard _lseeki64(descriptor, Int64(offset), SEEK_SET) >= 0 else { return -1 }
      return Int(_read(descriptor, buffer.baseAddress, UInt32(buffer.count)))
    #else
      return pread(descriptor, buffer.baseAddress, buffer.count, off_t(offset))
    #endif
  }

  /// What tells the open file from another under its name, and its size.
  static func identity(of descriptor: Int32) -> (identifier: UInt64, size: UInt64)? {
    #if os(Windows)
      // `st_ino` is 0 there: the file's index on its volume, and its size on 64 bits.
      guard let handle = HANDLE(bitPattern: _get_osfhandle(descriptor)) else { return nil }
      var information = BY_HANDLE_FILE_INFORMATION()
      guard GetFileInformationByHandle(handle, &information) else { return nil }
      return (
        UInt64(information.nFileIndexHigh) << 32 | UInt64(information.nFileIndexLow),
        UInt64(information.nFileSizeHigh) << 32 | UInt64(information.nFileSizeLow)
      )
    #else
      var status = stat()
      guard fstat(descriptor, &status) == 0 else { return nil }
      return (UInt64(status.st_ino), UInt64(max(status.st_size, 0)))
    #endif
  }

  static func size(of url: URL) -> UInt64? {
    #if os(Windows)
      let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
      return (attributes?[.size] as? NSNumber)?.uint64Value
    #else
      var status = stat()
      guard stat(url.path, &status) == 0 else { return nil }
      return UInt64(max(status.st_size, 0))
    #endif
  }
}
