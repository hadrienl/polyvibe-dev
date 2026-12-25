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

  @ObservationIgnored package private(set) var waits: [SessionID: QuotaWait] = [:]
  /// The sessions resumed: how many times in a row, each refused again at once, and when last.
  @ObservationIgnored package var resumes: [SessionID: (count: Int, date: Date)] = [:]
  /// How many turns each session started in this run: one that starts while the quota is asked
  /// leaves nothing to wait for.
  @ObservationIgnored package var turns: [SessionID: Int] = [:]
  /// Since when each session waits, in this run: a key typed later is a draft it may hold.
  @ObservationIgnored package var since: [SessionID: ContinuousClock.Instant] = [:]
  /// The last turn that ended while the one before was still looked into: looked into next.
  @ObservationIgnored package var endsToLookInto: [SessionID: TurnEnd] = [:]
  /// How long a quota that could not be read at the refusal is asked again after.
  @ObservationIgnored package var readingRetryDelay = Duration.seconds(35)
  /// When each session was first tried.
  @ObservationIgnored package var firstTries: [SessionID: Date] = [:]
  /// When a session that could not be resumed is tried again.
  @ObservationIgnored package var retries: [SessionID: Date] = [:]
  /// How many times the menu Claude Code leaves over its prompt at the limit was closed, for the
  /// session's wait.
  @ObservationIgnored package var menuDismissals: [SessionID: Int] = [:]
  @ObservationIgnored package var ticker: Task<Void, Never>?
  /// Called once the user turned it off: what waits is given up.
  @ObservationIgnored package var disabled: (() -> Void)?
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
  package func load() async {
    guard let store else { return }
    waits = await store.waits().merging(waits) { _, current in current }
    for id in waits.keys where since[id] == nil { since[id] = .now }
  }

  /// When the session is next tried.
  package func dueDate(of id: SessionID) -> Date? {
    waits[id].map { max($0.resumesAt, retries[id] ?? .distantPast) }
  }

  package func setWait(_ wait: QuotaWait?, for id: SessionID) {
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
package struct TurnEnd {
  package let providerID: String
  package let date: Date
  /// The session's own request says so.
  package let quotaSpent: Bool
  /// The account is in the backup chain (#600).
  package let isChained: Bool
  /// How many turns the session had started.
  package let turn: Int?

  // The memberwise initialiser, for AppModel, which is in VibeUI (#492).
  package init(providerID: String, date: Date, quotaSpent: Bool, isChained: Bool, turn: Int?) {
    self.providerID = providerID
    self.date = date
    self.quotaSpent = quotaSpent
    self.isChained = isChained
    self.turn = turn
  }
}
