import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

extension URLSession {
  /// Keeps this session for the life of the process on Linux, where letting go of one ends it (#513).
  ///
  /// The recent versions of the system's libcurl — Fedora 43's, not Ubuntu 24.04's — call Foundation
  /// back while it frees a session's connections, and Foundation then uses the object it is
  /// destroying: « _MultiHandle deallocated with non-zero retain count »
  /// (swiftlang/swift-corelibs-foundation#5203, open). Every session made there is kept, invalidated
  /// all the same once it has served: it has then let go of its delegate, and little is left of it.
  /// Nothing elsewhere: the Mac has its own, and Foundation on Windows carries its own curl.
  @discardableResult
  public func keptOnLinux() -> URLSession {
    #if os(Linux)
      KeptSessions.shared.keep(self)
    #endif
    return self
  }
}

#if os(Linux)
  private final class KeptSessions: @unchecked Sendable {
    static let shared = KeptSessions()
    private let lock = NSLock()
    private var sessions: [URLSession] = []

    func keep(_ session: URLSession) {
      lock.withLock { sessions.append(session) }
    }
  }
#endif
