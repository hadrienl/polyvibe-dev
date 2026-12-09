import Foundation

/// The threads a session starts for the work that blocks (#501): on Linux the wait for its child,
/// on Windows that wait, the read of its output and the write of its input. Outside Apple's
/// platforms libdispatch adds a thread only slowly when its own block (ADR 0047, #485), so each
/// such piece of work has a thread of its own, and the session counts them: once it has ended,
/// none may be left waiting.
final class DedicatedThreads: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  /// The threads started and not yet returned.
  var live: Int {
    lock.withLock { count }
  }

  func start(_ body: @escaping @Sendable () -> Void) {
    lock.withLock { count += 1 }
    let thread = Thread { [self] in
      body()
      lock.withLock { count -= 1 }
    }
    thread.start()
  }
}
