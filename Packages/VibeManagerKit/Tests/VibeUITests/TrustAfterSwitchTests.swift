import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeDomain

@testable import VibeUI

/// The folder's trust an account asks for again after a switch (#963).
@MainActor
@Suite("Folder trust after an agent switch", .timeLimit(.minutes(1)))
struct TrustAfterSwitchTests {
  private static let folder = "/Users/someone/project"
  private static let downThenReturn: [[UInt8]] = [[0x1B, 0x5B, 0x42], [0x0D]]

  private static let worked = SessionAgentConfiguration(
    providerID: "account.one", resumeIdentifier: "kept", harnessID: "claude-code")

  private func session(
    previous: SessionAgentConfiguration = Self.worked,
    next: SessionAgentConfiguration = SessionAgentConfiguration(providerID: "claude-code"),
    outcome: AgentChange.Outcome = .completed, switched: Bool = true
  ) -> WorkSession {
    let change = AgentChange(
      date: Date(timeIntervalSince1970: 1_700_000_000), previous: previous, next: next,
      handover: .nothing, outcome: outcome)
    return WorkSession(
      name: "Switched", agent: next, repositories: [RepositoryContext(path: Self.folder)],
      agentHistory: switched ? [change] : [])
  }

  private struct Result {
    let keys: [[UInt8]]
    let cards: Int
    let notified: Int
  }

  /// Starts the session's agent on a terminal asking to trust `shown`, until the dialog is
  /// answered or its card shows.
  private func start(
    _ session: WorkSession, shown: String = Self.folder, takesKeys: Bool = true,
    justSwitched: Bool = true
  ) async throws -> Result {
    let terminal = TrustTerminal(folder: shown, takesKeys: takesKeys)
    let clock = QuickClock()
    let tracker = TrackAgentActivity(
      logs: SilentLogs(), store: NoActivity(), now: { clock.now },
      sleep: { try await clock.sleep($0) })
    let answer = AnswerAgentRequest(
      tracker: tracker, write: { _, key in await terminal.type(key) },
      screen: { _ in await terminal.screen }, sleep: { try await clock.sleep($0) },
      confirmsDelivery: true)
    let model = AppModel(
      repository: WorkspaceRepository(sessions: [session]),
      agents: WorkspaceRegistry(providers: [WorkspaceProvider()]), activityTracker: tracker,
      answerRequest: answer)
    let notifier = CountingNotifier()
    model.requestNotifier = notifier
    model.isApplicationActive = false
    await model.load()
    if justSwitched { model.switchesAwaitingTrust[session.id] = session.agentHistory.last?.id }
    await tracker.processStarted(session.id, decoder: SilentDecoder())
    while model.allPendingRequests.isEmpty {
      if await terminal.isAnswered, model.trustingRequestIDs.isEmpty { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    return Result(
      keys: await terminal.keys, cards: model.allPendingRequests.count, notified: notifier.count)
  }

  @Test("The folder the agent before worked in is trusted again, without a card")
  func trustedAgain() async throws {
    let result = try await start(session())
    #expect(result.keys == Self.downThenReturn)
    #expect(result.cards == 0)
    #expect(result.notified == 0)
  }

  @Test("A new session asks")
  func newSession() async throws {
    let result = try await start(session(switched: false))
    #expect(result.keys.isEmpty)
    #expect(result.cards == 1)
  }

  @Test(
    "An agent left that proves no trust of Claude Code's gives none",
    arguments: [
      // Never wrote its conversation down.
      SessionAgentConfiguration(providerID: "account.one", harnessID: "claude-code"),
      // Imported, never run here.
      SessionAgentConfiguration(
        providerID: "account.one", resumeIdentifier: "theirs", harnessID: "claude-code",
        copiedFromIdentifier: "theirs"),
      // Another CLI.
      SessionAgentConfiguration(providerID: "codex", resumeIdentifier: "kept"),
      // The same account, on another model: its trust was withdrawn.
      SessionAgentConfiguration(
        providerID: "claude-code", modelID: "other", resumeIdentifier: "kept"),
    ])
  func previousProvesNothing(_ previous: SessionAgentConfiguration) async throws {
    let result = try await start(session(previous: previous))
    #expect(result.keys.isEmpty)
    #expect(result.cards == 1)
  }

  @Test("An agent that already worked here asks again: its trust was withdrawn")
  func nextAlreadyWorked() async throws {
    let next = SessionAgentConfiguration(providerID: "claude-code", resumeIdentifier: "new")
    let result = try await start(session(next: next))
    #expect(result.keys.isEmpty)
    #expect(result.cards == 1)
  }

  @Test("A later start than the switch's asks, Polyvibe relaunched included")
  func laterStart() async throws {
    let result = try await start(session(), justSwitched: false)
    #expect(result.keys.isEmpty)
    #expect(result.cards == 1)
  }

  @Test("A key just typed in the terminal holds the answer back")
  func recentKey() {
    #expect(AppModel.isRecent(.now))
    #expect(!AppModel.isRecent(.now - .seconds(3)))
    #expect(!AppModel.isRecent(nil))
  }

  @Test("A switch that failed gives nothing")
  func failedSwitch() async throws {
    let result = try await start(session(outcome: .failed(reason: "gone")))
    #expect(result.keys.isEmpty)
    #expect(result.cards == 1)
  }

  @Test(
    "Another folder than the session's asks",
    arguments: ["/Users/someone", "/Users/someone/project/sub", "/Users/someone/project-2"])
  func otherFolder(_ shown: String) async throws {
    let result = try await start(session(), shown: shown)
    #expect(result.keys.isEmpty)
    #expect(result.cards == 1)
  }

  @Test("A dialog that does not take the arrow never gets Return, and its card shows")
  func notTaken() async throws {
    let result = try await start(session(), takesKeys: false)
    #expect(result.keys == [Self.downThenReturn[0]])
    #expect(result.cards == 1)
    #expect(result.notified == 1)
  }
}

/// Claude Code 2.1.355's dialog, `No, exit` pointed at first.
private actor TrustTerminal {
  let folder: String
  let takesKeys: Bool
  private(set) var keys: [[UInt8]] = []
  private(set) var isAnswered = false
  private var isTrustPointed = false

  init(folder: String, takesKeys: Bool) {
    self.folder = folder
    self.takesKeys = takesKeys
  }

  func type(_ key: [UInt8]) -> Bool {
    keys.append(key)
    guard takesKeys else { return true }
    if key == [0x0D] { isAnswered = true } else { isTrustPointed = true }
    return true
  }

  var screen: String {
    let rule = String(repeating: "─", count: 60)
    guard !isAnswered else { return "\(rule)\n❯ \n\(rule)" }
    return """
      \(rule)
       Trust this folder?

       \(folder)

       Files here can run code without asking.
       Learn more: https://code.claude.com/docs/en/permissions

       \(isTrustPointed ? " " : "❯") No, exit
       \(isTrustPointed ? "❯" : " ") Yes, I trust this folder

       enter to confirm · esc to cancel
      """
  }
}

/// Time that passes a sleep at a time, each a few milliseconds long.
private final class QuickClock: @unchecked Sendable {
  private let lock = NSLock()
  private var date = Date(timeIntervalSince1970: 1_700_000_000)

  var now: Date { lock.withLock { date } }

  func sleep(_ duration: Duration) async throws {
    try await Task.sleep(for: .milliseconds(2))
    let seconds =
      Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    lock.withLock { date += seconds }
  }
}

private struct SilentDecoder: AgentSignalDecoding {
  let approvalAnswerKeys: Set<[UInt8]> = []
  var answerKeymap: (any AgentAnswerKeymap)? { ClaudeCodeAnswerKeymap() }
  func signal(for event: AgentActivityEvent) -> AgentSignal? { nil }
}

private struct NoActivity: AgentActivityStateStore {
  func read() async -> [SessionID: PersistedAgentActivity] { [:] }
  func write(_ activities: [SessionID: PersistedAgentActivity]) async {}
}

private struct SilentLogs: AgentActivityLogStore {
  func prepareLog(for id: SessionID) async throws -> URL { URL(fileURLWithPath: "/dev/null") }
  func existingLog(for id: SessionID) async -> URL? { nil }
  func events(for id: SessionID, from position: AgentActivityLogPosition?) async -> AsyncStream<
    (AgentActivityEvent, AgentActivityLogPosition)
  > {
    AsyncStream { $0.finish() }
  }
  func end(for id: SessionID) async -> AgentActivityLogPosition? { nil }
  func removeLog(for id: SessionID) async {}
}

@MainActor
private final class CountingNotifier: RequestNotifying {
  private(set) var count = 0
  func post(_ notification: RequestNotification) { count += 1 }
  func remove(_ ids: [AgentRequestID]) {}
  func setBadge(_ count: Int?) {}
  func isAuthorized() async -> Bool? { true }
}
