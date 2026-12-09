import Foundation
import VibeApplication
import VibeDomain

@testable import VibeUI

// The doubles the workspace suites share: one terminal supervisor, one fake terminal, one agent
// and one store, used by the restart suite and the restoration suite alike. Kept in one file in
// the manner of `AgentTestDoubles` and `TerminalTestSupport`, because three copies of a terminal
// double drift apart one fix at a time.

actor WorkspaceSupervisor: TerminalSupervisor {
  private(set) var startCount = 0
  private(set) var lastSpec: TerminalSpec?
  private var sessions: [TerminalID: WorkspaceTerminal] = [:]
  private let failure: TerminalError?
  private var initialState: TerminalProcessState
  /// What a stop leaves behind: a clean exit, or a process group the kernel would not let go of.
  private let stopState: TerminalProcessState
  /// What each terminal has already printed, replayed by every view that attaches to it.
  private let history: [UInt8]

  init(
    failure: TerminalError? = nil,
    initialState: TerminalProcessState = .running(processIdentifier: 4242),
    stopState: TerminalProcessState = .exited(code: 0),
    history: [UInt8] = []
  ) {
    self.failure = failure
    self.initialState = initialState
    self.stopState = stopState
    self.history = history
  }

  /// What the next process starts in, for a test whose second launch must not repeat the fate
  /// of its first.
  func nextProcessStarts(in state: TerminalProcessState) {
    initialState = state
  }

  func start(_ spec: TerminalSpec, for id: TerminalID) throws -> any TerminalSession {
    if let failure { throw failure }
    startCount += 1
    lastSpec = spec
    let session = WorkspaceTerminal(id: id, state: initialState, history: history)
    sessions[id] = session
    return session
  }

  func session(for id: TerminalID) -> (any TerminalSession)? { sessions[id] }

  func stop(id: TerminalID, gracePeriod: Duration) async {
    // Released as well as finished, exactly as `PTYTerminalSupervisor` does: a double that kept
    // the entry would let a test claim nothing is attached while the supervisor still holds it.
    await sessions.removeValue(forKey: id)?.finish(state: stopState)
  }

  func stopAll(gracePeriod: Duration) {}

  func finish(id: SessionID, state: TerminalProcessState) async {
    await sessions[id.agentTerminal]?.finish(state: state)
  }
}

actor WorkspaceTerminal: TerminalSession {
  nonisolated let id: TerminalID
  private var current: TerminalProcessState
  private var continuations: [AsyncStream<TerminalEvent>.Continuation] = []
  private var printed: [UInt8]
  /// How many views attached to this terminal, each of them replaying what it printed.
  private(set) var attachCount = 0

  init(id: TerminalID, state: TerminalProcessState, history: [UInt8] = []) {
    self.id = id
    current = state
    printed = history
  }

  func attach() -> TerminalAttachment {
    attachCount += 1
    let state = current
    var continuation: AsyncStream<TerminalEvent>.Continuation?
    let events = AsyncStream<TerminalEvent> { continuation = $0 }
    if let continuation {
      if state.isFinished {
        continuation.finish()
      } else {
        continuations.append(continuation)
      }
    }
    return TerminalAttachment(
      state: state,
      history: TerminalHistorySnapshot(bytes: printed, droppedByteCount: 0),
      events: events
    )
  }

  func state() -> TerminalProcessState { current }

  func history() -> TerminalHistorySnapshot {
    TerminalHistorySnapshot(bytes: printed, droppedByteCount: 0)
  }

  /// What the program draws next: its screen is read from all it printed.
  func print(_ text: String) { printed += Array(text.utf8) }

  /// Everything typed into the terminal, write by write.
  private(set) var written: [[UInt8]] = []

  func write(_ bytes: [UInt8]) { written.append(bytes) }

  func resize(to size: TerminalSize) {}

  func stop(gracePeriod: Duration) {
    finish(state: .exited(code: 0))
  }

  func kill() {
    finish(state: .terminated(signal: 9))
  }

  func finish(state: TerminalProcessState) {
    guard !current.isFinished else { return }
    current = state
    for continuation in continuations {
      continuation.yield(.stateChanged(state))
      continuation.finish()
    }
    continuations.removeAll()
  }
}

/// A door the detections wait at until the test opens it.
actor ProbeGate {
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  func open() {
    isOpen = true
    let waiting = self.waiting
    self.waiting = []
    for continuation in waiting { continuation.resume() }
  }
}

/// A gate a launch waits at, which says when one has reached it: what a test waits for, rather
/// than a delay.
actor LaunchGate {
  private var isOpen = false
  private(set) var entries = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var watchers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

  func wait() async {
    entries += 1
    let reached = watchers.filter { $0.count <= entries }
    watchers.removeAll { $0.count <= entries }
    for watcher in reached { watcher.continuation.resume() }
    guard !isOpen else { return }
    await withCheckedContinuation { waiting.append($0) }
  }

  /// Returns once `count` launches have reached the gate.
  func reached(_ count: Int = 1) async {
    guard entries < count else { return }
    await withCheckedContinuation { watchers.append((count, $0)) }
  }

  func open() {
    isOpen = true
    let waiting = self.waiting
    self.waiting = []
    for continuation in waiting { continuation.resume() }
  }
}

struct WorkspaceProvider: AgentProvider, AgentLaunchObserverProviding {
  /// How long the launch observer holds the launch open, in scheduler turns.
  var observerDelayYields = 0
  /// Holds every detection until the test opens it: what is on screen before one lands, however
  /// slow the machine.
  var probeGate: ProbeGate?
  var id = "stub"
  var name = "Stub Agent"
  var catalog: [AgentModel] = []
  /// Counts how many times the catalogue is read, when a test asks.
  var catalogReads: CatalogReads?
  var takesInitialPrompt = true
  /// The identifier the launch observer records for the session's conversation, as a real
  /// capture does once the agent has written it down; `nil` records none.
  var recordedIdentifier: String?
  /// Holds every launch just before its process starts, until the test opens it, for a launcher
  /// given `PrepareAgentLaunch`: a launch as long as the user takes to approve hooks.
  var launchGate: LaunchGate?

  func launchObserver(
    for sessionID: SessionID,
    repository: any SessionRepository
  ) -> any AgentLaunchObserver {
    if let recordedIdentifier {
      return WorkspaceRecordingObserver(
        sessionID: sessionID, identifier: recordedIdentifier,
        record: RecordAgentResumeIdentifier(repository: repository))
    }
    return WorkspaceSlowObserver(yields: observerDelayYields)
  }

  var descriptor: AgentDescriptor {
    AgentDescriptor(
      id: AgentProviderID(id),
      displayName: name,
      capabilities: AgentCapabilities(
        supportsModelSelection: true,
        supportsInitialPrompt: takesInitialPrompt,
        supportsResume: true
      )
    )
  }

  func availability(forceRefresh _: Bool) async -> AgentAvailability {
    await probeGate?.wait()
    return AgentAvailability(
      state: .available,
      installation: nil,
      diagnostic: AgentDiagnostic(
        providerID: descriptor.id,
        providerName: descriptor.displayName,
        state: .available,
        summary: "\(name) is ready.",
        probedAt: Date(timeIntervalSince1970: 0),
        remediations: []
      )
    )
  }

  func models() async -> [AgentModel] {
    await catalogReads?.count()
    return catalog
  }

  func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    var arguments: [String] = []
    if case .identifier(let identifier) = request.resume {
      arguments.append(contentsOf: ["--resume", identifier])
    }
    if let modelID = request.modelID {
      arguments.append(contentsOf: ["--model", modelID])
    }
    if let prompt = request.initialPrompt {
      arguments.append(prompt)
    }
    return AgentLaunchPlan(
      providerID: descriptor.id,
      executablePath: "/usr/bin/true",
      arguments: arguments,
      environment: [:],
      workingDirectoryPath: request.workingDirectoryPath,
      promptDelivery: request.initialPrompt == nil ? .none : .argument
    )
  }
}

extension WorkspaceProvider: AgentLaunchPreparing {
  func preparingLaunch(_ plan: AgentLaunchPlan, session _: SessionID) async throws
    -> AgentLaunchPlan
  {
    await launchGate?.wait()
    return plan
  }
}

/// An observer that keeps a launch in flight for a known number of scheduler turns.
struct WorkspaceSlowObserver: AgentLaunchObserver {
  let yields: Int

  func launched(plan _: AgentLaunchPlan) async {
    for _ in 0..<yields { await Task.yield() }
  }

  func observe(output _: String) async -> AgentOutputDemand {
    // The identifier this launch would reveal is not what these tests are about.
    .more
  }

  func finished() async {
    // Nothing was kept, so there is nothing to flush.
  }
}

/// An observer that records its conversation's identifier as soon as the launch is made.
struct WorkspaceRecordingObserver: AgentLaunchObserver {
  let sessionID: SessionID
  let identifier: String
  let record: RecordAgentResumeIdentifier

  func launched(plan _: AgentLaunchPlan) async {
    _ = try? await record(sessionID: sessionID, identifier: identifier)
  }

  func observe(output _: String) async -> AgentOutputDemand { .enough }

  func finished() async {
    // The identifier was recorded at launch.
  }
}

struct WorkspaceRegistry: AgentProviderResolving {
  var providers: [WorkspaceProvider]

  func descriptors() async -> [AgentDescriptor] { providers.map(\.descriptor) }

  func provider(id: AgentProviderID) async -> (any AgentProvider)? {
    providers.first { $0.descriptor.id == id }
  }

  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] {
    var result: [AgentProviderID: AgentAvailability] = [:]
    for provider in providers {
      result[provider.descriptor.id] = await provider.availability(forceRefresh: forceRefresh)
    }
    return result
  }
}

actor WorkspaceRepository: SessionRepository {
  private var stored: [WorkSession]

  init(sessions: [WorkSession]) {
    stored = sessions
  }

  func sessions() -> [WorkSession] { stored }

  func session(id: SessionID) -> WorkSession? {
    stored.first { $0.id == id }
  }

  func status(of id: SessionID) -> SessionStatus? {
    stored.first { $0.id == id }?.status
  }

  func save(_ session: WorkSession) {
    if let index = stored.firstIndex(where: { $0.id == session.id }) {
      stored[index] = session
    } else {
      stored.append(session)
    }
  }

  /// Archives the stored session the way the archiving use case would, for a test that needs the
  /// store to disagree with the value a caller is holding.
  func archive(_ id: SessionID) {
    guard let index = stored.firstIndex(where: { $0.id == id }) else { return }
    try? stored[index].archive(at: stored[index].updatedAt, cause: .user)
  }

  func mutate(
    id: SessionID,
    _ transform: @Sendable (inout WorkSession) throws -> Void
  ) throws -> WorkSession? {
    guard let index = stored.firstIndex(where: { $0.id == id }) else { return nil }
    var session = stored[index]
    try transform(&session)
    stored[index] = session
    return session
  }
}

/// How many times a catalogue was read.
actor CatalogReads {
  private(set) var total = 0

  func count() { total += 1 }
}
