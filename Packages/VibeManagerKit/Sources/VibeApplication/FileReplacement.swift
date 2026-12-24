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
        try replace(destination, with: temporary, attempts: 9) { attempt in
          // 20 ms, doubled up to 320: 1.58 s in all.
          Thread.sleep(forTimeInterval: 0.02 * Double(1 << min(attempt, 4)))
        }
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
        // Replacing the destination, and returning once the move is on disk. A reader or an
        // antivirus holding either file a moment refuses it: tried again a few times.
        var moved = false
        var error = 0
        for attempt in 0..<attempts {
          moved = source.withCString(encodedAs: UTF16.self) { from in
            target.withCString(encodedAs: UTF16.self) { to in
              MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
            }
          }
          error = Int(GetLastError())
          guard !moved, error == Int(ERROR_ACCESS_DENIED) || error == Int(ERROR_SHARING_VIOLATION),
            attempt < attempts - 1
          else { break }
          pause(attempt)
        }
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

  #if !canImport(Darwin)
    private static func nativePath(_ url: URL) -> String? {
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
