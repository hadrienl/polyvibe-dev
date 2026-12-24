import Foundation
import VibeApplication

#if canImport(Darwin)
  import Darwin
#elseif os(Windows)
  import WinSDK
#else
  import Glibc
#endif

/// The few file operations whose system call differs between the Mac, Linux and Windows (#488).
///
/// The Mac keeps the calls the stores always made; Linux and Windows get the ones that do the same
/// there. swift-corelibs-foundation does not implement `replaceItemAt` on Windows, and only
/// replaces a file that exists on Linux; the C runtime's `rename` refuses to replace a file that
/// exists on Windows.
package enum PlatformFiles {
  /// Puts `temporary` in the place of `destination`, whether it exists yet or not: a crash leaves
  /// one or the other.
  static func replace(_ destination: URL, with temporary: URL) throws {
    #if os(Windows)
      // `ReplaceFileW` keeps the destination's security descriptor, as the Mac keeps its mode. It
      // refuses a destination someone holds open without sharing its deletion; `MoveFileExW` is
      // tried then, which replaces the name as `rename` does.
      // Both again when another program holds one of the two a moment (#855).
      let error = FileReplacement.retrying {
        withWidePath(destination) { target in
          withWidePath(temporary) { source in
            if ReplaceFileW(target, source, nil, DWORD(REPLACEFILE_IGNORE_MERGE_ERRORS), nil, nil) {
              return 0
            }
            return moveError(source, target)
          }
        }
      }
      if error != 0 { throw windowsError(error, writing: destination) }
    #elseif canImport(Darwin)
      _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
    #else
      // swift-corelibs-foundation's `replaceItemAt` only replaces a file that exists (#487):
      // `rename` does both, atomically, as the Mac's call does.
      guard rename(temporary.path, to: destination.path) else {
        throw CocoaError(
          .fileWriteUnknown,
          userInfo: [
            NSFilePathErrorKey: destination.path,
            NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO),
          ])
      }
    #endif
  }

  /// Gives a temporary file its name, which nothing has yet. On Windows, asked again when another
  /// program holds the file a moment (#855).
  static func move(_ temporary: URL, to destination: URL) throws {
    #if os(Windows)
      let error = FileReplacement.retrying {
        withWidePath(temporary) { source in
          withWidePath(destination) { target in moveError(source, target) }
        }
      }
      if error != 0 { throw windowsError(error, writing: destination) }
    #else
      try FileManager.default.moveItem(at: temporary, to: destination)
    #endif
  }

  #if os(Windows)
    /// `MoveFileExW`, replacing the destination and returning only once the move is on disk: 0, or
    /// Windows' code.
    private static func moveError(
      _ source: UnsafePointer<WCHAR>, _ destination: UnsafePointer<WCHAR>
    ) -> DWORD {
      MoveFileExW(source, destination, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        ? 0 : GetLastError()
    }

    private static func windowsError(_ code: DWORD, writing destination: URL) -> CocoaError {
      CocoaError(
        .fileWriteUnknown,
        userInfo: [
          NSFilePathErrorKey: destination.path,
          NSUnderlyingErrorKey: NSError(domain: "Win32", code: Int(code)),
        ])
    }
  #endif

  /// Gives `source` the name `destination`, replacing whatever had it. `false` when it failed.
  /// With `waits`, Windows is asked again when another program holds the file a moment (#855): not
  /// for the main thread, nor for the log, whose every line would wait.
  static func rename(_ source: String, to destination: String, waits: Bool = false) -> Bool {
    #if os(Windows)
      return withWidePath(URL(fileURLWithPath: source)) { from in
        withWidePath(URL(fileURLWithPath: destination)) { to in
          FileReplacement.retrying(attempts: waits ? FileReplacement.longAttempts : 1) {
            moveError(from, to)
          } == 0
        }
      }
    #elseif canImport(Darwin)
      return Darwin.rename(source, destination) == 0
    #else
      return Glibc.rename(source, destination) == 0
    #endif
  }

  /// Gives the folder `source` the name `destination`, which nothing has (#510). On Windows a file
  /// of the folder held open — an antivirus reading what was just written — refuses it a moment.
  package static func moveFolder(_ source: URL, to destination: URL) throws {
    #if os(Windows)
      var failure: (any Error)?
      _ = FileReplacement.retrying {
        do {
          try FileManager.default.moveItem(at: source, to: destination)
          failure = nil
          return 0
        } catch {
          failure = error
          let mayPass =
            FileManager.default.fileExists(atPath: source.path)
            && !FileManager.default.fileExists(atPath: destination.path)
          return DWORD(mayPass ? ERROR_SHARING_VIOLATION : ERROR_ALREADY_EXISTS)
        }
      }
      if let failure { throw failure }
    #else
      try FileManager.default.moveItem(at: source, to: destination)
    #endif
  }

  /// What tells a file or a folder apart from the one that had its name before (#510): its inode —
  /// its index on an NTFS volume — and when it last changed, in nanoseconds. A link is not
  /// followed.
  package static func identity(ofItemAtPath path: String) -> (id: UInt64, modified: Int64)? {
    #if os(Windows)
      let handle = withWidePath(URL(fileURLWithPath: path)) { path in
        CreateFileW(
          path, DWORD(FILE_READ_ATTRIBUTES),
          DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
          DWORD(FILE_FLAG_BACKUP_SEMANTICS) | DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
      }
      guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
      defer { CloseHandle(handle) }
      var info = BY_HANDLE_FILE_INFORMATION()
      guard GetFileInformationByHandle(handle, &info) else { return nil }
      let ticks =
        Int64(info.ftLastWriteTime.dwHighDateTime) << 32
        | Int64(info.ftLastWriteTime.dwLowDateTime)
      // Hundreds of nanoseconds since 1601, counted from 1970 to fit in nanoseconds.
      return (
        UInt64(info.nFileIndexHigh) << 32 | UInt64(info.nFileIndexLow),
        (ticks - 116_444_736_000_000_000) * 100
      )
    #else
      var info = stat()
      guard lstat(path, &info) == 0 else { return nil }
      #if canImport(Darwin)
        let modified = info.st_mtimespec
      #else
        let modified = info.st_mtim
      #endif
      return (
        UInt64(info.st_ino), Int64(modified.tv_sec) * 1_000_000_000 + Int64(modified.tv_nsec)
      )
    #endif
  }

  #if os(Windows)
    /// The path as Windows' own APIs take it: its file system representation, in UTF-16.
    static func withWidePath<T>(_ url: URL, _ body: (UnsafePointer<WCHAR>) -> T) -> T {
      let native = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
      return (native ?? url.path).withCString(encodedAs: UTF16.self, body)
    }
  #endif
}
