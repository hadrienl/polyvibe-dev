import Foundation

/// The one application allowed on a data directory (#436).
///
/// Two applications on the same data folder share its runtime directory: the second takes the web
/// view's socket from the first, and talks to the first one's terminal host. The lock is taken
/// before anything is composed, so the second leaves without touching either. The kernel lets go
/// of it when its holder dies: a crash leaves no lock behind.
public final class ApplicationInstanceLock: Sendable {
  public enum Outcome: Sendable {
    case acquired(ApplicationInstanceLock)
    /// Another application holds it: its process, when it said which one.
    case held(by: Int32?)
  }

  /// Seen by the tests, which hand a copy of its descriptor to a child.
  let lock: RuntimeFileLock

  private init(lock: RuntimeFileLock) {
    self.lock = lock
  }

  /// Let go of before it is closed: a `flock` lasts as long as any copy of its descriptor, and a
  /// child being started at this instant has one until its `exec`, `O_CLOEXEC` or not (#869).
  deinit {
    lock.unlock()
    lock.close()
  }

  /// Takes the lock of `location`, or says who holds it. `nil` when it could not be checked — a
  /// directory that cannot be made, a file that cannot be opened: the launch goes on regardless.
  public static func acquire(at location: TerminalHostLocation) -> Outcome? {
    guard (try? location.prepare()) != nil else { return nil }
    guard let lock = RuntimeFileLock.open(location.instanceLockPath) else { return nil }
    guard lock.tryLock() else {
      let holder = lock.read(limit: 16).flatMap { Int32($0) }
      lock.close()
      return .held(by: holder)
    }
    lock.write(String(currentProcessIdentifier))
    return .acquired(ApplicationInstanceLock(lock: lock))
  }
}

extension TerminalHostLocation {
  var instanceLockPath: String {
    directory.appendingPathComponent("app.lock").path
  }
}
