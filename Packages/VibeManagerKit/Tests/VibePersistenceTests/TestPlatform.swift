import Foundation
import VibeProcess

#if canImport(Glibc)
  import Glibc
#endif

/// What the platform the tests run on can show (#488).
enum TestPlatform {
  /// Whether files have POSIX modes: not on Windows, where the data folder's access list, inherited,
  /// does what `0600` and `0700` do on the Mac and Linux (`DataDirectoryPermissions`).
  static let hasModes: Bool = {
    #if os(Windows)
      return false
    #else
      return true
    #endif
  }()

  /// Whether taking a file's mode away refuses it to this process: not on Windows, which has no
  /// modes, nor for root, whom no mode refuses — a Linux container runs its tests as root.
  static let modesRefuseThisProcess: Bool = {
    #if os(Windows)
      return false
    #else
      return geteuid() != 0
    #endif
  }()
}

/// The system's own reader of zip archives, to check what the application writes against: `unzip`
/// on the Mac and Linux, and on Windows the `tar` it ships since Windows 10 1803, libarchive's
/// `bsdtar`, which reads zip archives (#488).
enum SystemZip {
  #if os(Windows)
    private static let tar =
      (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
      + #"\System32\tar.exe"#
    private static let environment = ProcessInfo.processInfo.environment.filter {
      $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame
    }
  #endif

  /// Every member read and checked against its CRC; exits 0 when all are sound.
  static func test(_ archive: URL) -> BoundedProcessRequest {
    #if os(Windows)
      request(tar, ["-xOf", native(archive)])
    #else
      request("/usr/bin/unzip", ["-t", archive.path])
    #endif
  }

  /// The members' names, one per line.
  static func list(_ archive: URL) -> BoundedProcessRequest {
    #if os(Windows)
      request(tar, ["-tf", native(archive)])
    #else
      request("/usr/bin/unzip", ["-Z1", archive.path])
    #endif
  }

  /// The member `name`, on the standard output.
  static func extract(_ name: String, from archive: URL) -> BoundedProcessRequest {
    #if os(Windows)
      request(tar, ["-xOf", native(archive), name])
    #else
      request("/usr/bin/unzip", ["-p", archive.path, name])
    #endif
  }

  private static func request(_ executable: String, _ arguments: [String])
    -> BoundedProcessRequest
  {
    #if os(Windows)
      BoundedProcessRequest(
        executablePath: executable, arguments: arguments, environment: environment,
        timeout: .seconds(20))
    #else
      BoundedProcessRequest(
        executablePath: executable, arguments: arguments, environment: [:], timeout: .seconds(20))
    #endif
  }

  #if os(Windows)
    private static func native(_ url: URL) -> String {
      url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }
  #endif
}
