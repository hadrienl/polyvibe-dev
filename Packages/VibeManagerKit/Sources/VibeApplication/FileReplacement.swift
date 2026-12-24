import Foundation

#if os(Windows)
  import WinSDK
#elseif canImport(Glibc)
  import Glibc
#endif

/// A file written beside its destination, then put in its place (#489, #490).
public enum FileReplacement {
  /// Writes `data` whole or not at all, as `Data.write(options: .atomic)` does, which Windows
  /// refuses outright when another program holds the file just written, if only a moment (#852).
  public static func write(_ data: Data, to destination: URL) throws {
    let temporary = destination.deletingLastPathComponent()
      .appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
    do {
      try data.write(to: temporary)
      try replace(destination, with: temporary)
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
  }

  /// Puts `temporary` in the place of `destination`, whether it exists yet or not: a crash leaves
  /// one or the other. The Mac keeps `replaceItemAt`; swift-corelibs-foundation implements it
  /// nowhere on Windows and only over an existing file on Linux (#489), where a rename does both.
  /// The gateway's files and an endpoint session's settings go through it (#490); VibePersistence's
  /// `PlatformFiles` does the same for the stores (#488).
  /// `pause` is the wait before Windows is asked again; the tests free the file there.
  public static func replace(
    _ destination: URL, with temporary: URL,
    pause: () -> Void = { Thread.sleep(forTimeInterval: 0.02) }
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
        for attempt in 0..<5 {
          moved = source.withCString(encodedAs: UTF16.self) { from in
            target.withCString(encodedAs: UTF16.self) { to in
              MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
            }
          }
          error = Int(GetLastError())
          guard !moved, error == Int(ERROR_ACCESS_DENIED) || error == Int(ERROR_SHARING_VIOLATION),
            attempt < 4
          else { break }
          pause()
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
      url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
    }
  #endif
}
