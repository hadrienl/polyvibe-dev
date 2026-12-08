import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

#if os(Windows)
  /// Windows has no `pid_t`: a process identifier is a `DWORD`, which `Foundation.Process` reports
  /// as an `Int32` too (#485).
  public typealias pid_t = Int32
  /// One end of a pipe: a descriptor on the Mac and Linux, a handle on Windows.
  typealias PipeEnd = HANDLE
#else
  /// One end of a pipe: a descriptor on the Mac and Linux, a handle on Windows.
  typealias PipeEnd = Int32
#endif

/// A child that was launched and registered with `ChildProcessGroupGuard`, not yet waited for.
struct SpawnedChild: @unchecked Sendable {
  let processIdentifier: pid_t
  #if os(Windows)
    /// Closed once the child has been waited for: until then, its number is not given to another.
    let process: HANDLE
  #endif
}

/// The pipes between the application and its children, the same on every platform.
enum Pipes {
  /// A pipe no child inherits, unless it is given one of its ends.
  static func make() throws -> (read: PipeEnd, write: PipeEnd) {
    #if os(Windows)
      var read: HANDLE?
      var write: HANDLE?
      guard CreatePipe(&read, &write, nil, 0), let read, let write else {
        throw BoundedProcessError.launchFailed(code: Int32(bitPattern: GetLastError()))
      }
      return (read, write)
    #else
      var ends: [Int32] = [-1, -1]
      guard pipe(&ends) == 0 else { throw BoundedProcessError.launchFailed(code: errno) }
      for end in ends {
        _ = fcntl(end, F_SETFD, FD_CLOEXEC)
      }
      return (ends[0], ends[1])
    #endif
  }

  /// `count` pipes, or none: a pipe that cannot be made closes those already made.
  static func make(_ count: Int) throws -> [(read: PipeEnd, write: PipeEnd)] {
    var pipes: [(read: PipeEnd, write: PipeEnd)] = []
    do {
      for _ in 0..<count {
        pipes.append(try make())
      }
    } catch {
      close(pipes)
      throw error
    }
    return pipes
  }

  static func close(_ pipes: [(read: PipeEnd, write: PipeEnd)]) {
    for pipe in pipes {
      closeEnd(pipe.read)
      closeEnd(pipe.write)
    }
  }

  static func closeEnd(_ end: PipeEnd) {
    #if os(Windows)
      _ = CloseHandle(end)
    #elseif canImport(Darwin)
      _ = Darwin.close(end)
    #else
      _ = Glibc.close(end)
    #endif
  }

  /// Writes what it can of `count` bytes: how many, or `nil` once the reader is gone or the write
  /// failed.
  static func writeSome(_ end: PipeEnd, _ bytes: UnsafeRawPointer, _ count: Int) -> Int? {
    #if os(Windows)
      var written: DWORD = 0
      guard WriteFile(end, bytes, DWORD(min(count, Int(Int32.max))), &written, nil) else {
        return nil
      }
      return Int(written)
    #else
      while true {
        #if canImport(Darwin)
          let written = Darwin.write(end, bytes, count)
        #else
          let written = Glibc.write(end, bytes, count)
        #endif
        if written >= 0 { return written }
        if errno != EINTR { return nil }
      }
    #endif
  }

  /// A write to this end once its reader is gone fails, and never raises `SIGPIPE`, which would
  /// end the application.
  static func preventBrokenPipeSignal(_ end: PipeEnd) {
    #if canImport(Darwin)
      _ = fcntl(end, F_SETNOSIGPIPE, 1)
    #elseif os(Linux)
      // Linux has no such flag on a pipe: `SIGPIPE` is ignored for the whole application, once.
      // Every child gets the default back (`POSIX_SPAWN_SETSIGDEF`).
      _ = ignoreBrokenPipeSignal
    #endif
  }

  #if os(Linux)
    private static let ignoreBrokenPipeSignal: Void = {
      _ = signal(SIGPIPE, SIG_IGN)
    }()
  #endif

  /// A `FileHandle` that owns `end` and closes it.
  static func fileHandle(_ end: PipeEnd) -> FileHandle {
    #if os(Windows)
      // Foundation takes a C runtime descriptor there, which owns the handle from now on.
      FileHandle(fileDescriptor: _open_osfhandle(Int(bitPattern: end), 0), closeOnDealloc: true)
    #else
      FileHandle(fileDescriptor: end, closeOnDealloc: true)
    #endif
  }
}

/// Where the work that blocks runs: a wait for a child, a read or a write on a pipe, a group given
/// its grace period.
enum BlockingWork {
  static func start(
    _ qos: DispatchQoS.QoSClass, _ body: @escaping @Sendable () -> Void
  ) {
    #if canImport(Darwin)
      DispatchQueue.global(qos: qos).async(execute: body)
    #else
      // Outside Apple's platforms, libdispatch keeps a global queue to about one thread per core
      // and adds one only slowly when they block (#485): a command's wait, its reader and its
      // writer would hold one another up, and several commands at once would starve. Each gets a
      // thread of its own.
      let thread = Thread(block: body)
      thread.qualityOfService = qos == .utility ? .utility : .userInitiated
      thread.start()
    #endif
  }
}
