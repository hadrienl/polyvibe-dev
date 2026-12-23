import Foundation

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The AppImage this application was opened from, as a file that can be replaced (#515).
///
/// Renamed over, never written: the running copy and the terminal host it leaves behind keep the
/// file they opened, whose name alone is gone (ADR 0047, "Packages (#513)").
struct AppImageFile: Sendable {
  private static let prefix = ".polyvibe-update-"

  let path: String
  /// The very file it was when this application opened: another one put there since, by the user, is
  /// theirs.
  private let device: UInt64
  private let number: UInt64

  /// `$APPIMAGE`, when it is this application's: started from the terminal of another one's AppImage,
  /// the `tar.gz` has the other's in its environment.
  static func own(in environment: [String: String], executable: String?) -> String? {
    guard let image = environment["APPIMAGE"], let executable,
      let mount = environment["APPDIR"], mount.hasPrefix("/")
    else { return nil }
    func resolved(_ path: String) -> String {
      URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
    return resolved(executable).hasPrefix(resolved(mount) + "/") ? image : nil
  }

  /// `nil` where there is no AppImage, or none that this user can replace: in `/opt`, on a disk
  /// mounted to be read.
  init?(path: String?) {
    #if os(Windows)
      return nil
    #else
      guard let path, path.hasPrefix("/"), let real = realpath(path, nil) else { return nil }
      defer { free(real) }
      let resolved = String(cString: real)
      let folder = (resolved as NSString).deletingLastPathComponent
      var status = stat()
      guard access(resolved, W_OK) == 0, access(folder, W_OK | X_OK) == 0,
        stat(resolved, &status) == 0
      else { return nil }
      self.path = resolved
      device = UInt64(truncatingIfNeeded: status.st_dev)
      number = UInt64(truncatingIfNeeded: status.st_ino)
    #endif
  }

  private var folder: URL {
    URL(fileURLWithPath: (path as NSString).deletingLastPathComponent, isDirectory: true)
  }

  /// Where the next version is downloaded: beside this one, since only a rename within one disk is
  /// made at once.
  func newStagingFile() -> URL {
    folder.appendingPathComponent(Self.prefix + UUID().uuidString, isDirectory: false)
  }

  /// What a download cut by a crash or a power failure left. Older than a day: another copy of the
  /// application may be downloading now.
  func removeLeftovers(now: Date = Date()) {
    let manager = FileManager.default
    for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
    where name.hasPrefix(Self.prefix) {
      let file = folder.appendingPathComponent(name, isDirectory: false)
      let attributes = try? manager.attributesOfItem(atPath: file.path)
      guard let date = attributes?[.modificationDate] as? Date,
        now.timeIntervalSince(date) > 86_400
      else { continue }
      try? manager.removeItem(at: file)
    }
  }

  /// Whether it can be replaced still, by this application.
  var isReplaceable: Bool {
    #if os(Windows)
      return false
    #else
      var status = stat()
      return stat(path, &status) == 0
        && device == UInt64(truncatingIfNeeded: status.st_dev)
        && number == UInt64(truncatingIfNeeded: status.st_ino)
        && access(folder.path, W_OK | X_OK) == 0
    #endif
  }

  /// Puts `file` in the AppImage's place, at once: whoever opens it finds the old one or the new one,
  /// whole.
  func replace(with file: URL) throws {
    #if !os(Windows)
      guard isReplaceable else { throw CocoaError(.fileWriteUnknown) }
      var status = stat()
      // Executable by whoever could run the one it replaces, and at least by the user.
      let mode = stat(path, &status) == 0 ? status.st_mode & 0o755 : 0o755
      guard chmod(file.path, mode | 0o700) == 0, rename(file.path, path) == 0 else {
        throw CocoaError(.fileWriteUnknown)
      }
      // The rename itself, on the disk before the process ends.
      let descriptor = open(folder.path, O_RDONLY)
      if descriptor >= 0 {
        fsync(descriptor)
        close(descriptor)
      }
    #endif
  }

  /// Opens the AppImage once this process has ended: opened before, it would find the data folder
  /// taken, bring this window forward and leave.
  func openAfterExit(environment: [String: String] = ProcessInfo.processInfo.environment) {
    #if !os(Windows)
      let waiter = Process()
      waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
      waiter.arguments = [
        "-c",
        """
        i=0
        while kill -0 "$1" 2>/dev/null && [ "$i" -lt 150 ]; do sleep 0.2; i=$((i + 1)); done
        exec "$2"
        """,
        "polyvibe-relaunch", String(ProcessInfo.processInfo.processIdentifier), path,
      ]
      // The next image's runtime sets its own; the activation token was this launch's.
      var variables = environment
      for name in [
        "APPDIR", "APPIMAGE", "ARGV0", "OWD", "XDG_ACTIVATION_TOKEN", "DESKTOP_STARTUP_ID",
      ] { variables[name] = nil }
      waiter.environment = variables
      waiter.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
      waiter.standardInput = FileHandle.nullDevice
      try? waiter.run()
    #endif
  }
}
