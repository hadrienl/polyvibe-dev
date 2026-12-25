import Foundation
import Observation
import VibeApplication
import VibeDomain

/// What coordination keeps between two calls of a coordinator's tools (#352): the limit the user
/// set, the coordinators calling the user, what waits to be told to them, and the wake-ups they
/// asked for.
@MainActor
@Observable
public final class CoordinationModel {
  @ObservationIgnored private let store: (any CoordinationStore)?
  @ObservationIgnored private let preferences: any CoordinationPreferences
  @ObservationIgnored package let now: @MainActor () -> Date

  /// How many children of one coordinator may run at once: Settings › Coordination.
  public var maximumRunningChildren: Int {
    didSet {
      let bounded = min(
        max(maximumRunningChildren, CoordinationLimits.runningChildren.lowerBound),
        CoordinationLimits.runningChildren.upperBound)
      if bounded != maximumRunningChildren {
        maximumRunningChildren = bounded
        return
      }
      preferences.maximumRunningChildren = bounded
    }
  }

  /// Whether a coordinator's conversation is compacted by the application at rest (#690):
  /// Settings › Coordination.
  public var compactsCoordinators: Bool {
    didSet { preferences.compactsCoordinators = compactsCoordinators }
  }

  /// Whether every child is given the tool that publishes artifacts (#725): Settings ›
  /// Coordination. Off, a child gets it when its coordinator asks for it.
  public var childrenPublishArtifacts: Bool {
    didSet { preferences.childrenPublishArtifacts = childrenPublishArtifacts }
  }

  /// The coordinators that called the user, with what they said, until the user opens them.
  public package(set) var calls: [SessionID: String] = [:]
  /// The agents that can coordinate: those handed tools and instructions at launch. Read once the
  /// agents are known; until then, none.
  public package(set) var coordinatingAgents: Set<String> = []
  /// The coordinators whose done children the user asked to see, for this run: otherwise they are
  /// left out of the sidebar, behind a row that counts them.
  package var showingDoneChildren: Set<SessionID> = []

  /// What the user's next message to a session says first: coordination turned on (`true`) or off
  /// while its agent runs. Turned back before it is sent, nothing is said.
  @ObservationIgnored package var notices: [SessionID: Bool] = [:]
  /// The sessions coordination was turned on for while their agent ran, launched without the
  /// coordinator's instructions: the first answer of a tool gives them.
  @ObservationIgnored package var owedRules: Set<SessionID> = []
  /// Whether each running agent was started with the coordination tools, read from its command
  /// line, for the terminal it runs in: an agent started by an earlier build has none until it is
  /// started again.
  package var serving: [SessionID: CoordinationServing] = [:]
  @ObservationIgnored package var readingServing: Set<SessionID> = []

  @ObservationIgnored package var inbox = CoordinationInbox()
  /// Messages a coordinator sent to a child busy with a turn, typed once it is at rest, in order.
  @ObservationIgnored package var outbox: [SessionID: [String]] = [:]
  /// Since when each outbox waits, and why its last message could not be typed (#464).
  @ObservationIgnored package var outboxWaits: [SessionID: OutboxWait] = [:]
  /// When each session's reason for not being typed into was last logged: once a minute at most.
  @ObservationIgnored package var deferralLogged: [SessionID: (TypingBlock, Date)] = [:]
  /// The message typed into each session's prompt but not sent (#435): sent before the next one.
  @ObservationIgnored package var leftInInput: [SessionID: LeftMessage] = [:]
  /// Sessions a message is being typed into: one at a time each, never two interleaved.
  @ObservationIgnored package var typing: Set<SessionID> = []
  /// Children being created and started, per coordinator: counted against the limit before they
  /// run, so that two creations at once cannot both take the last place.
  @ObservationIgnored package var startingChildren: [SessionID: Int] = [:]
  /// The folders of children being created or started, standardized, with the child's name: held
  /// until they run, so that two of them cannot both take one folder.
  @ObservationIgnored package var startingFolders: [String: String] = [:]
  /// The writes to the store, one after the other: a wake-up taken away is never put back by an
  /// older write that lands after it.
  @ObservationIgnored private var writes: Task<Void, Never>?
  @ObservationIgnored package var wakes: [SessionID: CoordinationWake] = [:]
  /// The compactions asked for and not yet seen done: nothing is told to their coordinator
  /// meanwhile (#690).
  @ObservationIgnored package var compactions: [SessionID: CoordinationCompaction.Run] = [:]
  /// When each coordinator was last asked to compact.
  @ObservationIgnored package var compactionAttempts: [SessionID: Date] = [:]
  /// When each coordinator at rest was last looked at for a compaction: once a minute.
  @ObservationIgnored package var compactionChecks: [SessionID: Date] = [:]
  /// The coordinators compacted since they were last told anything: the next message says so.
  @ObservationIgnored package var compacted: Set<SessionID> = []
  /// A coordinator's context, in place of the usage's own reading: for the tests.
  @ObservationIgnored package var readContext:
    (@MainActor (WorkSession) async -> ContextWindowUsage?)?
  @ObservationIgnored package var compactionLimits = CoordinationCompaction.Limits()
  /// Runs while something waits to be told: an event, or a wake-up.
  @ObservationIgnored package var ticker: Task<Void, Never>?
  /// Whether the ticker sleeps until a wake-up rather than for a second: something new to type
  /// wakes it.
  @ObservationIgnored package var tickerSleepsLong = false

  public init(
    store: (any CoordinationStore)? = nil,
    preferences: any CoordinationPreferences = InMemoryCoordinationPreferences(),
    now: @escaping @MainActor () -> Date = { Date() }
  ) {
    self.store = store
    self.preferences = preferences
    self.now = now
    maximumRunningChildren = preferences.maximumRunningChildren
    compactsCoordinators = preferences.compactsCoordinators
    childrenPublishArtifacts = preferences.childrenPublishArtifacts
  }

  /// Reads the wake-ups kept from the previous run: one past due is told at once.
  package func load() async {
    guard let store else { return }
    wakes = await store.wakes()
  }

  func obligations(for coordinator: SessionID) async throws -> [CoordinationObligation] {
    try await store?.obligations(for: coordinator) ?? []
  }

  func record(_ obligation: CoordinationObligation, for coordinator: SessionID) async throws {
    guard let store else { throw CoordinationRefusal.failed("Obligation storage is unavailable.") }
    try await store.record(obligation, for: coordinator)
  }

  func updateObligation(
    _ id: UUID, for coordinator: SessionID, validation: CoordinationBuildValidation?,
    evidence: String?
  ) async throws {
    guard let store else { throw CoordinationRefusal.failed("Obligation storage is unavailable.") }
    try await store.updateObligation(
      id, for: coordinator, validation: validation, evidence: evidence)
  }

  package func setWake(_ wake: CoordinationWake?, for coordinator: SessionID) {
    wakes[coordinator] = wake
    write { await $0.setWake(wake, for: coordinator) }
  }

  /// Forgets what was kept of a coordinator's compactions: it stopped, or no longer coordinates.
  package func forgetCompaction(of coordinator: SessionID) {
    compactions[coordinator] = nil
    compactionAttempts[coordinator] = nil
    compactionChecks[coordinator] = nil
    compacted.remove(coordinator)
  }

  private func write(_ operation: @escaping @Sendable (any CoordinationStore) async -> Void) {
    guard let store else { return }
    let previous = writes
    writes = Task {
      await previous?.value
      await operation(store)
    }
  }
}

/// Whether the agent of one terminal was started with the coordination tools (#352).
package struct CoordinationServing: Equatable {
  package let terminal: ObjectIdentifier
  package let isServed: Bool

  // The memberwise initialiser, for AppModel, which is in VibeUI (#492).
  package init(terminal: ObjectIdentifier, isServed: Bool) {
    self.terminal = terminal
    self.isServed = isServed
  }
}

/// The limit for a workspace assembled without the user defaults.
@MainActor
public final class InMemoryCoordinationPreferences: CoordinationPreferences {
  public var maximumRunningChildren: Int
  public var compactsCoordinators: Bool
  public var childrenPublishArtifacts: Bool

  public init(
    maximumRunningChildren: Int = CoordinationLimits.defaultRunningChildren,
    compactsCoordinators: Bool = true, childrenPublishArtifacts: Bool = false
  ) {
    self.maximumRunningChildren = maximumRunningChildren
    self.compactsCoordinators = compactsCoordinators
    self.childrenPublishArtifacts = childrenPublishArtifacts
  }
}

/// A coordinator's message an agent at rest did not take, still in its prompt (#435).
package struct LeftMessage {
  package let text: String
  package let since: ContinuousClock.Instant
  /// Typed over a notice of the account's quota, which is no dialog (#681).
  package var overQuotaNotice = false
  /// How long Return is given again to it: past that, the prompt is the user's.
  package static let lifetime = Duration.seconds(600)

  // The memberwise initialiser, for AppModel, which is in VibeUI (#492).
  package init(text: String, since: ContinuousClock.Instant, overQuotaNotice: Bool = false) {
    self.text = text
    self.since = since
    self.overQuotaNotice = overQuotaNotice
  }
}
