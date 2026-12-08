import Foundation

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
enum PlatformFiles {
  /// Puts `temporary` in the place of `destination`, whether it exists yet or not: a crash leaves
  /// one or the other.
  static func replace(_ destination: URL, with temporary: URL) throws {
    #if os(Windows)
      // `ReplaceFileW` keeps the destination's security descriptor, as the Mac keeps its mode. It
      // refuses a destination someone holds open without sharing its deletion; `MoveFileExW` is
      // tried then, which replaces the name as `rename` does.
      let replaced = withWidePath(destination) { target in
        withWidePath(temporary) { source in
          ReplaceFileW(target, source, nil, DWORD(REPLACEFILE_IGNORE_MERGE_ERRORS), nil, nil)
        }
      }
      if !replaced, !rename(temporary.path, to: destination.path) {
        throw CocoaError(
          .fileWriteUnknown,
          userInfo: [
            NSFilePathErrorKey: destination.path,
            NSUnderlyingErrorKey: NSError(domain: "Win32", code: Int(GetLastError())),
          ])
      }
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

  /// Gives `source` the name `destination`, replacing whatever had it. `false` when it failed.
  static func rename(_ source: String, to destination: String) -> Bool {
    #if os(Windows)
      // `MoveFileExW`, replacing the destination and returning only once the move is on disk.
      return withWidePath(URL(fileURLWithPath: source)) { from in
        withWidePath(URL(fileURLWithPath: destination)) { to in
          MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        }
      }
    #elseif canImport(Darwin)
      return Darwin.rename(source, destination) == 0
    #else
      return Glibc.rename(source, destination) == 0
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
