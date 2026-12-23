import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif os(Windows)
  import WinSDK
#endif

/// This process's standard input and output, read and written as they are: what a program an agent
/// starts — a hook, the bridge of its tools (#505) — talks through.
///
/// Not `FileHandle`, which raises on a closed pipe: the agent going away is not a crash. On Windows
/// the application is a program without a console, whose C runtime opens no descriptor for them:
/// the handles its parent gave it are used directly.
public enum StandardStreams {
  /// Reads what is there into `buffer`, waiting for some: the count, 0 at the end.
  public static func read(into buffer: UnsafeMutableRawBufferPointer) -> Int {
    #if os(Windows)
      guard let handle = GetStdHandle(STD_INPUT_HANDLE), handle != INVALID_HANDLE_VALUE else {
        return 0
      }
      while true {
        var count: DWORD = 0
        // A pipe whose other end is closed fails with ERROR_BROKEN_PIPE: the end. A write of
        // nothing at the other end reads as nothing, and is not the end.
        guard ReadFile(handle, buffer.baseAddress, DWORD(buffer.count), &count, nil) else {
          return 0
        }
        if count > 0 { return Int(count) }
        if GetFileType(handle) != DWORD(FILE_TYPE_PIPE) { return 0 }
      }
    #else
      while true {
        #if canImport(Darwin)
          let count = Darwin.read(STDIN_FILENO, buffer.baseAddress, buffer.count)
        #else
          let count = Glibc.read(STDIN_FILENO, buffer.baseAddress, buffer.count)
        #endif
        if count < 0, errno == EINTR { continue }
        return max(count, 0)
      }
    #endif
  }

  /// Writes all of `data`; `false` when the other end is gone.
  @discardableResult
  public static func write(_ data: Data) -> Bool {
    data.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        guard let base = buffer.baseAddress else { return false }
        #if os(Windows)
          guard let handle = GetStdHandle(STD_OUTPUT_HANDLE), handle != INVALID_HANDLE_VALUE else {
            return false
          }
          var written: DWORD = 0
          guard WriteFile(handle, base + offset, DWORD(buffer.count - offset), &written, nil),
            written > 0
          else { return false }
          offset += Int(written)
        #else
          #if canImport(Darwin)
            let written = Darwin.write(STDOUT_FILENO, base + offset, buffer.count - offset)
          #else
            let written = Glibc.write(STDOUT_FILENO, base + offset, buffer.count - offset)
          #endif
          if written < 0, errno == EINTR { continue }
          guard written > 0 else { return false }
          offset += written
        #endif
      }
      return true
    }
  }
}
