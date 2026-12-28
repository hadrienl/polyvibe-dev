import Foundation

/// The messages to one phone, written one after the other in the order they were given (#919).
///
/// A write per task would leave the order to the scheduler: a conversation could reach the phone
/// after a newer one of the same session, and stay shown. Over a relay each write takes a round
/// trip, and conversations a working agent changes several times a second pile up behind it: a
/// message still waiting that a newer one replaces whole — the same key — gives its place to the
/// newer one, so that what was sent after it still comes after: the list holding a session
/// created before the answer that names it (#697).
public final class RemoteOutbox<Message: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private let key: @Sendable (Message) -> String?
  private let write: @Sendable (Message) async -> Void
  /// Only touched under `lock`.
  private var waiting: [Message] = []
  private var isWriting = false
  private var isClosed = false

  /// `write` is called for each message, never two at once. `key` says what a message replaces
  /// whole: `nil` for one that replaces nothing.
  public init(
    key: @escaping @Sendable (Message) -> String?,
    write: @escaping @Sendable (Message) async -> Void
  ) {
    self.key = key
    self.write = write
  }

  /// Queues a message and returns at once.
  public func enqueue(_ message: Message) {
    let key = self.key
    let starts = lock.withLock { () -> Bool in
      guard !isClosed else { return false }
      if let replaced = key(message), let index = waiting.firstIndex(where: { key($0) == replaced })
      {
        waiting[index] = message
      } else {
        waiting.append(message)
      }
      guard !isWriting else { return false }
      isWriting = true
      return true
    }
    if starts { Task { await self.drain() } }
  }

  /// What is not written yet is dropped, and nothing more is.
  public func close() {
    lock.withLock {
      isClosed = true
      waiting = []
    }
  }

  /// How many messages wait, the one being written left out: for tests.
  public var waitingCount: Int { lock.withLock { waiting.count } }

  private func drain() async {
    while let message = next() {
      await write(message)
    }
  }

  private func next() -> Message? {
    lock.withLock {
      guard !isClosed, !waiting.isEmpty else {
        isWriting = false
        return nil
      }
      return waiting.removeFirst()
    }
  }
}

extension RemoteMessage {
  /// What a message to a phone replaces whole while it waits to be written (#919): a conversation
  /// the newer one of its session, the sessions the newer list. `nil` for any other.
  public var replacementKey: String? {
    switch self {
    case .conversation(let conversation): "conversation:\(conversation.sessionID)"
    case .sessions: "sessions"
    default: nil
    }
  }
}
