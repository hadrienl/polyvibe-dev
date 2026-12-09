import Foundation
import Observation
import VibeApplication
import VibeDomain

/// The sessions that go on by themselves once their account's quota is back (#681): the choice of
/// Settings › Backup Accounts, and what each of them waits for.
@MainActor
@Observable
public final class QuotaResumeModel {
  /// On until the user turns it off.
  public var isEnabled: Bool {
    didSet {
      guard isEnabled != oldValue else { return }
      defaults?.set(isEnabled, forKey: Self.enabledKey)
      if !isEnabled { disabled?() }
    }
  }

  @ObservationIgnored private(set) var waits: [SessionID: QuotaWait] = [:]
  /// The sessions resumed: how many times in a row, each refused again at once, and when last.
  @ObservationIgnored var resumes: [SessionID: (count: Int, date: Date)] = [:]
  /// How many turns each session started in this run: one that starts while the quota is asked
  /// leaves nothing to wait for.
  @ObservationIgnored var turns: [SessionID: Int] = [:]
  /// Since when each session waits, in this run: a key typed later is a draft it may hold.
  @ObservationIgnored var since: [SessionID: ContinuousClock.Instant] = [:]
  /// The last turn that ended while the one before was still looked into: looked into next.
  @ObservationIgnored var endsToLookInto: [SessionID: TurnEnd] = [:]
  /// How long a quota that could not be read at the refusal is asked again after.
  @ObservationIgnored var readingRetryDelay = Duration.seconds(35)
  /// When each session was first tried.
  @ObservationIgnored var firstTries: [SessionID: Date] = [:]
  /// When a session that could not be resumed is tried again.
  @ObservationIgnored var retries: [SessionID: Date] = [:]
  /// How many times the menu Claude Code leaves over its prompt at the limit was closed, for the
  /// session's wait.
  @ObservationIgnored var menuDismissals: [SessionID: Int] = [:]
  @ObservationIgnored var ticker: Task<Void, Never>?
  /// Called once the user turned it off: what waits is given up.
  @ObservationIgnored var disabled: (() -> Void)?
  @ObservationIgnored private let store: (any QuotaResumeStore)?
  @ObservationIgnored private let defaults: UserDefaults?
  /// The writes to the store, one after the other.
  @ObservationIgnored private(set) var writes: Task<Void, Never>?

  static let enabledKey = "quotaResumeEnabled"

  public init(store: (any QuotaResumeStore)? = nil, defaults: UserDefaults? = nil) {
    self.store = store
    self.defaults = defaults
    isEnabled = defaults?.object(forKey: Self.enabledKey) as? Bool ?? true
  }

  /// Reads the waits kept from the previous run; one set meanwhile is newer.
  func load() async {
    guard let store else { return }
    waits = await store.waits().merging(waits) { _, current in current }
    for id in waits.keys where since[id] == nil { since[id] = .now }
  }

  /// When the session is next tried.
  func dueDate(of id: SessionID) -> Date? {
    waits[id].map { max($0.resumesAt, retries[id] ?? .distantPast) }
  }

  func setWait(_ wait: QuotaWait?, for id: SessionID) {
    guard waits[id] != wait else { return }
    waits[id] = wait
    retries[id] = nil
    firstTries[id] = nil
    menuDismissals[id] = nil
    since[id] = wait == nil ? nil : since[id] ?? .now
    guard let store else { return }
    let previous = writes
    writes = Task {
      await previous?.value
      await store.setWait(wait, for: id)
    }
  }
}

/// A turn that ended, and may have been refused at the account's limit.
struct TurnEnd {
  let providerID: String
  let date: Date
  /// The session's own request says so.
  let quotaSpent: Bool
  /// The account is in the backup chain (#600).
  let isChained: Bool
  /// How many turns the session had started.
  let turn: Int?
}
