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
  /// When a session that could not be resumed is tried again.
  @ObservationIgnored var retries: [SessionID: Date] = [:]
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
    since[id] = wait == nil ? nil : since[id] ?? .now
    guard let store else { return }
    let previous = writes
    writes = Task {
      await previous?.value
      await store.setWait(wait, for: id)
    }
  }
}
