#if os(Linux)
  import Foundation
  import Glibc

  /// A file of `/proc`, whole, read to its end: its size is reported as zero.
  ///
  /// Never through Foundation for a file that may reach 4096 bytes: `FileManager.contents(atPath:)`
  /// and `String(contentsOfFile:)` of Swift 6.4.0 to 6.4.3 then give more bytes than they read, past
  /// the end of their own memory, and the process can stop on them (#850).
  ///
  /// `ProcFileSystem` reads them the same way in `VibeProcess`, which this module does not link.
  public enum ProcFile {
    /// `nil` when it cannot be read, its process gone or another user's.
    public static func contents(of path: String) -> [UInt8]? {
      let descriptor = open(path, O_RDONLY | O_CLOEXEC)
      guard descriptor >= 0 else { return nil }
      defer { _ = close(descriptor) }
      var contents: [UInt8] = []
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
          contents += buffer[0..<count]
        } else if count == 0 {
          return contents
        } else if errno != EINTR {
          return nil
        }
      }
    }

    /// The same, as text.
    public static func text(of path: String) -> String? {
      contents(of: path).map { String(decoding: $0, as: UTF8.self) }
    }
  }
#endif
