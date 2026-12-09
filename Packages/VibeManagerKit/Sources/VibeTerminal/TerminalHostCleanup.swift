import Foundation

/// The runtime directories of `$TMPDIR/vibe-manager`, one per data directory, and what to do with
/// the ones nobody lives in any more (#437). An application, a test run or a throwaway copy each
/// leaves one behind when it stops; nothing else ever removed them.
extension TerminalHostLocation {
  /// Held by the application for as long as it runs: the kernel lets go of it when the process
  /// ends, however it ends, so a locked file means a live owner and an unlocked one never lies
  /// the way a recorded process number could.
  var ownerLockPath: String {
    directory.appendingPathComponent("owner.lock").path
  }

  private static let claims = OwnerClaims()

  /// Declares this process the owner of the directory, for the rest of its life.
  @discardableResult
  public func claim() -> Bool {
    guard (try? prepare()) != nil else { return false }
    return Self.claims.withLock { claims in
      if claims[directory.path] != nil { return true }
      guard let lock = RuntimeFileLock.open(ownerLockPath) else { return false }
      guard lock.tryLock() else {
        lock.close()
        return false
      }
      claims[directory.path] = lock
      return true
    }
  }
}

/// The owner locks this process holds, one per directory, for the rest of its life.
private final class OwnerClaims: @unchecked Sendable {
  private let lock = NSLock()
  private var claims: [String: RuntimeFileLock] = [:]

  func withLock<Result>(_ body: (inout [String: RuntimeFileLock]) -> Result) -> Result {
    lock.withLock { body(&claims) }
  }
}

public enum TerminalHostCleanup {
  /// A directory touched more recently than this is left alone: its owner may be between creating
  /// it and taking its locks.
  public static let gracePeriod: TimeInterval = 3600

  /// Removes the directories of `root` that no live process owns, and returns their names. The
  /// `keeping` directory — the caller's own — and anything that is not a directory are never
  /// touched.
  @discardableResult
  public static func removeAbandoned(
    in root: URL, keeping: URL? = nil, now: Date = Date(),
    gracePeriod: TimeInterval = TerminalHostCleanup.gracePeriod
  ) -> [String] {
    let manager = FileManager.default
    guard
      let names = try? manager.contentsOfDirectory(atPath: root.path)
    else { return [] }
    let kept = keeping?.standardizedFileURL.path
    var removed: [String] = []
    for name in names {
      let url = root.appendingPathComponent(name, isDirectory: true)
      guard url.standardizedFileURL.path != kept,
        let attributes = try? manager.attributesOfItem(atPath: url.path),
        attributes[.type] as? FileAttributeType == .typeDirectory,
        let modified = attributes[.modificationDate] as? Date,
        now.timeIntervalSince(modified) > gracePeriod,
        !hasLiveOwner(url)
      else { continue }
      if (try? manager.removeItem(at: url)) != nil { removed.append(name) }
    }
    return removed
  }

  /// Whether a host or an application lives in `directory`.
  static func hasLiveOwner(_ directory: URL) -> Bool {
    // Taken and let go at once when nobody holds it; a host starting at that very moment waits
    // for it (`TerminalHost.run`).
    for lock in ["host.lock", "owner.lock"]
    where RuntimeFileLock.isHeld(at: directory.appendingPathComponent(lock).path) {
      return true
    }
    #if !os(Windows)
      let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
      // The sockets of applications that predate `owner.lock`, and of the companion's link.
      for entry in entries where entry.hasSuffix(".sock") {
        if let descriptor = UnixSocket.connect(to: directory.appendingPathComponent(entry).path) {
          UnixSocket.close(descriptor)
          return true
        }
      }
    #endif
    return false
  }
}
