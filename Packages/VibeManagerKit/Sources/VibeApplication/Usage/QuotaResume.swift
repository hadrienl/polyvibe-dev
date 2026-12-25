import Foundation
import VibeDomain

/// A session stopped at its account's limit, that goes on once the quota is back (#681).
public struct QuotaWait: Hashable, Codable, Sendable {
  public let providerID: String
  /// The windows waited for, by their identifiers: none when the refusal alone said the reset.
  public let windowIDs: [String]
  /// When the windows waited for come back, by what the CLI said.
  public let resetsAt: Date
  /// When the session goes on, a while after the reset: what the user is told.
  public let resumesAt: Date

  public init(providerID: String, windowIDs: [String], resetsAt: Date, resumesAt: Date) {
    self.providerID = providerID
    self.windowIDs = windowIDs
    self.resetsAt = resetsAt
    self.resumesAt = resumesAt
  }
}

/// Where the waits are kept, beside the store (#681): an agent left running while the application
/// is closed still goes on.
public protocol QuotaResumeStore: Sendable {
  func waits() async -> [SessionID: QuotaWait]
  func setWait(_ wait: QuotaWait?, for session: SessionID) async
}

/// When a session stopped at its account's limit goes on (#681).
public enum QuotaResumeRules {
  /// From the reset to the session going on. Claude Code 2.1.335 goes on by itself, 30 to 90 s
  /// after a reset less than a day away: it is left to, and its turn ends the wait.
  public static let margin: TimeInterval = 3 * 60
  /// A reading that failed is asked again this much later.
  public static let failedReadingDelay: TimeInterval = 5 * 60
  /// A window still spent whose end is no longer said is asked again this much later.
  public static let unknownResetDelay: TimeInterval = 30 * 60
  /// A session that could not be written to — a draft, a panel, a question — is tried again.
  public static let busyDelay: TimeInterval = 60
  /// From the menu of the limit closed to the session told to go on: the CLI's own time to.
  public static let menuDelay: TimeInterval = 30
  /// How long a session is tried, from the first try.
  public static let patience: TimeInterval = 24 * 60 * 60
  /// A session resumed this many times in a row, each refused again at once, is left as it is.
  public static let maximumAttempts = 3
  /// The menu Claude Code leaves over its prompt at the limit is closed this many times for one
  /// wait: one that Escape does not close is the user's to answer.
  public static let maximumMenuDismissals = 3
  /// A turn refused later than this after a resume did work: the resume is no refused one.
  public static let refusalDelay: TimeInterval = 10 * 60
  /// A refusal written longer than this before a turn ended is not what ended it.
  public static let refusalAge: TimeInterval = 2 * 60
  /// A reading older than this says too little of an account now.
  public static let readingAge: TimeInterval = 2 * 60

  /// What a session that stopped at `now` waits for, by what its CLI said of the quota: every
  /// window of the account's spent. None, the window of a model or of a group first to come back:
  /// which one the session ran on is not known, and one refused again waits for the next. `nil`
  /// when nothing is spent, or when its end is not known.
  public static func wait(
    for quota: AccountQuota?, of providerID: String, at now: Date
  ) -> QuotaWait? {
    guard let quota else { return nil }
    let spent = quota.windows.filter { $0.isExhausted && !$0.hasReset(at: now) }
    let account = spent.filter(\.isOfTheAccount)
    let awaited: [QuotaWindow]
    if account.isEmpty {
      awaited =
        spent.filter { $0.resetsAt != nil }
        .min { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }.map { [$0] }
        ?? []
    } else {
      awaited = account
    }
    let dates = awaited.compactMap(\.resetsAt)
    guard dates.count == awaited.count, let resetsAt = dates.max() else { return nil }
    return QuotaWait(
      providerID: providerID, windowIDs: awaited.map(\.id), resetsAt: resetsAt,
      resumesAt: resetsAt.addingTimeInterval(margin))
  }

  /// What a session refused waits for, by the refusal's own words: said at once, when the
  /// account's usage may not be — its CLI busy, or its provider asked too often by all the
  /// sessions stopped together. `nil` when they say no reset, or were written well before the
  /// turn that ended at `endedAt`: that one was not refused by them.
  public static func wait(
    saidBy refusal: ConversationEntry?, of providerID: String, at endedAt: Date
  ) -> QuotaWait? {
    guard let refusal, case .notice(.error(let text)) = refusal.content,
      case let refusedAt = refusal.date ?? endedAt,
      endedAt.timeIntervalSince(refusedAt) < refusalAge,
      let resetsAt = QuotaResetText.reset(inRefusal: text, at: refusedAt)
    else { return nil }
    // Refused though the reset is past: the limit lifts later than said, and is left the time to.
    return QuotaWait(
      providerID: providerID, windowIDs: [], resetsAt: resetsAt,
      resumesAt: max(resetsAt, refusedAt).addingTimeInterval(margin))
  }

  /// Whether what `wait` waits for is back: none of its windows is spent, nor any of the account's.
  public static func isBack(_ wait: QuotaWait, in quota: AccountQuota, at now: Date) -> Bool {
    !quota.windows.contains { window in
      window.isExhausted && !window.hasReset(at: now)
        && (window.isOfTheAccount || wait.windowIDs.contains(window.id))
    }
  }

  /// Whether a turn that just ended may have stopped at the account's limit, by a recent reading:
  /// its conversation is only read then.
  public static func mayBeLimited(_ quota: AccountQuota?, at now: Date) -> Bool {
    (quota?.mostUsed(at: now)?.usedFraction ?? 0) >= 0.6
  }

  /// Whether a conversation still ends on the refusal: what the user asked of the CLI itself since
  /// — `/usage`, a shell command — does not count, unless it moved the conversation on.
  public static func endsOnRefusal(_ entries: [ConversationEntry]) -> Bool {
    let end = entries.lastIndex { entry in
      switch entry.content {
      case .notice(.command(let command)):
        ["/clear", "/compact", "/new", "/resume", "/rewind"].contains {
          command.trimmingCharacters(in: .whitespaces).hasPrefix($0)
        }
      case .notice(.shell), .notice(.information): false
      default: true
      }
    }
    return end.map { AccountFallbackRules.endsOnLimitError(Array(entries[...$0])) } ?? false
  }

  /// What the session is told: in English, as every message of the application to an agent.
  public static let message = """
    [Polyvibe] The account's usage limit has lifted. Go on with what you were doing when it was \
    reached; do not repeat work that is already done.
    """
}

extension QuotaWindow {
  /// A window of the whole account, rather than of one model or one group of them.
  var isOfTheAccount: Bool {
    switch kind {
    case .session, .minutes, .weekly: true
    case .weeklyModel, .group: false
    }
  }
}
