import Foundation

#if os(Windows)
  import WinSDK
#elseif canImport(Glibc)
  import Glibc
#endif

/// A file written beside its destination, then put in its place (#489, #490).
public enum FileReplacement {
  /// Writes `data` whole or not at all. On Windows, `Data.write(options: .atomic)` gives up when
  /// another program holds the file just written, if only a moment (#852): it is put in place by
  /// `replace` there, for a little over a second. Never called on the main thread for that reason.
  public static func write(_ data: Data, to destination: URL) throws {
    #if os(Windows)
      let temporary = destination.deletingLastPathComponent()
        .appendingPathComponent(".\(UUID().uuidString.prefix(8)).tmp", isDirectory: false)
      do {
        try data.write(to: temporary)
        try replace(destination, with: temporary, attempts: longAttempts, pause: longPause)
      } catch {
        try? FileManager.default.removeItem(at: temporary)
        throw error
      }
    #else
      try data.write(to: destination, options: .atomic)
    #endif
  }

  /// Puts `temporary` in the place of `destination`, whether it exists yet or not: a crash leaves
  /// one or the other. The Mac keeps `replaceItemAt`; swift-corelibs-foundation implements it
  /// nowhere on Windows and only over an existing file on Linux (#489), where a rename does both.
  /// The gateway's files and an endpoint session's settings go through it (#490); VibePersistence's
  /// `PlatformFiles` does the same for the stores (#488).
  /// `pause` is the wait before Windows is asked again, given how many times it already waited.
  public static func replace(
    _ destination: URL, with temporary: URL, attempts: Int = 5,
    pause: (Int) -> Void = { _ in Thread.sleep(forTimeInterval: 0.02) }
  ) throws {
    #if canImport(Darwin)
      if FileManager.default.fileExists(atPath: destination.path) {
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
      } else {
        try FileManager.default.moveItem(at: temporary, to: destination)
      }
    #else
      guard let source = nativePath(temporary), let target = nativePath(destination) else {
        throw CocoaError(
          .fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: destination.path])
      }
      #if os(Windows)
        // Replacing the destination, and returning once the move is on disk.
        let error = Int(
          retrying(attempts: attempts, mayWait: { !waitsAreOver }, pause: pause) {
            source.withCString(encodedAs: UTF16.self) { from in
              target.withCString(encodedAs: UTF16.self) { to in
                MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
                  ? 0 : GetLastError()
              }
            }
          })
        let moved = error == 0
      #else
        let moved = rename(source, target) == 0
        let error = Int(errno)
      #endif
      guard moved else {
        try? FileManager.default.removeItem(at: temporary)
        throw CocoaError(
          .fileWriteUnknown,
          userInfo: [
            NSFilePathErrorKey: destination.path,
            NSUnderlyingErrorKey: NSError(domain: "FileReplacement", code: error),
          ])
      }
    #endif
  }

  /// The application quits: all its writes together wait for held files no longer than `duration`,
  /// then each is tried once. One after the other, their waits would outlast the time the
  /// application gives itself to quit, before the terminal host is told to keep the agents running.
  public static func limitWaits(to duration: Duration) {
    #if os(Windows)
      waits.end(after: duration)
    #endif
  }

  /// `operation`, tried again on Windows while it is refused because another program holds a file.
  package static func retryingWhileHeld(_ operation: () throws -> Void) throws {
    #if os(Windows)
      var failure: (any Error)?
      _ = retrying {
        do {
          try operation()
          failure = nil
          return 0
        } catch {
          failure = error
          return DWORD(isHeld(error) ? ERROR_SHARING_VIOLATION : ERROR_GEN_FAILURE)
        }
      }
      if let failure { throw failure }
    #else
      try operation()
    #endif
  }

  /// Whether an error is Windows' refusal of a file another program holds: it may not last.
  package static func isHeld(_ error: any Error) -> Bool {
    #if os(Windows)
      guard case .code(let code)? = DiagnosticValue.win32Code(of: error) else { return false }
      return isHeld(DWORD(bitPattern: code))
    #else
      return false
    #endif
  }

  #if os(Windows)
    package static let longAttempts = 9

    /// 20 ms, doubled up to 320: 1.58 s in all over `longAttempts`. Not for the main thread.
    package static func longPause(_ attempt: Int) {
      Thread.sleep(forTimeInterval: 0.02 * Double(1 << min(attempt, 4)))
    }

    /// The one place where Windows is asked again (#855). A reader or an antivirus holding a file a
    /// moment refuses that it be moved or replaced: `operation`, which gives Windows' code or 0, is
    /// tried until it is done, refused for another reason, or out of attempts. Its last code.
    /// Tried once only where `mayWait` says no: on the main thread, or once the application quits
    /// and its waits are over.
    package static func retrying(
      attempts: Int = longAttempts,
      mayWait: () -> Bool = { !Thread.isMainThread && !waitsAreOver },
      pause: (Int) -> Void = longPause, _ operation: () -> DWORD
    ) -> DWORD {
      var error = operation()
      for attempt in 0..<max(attempts - 1, 0) {
        guard isHeld(error), mayWait() else { break }
        pause(attempt)
        error = operation()
      }
      return error
    }

    private static let waits = Waits()

    package static var waitsAreOver: Bool { waits.areOver }

    /// Until when a held file is waited for, for the whole process.
    private final class Waits: @unchecked Sendable {
      private let lock = NSLock()
      private var end: ContinuousClock.Instant?

      var areOver: Bool { lock.withLock { end.map { ContinuousClock.now >= $0 } ?? false } }

      func end(after duration: Duration) {
        lock.withLock { end = ContinuousClock.now + duration }
      }
    }

    private static func isHeld(_ error: DWORD) -> Bool {
      error == DWORD(ERROR_ACCESS_DENIED) || error == DWORD(ERROR_SHARING_VIOLATION)
    }
  #endif

  #if !canImport(Darwin)
    package static func nativePath(_ url: URL) -> String? {
      let path = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
      #if os(Windows)
        // Past `MAX_PATH`, Windows only takes a drive's path written in full, as Foundation does.
        if let path, path.utf16.count >= Int(MAX_PATH), path.dropFirst().first == ":" {
          return #"\\?\"# + path.replacingOccurrences(of: "/", with: "\\")
        }
      #endif
      return path
    }
  #endif
}
