import Foundation
import VibeDomain

/// Something a coordinator is told about, between two of its turns (#352).
public struct CoordinationEvent: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// The child's agent finished a turn and waits for its next message.
    case turnEnded
    /// The child waits for the user: a permission or a question, as it reads.
    case awaitingUser(String)
    /// The child's agent stopped.
    case stopped
    /// The user moved the child to another column.
    case statusChanged(SessionTaskStatus)
    /// A wake-up the coordinator asked for, with what it wanted to check.
    case wake(String)
    /// The child stopped before the messages kept for it, this many, could be typed.
    case messagesDropped(Int)
    /// The messages kept for the child, this many, are still untyped while it is at rest (#464).
    case messagesStuck(Int, TypingBlock)
  }

  public let childID: SessionID?
  public let childName: String
  public let kind: Kind
  public let date: Date

  public init(childID: SessionID?, childName: String, kind: Kind, date: Date) {
    self.childID = childID
    self.childName = childName
    self.kind = kind
    self.date = date
  }

  public static func wake(_ reason: String, at date: Date) -> Self {
    Self(childID: nil, childName: "", kind: .wake(reason), date: date)
  }

  /// One line of the message, for the agent.
  var line: String {
    let child = childID.map { "“\(childName)” (\($0.rawValue.uuidString))" } ?? ""
    switch kind {
    case .turnEnded:
      return "\(child) finished its turn."
    case .awaitingUser(let what):
      return "\(child) is waiting for the user: \(what). It is the user's to answer."
    case .stopped:
      return "\(child) stopped: its agent is no longer running."
    case .statusChanged(let status):
      return "The user moved \(child) to \(status.rawValue)."
    case .wake(let reason):
      return "Wake-up you asked for: \(reason)"
    case .messagesDropped(let count):
      let messages = count == 1 ? "the message" : "the \(count) messages"
      return "\(child) stopped before \(messages) you sent it could be typed: they were not sent."
    case .messagesStuck(let count, let block):
      let messages =
        count == 1
        ? "The message you sent \(child) is" : "The \(count) messages you sent \(child) are"
      let call = block.needsUser ? " Only the user can clear it: call them if it matters." : ""
      return
        "\(messages) still not typed: \(block.reason).\(call)"
    }
  }
}

/// What Polyvibe adds to an event about a child when it tells it (#690), read when the message
/// is written: what the child last said, and the pull requests it mentioned. It spares the
/// coordinator a `session_read`, a whole turn of its own, to learn what an event is about.
public struct CoordinationEventDetail: Equatable, Sendable {
  /// The child's last message, already bounded and on one line (`CoordinationDigest`).
  public var lastMessage: String?
  public var pullRequests: [String]
  /// The child's conversation was read, and the turn that ended said nothing. Not so when the
  /// conversation could not be read: nothing is known of that turn then.
  public var saidNothing: Bool

  public init(lastMessage: String? = nil, pullRequests: [String] = [], saidNothing: Bool = false) {
    self.lastMessage = lastMessage
    self.pullRequests = pullRequests
    self.saidNothing = saidNothing
  }
}

/// What waits to be told to each coordinator, gathered for a few seconds so that a burst — three
/// children finishing together — reaches it as one message, and one turn (#352).
///
/// Pure: the clock is given, and whether a coordinator can be written to is the caller's to say.
public struct CoordinationInbox: Sendable {
  /// How long after the last event a coordinator's events are delivered.
  public static let quietPeriod: TimeInterval = 3
  /// At most this many events in one message; the rest are counted.
  public static let shownLimit = 20
  /// At most this many characters of children's last messages in one message: past it, an event
  /// is told on its line alone, and `session_read` says the rest.
  static let lastMessagesLimit = 8_000
  /// At most this many pull requests named with one event.
  static let pullRequestsLimit = 3

  private var pending: [SessionID: [CoordinationEvent]] = [:]

  public init() {}

  public var isEmpty: Bool { pending.isEmpty }

  public func events(for coordinator: SessionID) -> [CoordinationEvent] {
    pending[coordinator] ?? []
  }

  /// Adds an event. The same news about the same child, told twice in a row, is told once.
  public mutating func add(_ event: CoordinationEvent, for coordinator: SessionID) {
    var events = pending[coordinator] ?? []
    if let last = events.last(where: { $0.childID == event.childID && event.childID != nil }),
      last.kind == event.kind
    {
      events.removeAll { $0 == last }
    }
    if case .wake = event.kind {
      events.removeAll { if case .wake = $0.kind { true } else { false } }
    }
    events.append(event)
    pending[coordinator] = events
  }

  /// The coordinators whose last event is older than the quiet period.
  public func due(at now: Date) -> [SessionID] {
    pending.compactMap { id, events in
      guard let last = events.map(\.date).max(),
        now.timeIntervalSince(last) >= Self.quietPeriod
      else { return nil }
      return id
    }
  }

  /// Removes the events a coordinator was told; those added while it was being told stay.
  public mutating func remove(_ told: [CoordinationEvent], for coordinator: SessionID) {
    let rest = (pending[coordinator] ?? []).filter { !told.contains($0) }
    pending[coordinator] = rest.isEmpty ? nil : rest
  }

  /// Forgets a coordinator's events: it is gone, or no longer running.
  public mutating func forget(_ coordinator: SessionID) {
    pending[coordinator] = nil
  }

  /// The events worth telling, of those that wait. The end of a turn known to have said nothing,
  /// of a child that works again, is left out: an agent just started is seen at rest for a moment
  /// before its first turn, and told as it stood its coordinator read it to learn nothing. The
  /// end of the turn under way is told in its time. A turn nothing is known of — its conversation
  /// was not read — is told.
  public static func told(
    _ events: [CoordinationEvent], details: [SessionID: CoordinationEventDetail],
    working: Set<SessionID>
  ) -> [CoordinationEvent] {
    events.filter { event in
      guard event.kind == .turnEnded, let id = event.childID, working.contains(id) else {
        return true
      }
      return details[id]?.saidNothing != true
    }
  }

  /// The message a coordinator is sent: marked as Polyvibe's, one line per event. The end of a
  /// child's turn is followed by what `details` holds for that child: what it last said, and its
  /// pull requests, each on a line of its own, set in — once a child, with the last of its turns
  /// told. `compacted` says the application compacted the coordinator's context since it was last
  /// told anything.
  public static func message(
    for events: [CoordinationEvent], details: [SessionID: CoordinationEventDetail] = [:],
    compacted: Bool = false
  ) -> String {
    composed(for: events, details: details, compacted: compacted).text
  }

  /// The message, and how many last messages it holds: fewer than `details` when the budget of
  /// one message was reached.
  public static func composed(
    for events: [CoordinationEvent], details: [SessionID: CoordinationEventDetail] = [:],
    compacted: Bool = false
  ) -> (text: String, lastMessages: Int) {
    let shown = events.prefix(shownLimit)
    var lastTurn: [SessionID: Int] = [:]
    for (index, event) in shown.enumerated() where event.kind == .turnEnded {
      if let id = event.childID { lastTurn[id] = index }
    }
    var lines: [String] = []
    var budget = lastMessagesLimit
    var written = 0
    for (index, event) in shown.enumerated() {
      lines.append("- " + event.line)
      guard event.kind == .turnEnded, let id = event.childID, lastTurn[id] == index,
        let detail = details[id]
      else { continue }
      if let message = detail.lastMessage, message.count <= budget {
        budget -= message.count
        written += 1
        lines.append("  Its last message: " + message)
      }
      if !detail.pullRequests.isEmpty {
        lines.append(
          "  Pull requests: " + detail.pullRequests.prefix(pullRequestsLimit).joined(separator: ", "))
      }
    }
    if events.count > shown.count {
      lines.append("- …and \(events.count - shown.count) more: see sessions_list.")
    }
    if compacted { lines.append("- " + CoordinatorInstructions.compactedLine) }
    let title =
      events.count == 1
      ? CoordinatorInstructions.applicationMark + " 1 event:"
      : CoordinatorInstructions.applicationMark + " \(events.count) events:"
    return (([title] + lines).joined(separator: "\n"), written)
  }
}
