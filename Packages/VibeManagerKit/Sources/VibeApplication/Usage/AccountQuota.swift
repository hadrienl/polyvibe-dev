import Foundation

/// A window of an account's quota, as its CLI says it (#599): Codex's five hours and week,
/// Claude Code's session, week and week of one model, Antigravity's weekly groups.
public struct QuotaWindow: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    /// Claude Code's current session, five hours.
    case session
    /// A window of so many minutes: Codex's 300 and 10 080.
    case minutes(Int)
    /// Every model, over a week.
    case weekly
    /// One model, over a week: Claude Code's `weekly_scoped`.
    case weeklyModel(String)
    /// A group of models with a limit of its own, by the name its CLI gives it: Antigravity's.
    case group(String)
  }

  public let id: String
  public let kind: Kind
  /// From 0, untouched, to 1, spent.
  public let usedFraction: Double
  public let resetsAt: Date?

  public init(id: String, kind: Kind, usedFraction: Double, resetsAt: Date?) {
    self.id = id
    self.kind = kind
    self.usedFraction = usedFraction.isFinite ? min(max(usedFraction, 0), 1) : 0
    self.resetsAt = resetsAt
  }

  public var isExhausted: Bool { usedFraction >= 1 }

  /// Whether the window came back since it was read: its share no longer says anything.
  public func hasReset(at now: Date) -> Bool {
    resetsAt.map { $0 <= now } ?? false
  }
}

/// What an account's CLI said of its quota, at one moment. Never written to disk.
public struct AccountQuota: Hashable, Sendable {
  public let windows: [QuotaWindow]
  /// The plan, as the CLI names it: “plus”, “pro”.
  public let plan: String?
  public let measuredAt: Date

  public init(windows: [QuotaWindow], plan: String? = nil, measuredAt: Date) {
    self.windows = windows
    self.plan = plan
    self.measuredAt = measuredAt
  }

  /// The window nearest its limit, among those that have not reset since.
  public func mostUsed(at now: Date) -> QuotaWindow? {
    windows.filter { !$0.hasReset(at: now) }.max { $0.usedFraction < $1.usedFraction }
  }
}

/// Why an account shows no quota.
public enum QuotaUnavailability: Hashable, Sendable {
  /// The agent has no way to tell its quota.
  case notReportedByAgent
  /// Its CLI is not installed, or cannot run.
  case notInstalled
  /// Its CLI answered that it is signed out.
  case signedOut
  /// Its CLI answered something this version does not read.
  case unrecognized
  /// Its CLI failed, or took too long.
  case failed
  /// Its CLI answered, but the provider would not give it the figures for now: asked too often,
  /// for instance (#798).
  case temporarilyUnavailable
  /// Usage tracking is off: nothing is asked.
  case trackingOff
}

public enum AccountQuotaReading: Hashable, Sendable {
  case measured(AccountQuota)
  case unavailable(QuotaUnavailability)

  public var quota: AccountQuota? {
    if case .measured(let quota) = self { return quota }
    return nil
  }
}

/// An agent that can ask its CLI for its account's quota, with the account's own sign-in: no
/// token or keychain item is read by the application, and no turn is spent.
public protocol AgentQuotaReporting: Sendable {
  func readQuota() async -> AccountQuotaReading
  /// The provider's own page of the account's usage, opened from the Quotas popover.
  var quotaPageURL: URL? { get }
}

/// The last quota of each account, asked at most once in `minimumInterval`; requests for the same
/// account while one is under way share it. An account whose provider would not give its figures
/// is asked again after `retryInterval` only: asking sooner could prolong the refusal (#798).
public actor AccountQuotaService {
  public struct Entry: Hashable, Sendable {
    public let reading: AccountQuotaReading
    public let readAt: Date
  }

  private let minimumInterval: TimeInterval
  private let retryInterval: TimeInterval
  private let now: @Sendable () -> Date
  private var entries: [String: Entry] = [:]
  private var asked: [String: Date] = [:]
  /// The accounts whose last answer was `temporarilyUnavailable`, whatever figures are kept.
  private var refused: Set<String> = []
  private var pending: [String: Task<Entry, Never>] = [:]
  /// Moved on by `clear`: a reading asked before is not kept.
  private var generation = 0
  /// The same for one account, moved on by `forget`.
  private var generations: [String: Int] = [:]

  public init(
    minimumInterval: TimeInterval = 30, retryInterval: TimeInterval = 600,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.minimumInterval = minimumInterval
    self.retryInterval = retryInterval
    self.now = now
  }

  public func entry(for providerID: String) -> Entry? { entries[providerID] }

  public var all: [String: Entry] { entries }

  /// The account's quota, asked again unless it was in the last `minimumInterval`, or
  /// `retryInterval` when it was refused — or `asked` already later than `freshSince`, when given:
  /// what was read before a turn failed does not say whether the account is at its limit now
  /// (#600). `isUrgent`, a session is stopped until it is known: a refusal is not waited out.
  @discardableResult
  public func refresh(
    _ providerID: String, with reporter: any AgentQuotaReporting, freshSince: Date? = nil,
    isUrgent: Bool = false
  ) async -> Entry {
    if let pending = pending[providerID] { return await pending.value }
    if let entry = entries[providerID], let asked = asked[providerID] {
      let age = now().timeIntervalSince(asked)
      if age < minimumInterval, asked >= (freshSince ?? .distantPast) { return entry }
      if age < retryInterval, !isUrgent, refused.contains(providerID) { return entry }
    }
    asked[providerID] = now()
    let clock = now
    let generation = (generation, generations[providerID])
    let task = Task { Entry(reading: await reporter.readQuota(), readAt: clock()) }
    pending[providerID] = task
    let entry = await task.value
    // Cleared meanwhile, as when tracking is turned off, or the account signed in again: the
    // answer is not kept.
    guard generation == (self.generation, generations[providerID]) else { return entry }
    pending[providerID] = nil
    if entry.reading == .unavailable(.temporarilyUnavailable) {
      refused.insert(providerID)
    } else {
      refused.remove(providerID)
    }
    // A failure does not hide what was measured before: the last figures stay, with their age.
    if case .unavailable(let reason) = entry.reading,
      reason == .failed || reason == .temporarilyUnavailable,
      let previous = entries[providerID], previous.reading.quota != nil
    {
      return previous
    }
    entries[providerID] = entry
    return entry
  }

  /// The account was signed in again (#678): neither what was read nor what is being read says
  /// anything of it any more.
  public func forget(_ providerID: String) {
    generations[providerID, default: 0] += 1
    entries[providerID] = nil
    asked[providerID] = nil
    refused.remove(providerID)
    pending[providerID] = nil
  }

  public func clear() {
    generation += 1
    entries = [:]
    asked = [:]
    refused = []
    pending = [:]
  }
}
