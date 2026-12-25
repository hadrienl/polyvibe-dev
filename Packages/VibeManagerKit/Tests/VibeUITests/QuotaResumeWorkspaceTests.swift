import Foundation
import Testing
import VibeApplication
import VibeDomain

@testable import VibePresentation
@testable import VibeUI

@MainActor
@Suite("Going on once the quota is back (#681)", .timeLimit(.minutes(2)))
struct QuotaResumeWorkspaceTests {
  private struct Workspace {
    let model: AppModel
    let supervisor: WorkspaceSupervisor
    let session: WorkSession
    let reporter: QuotaModelTests.Fixed
  }

  private func quota(spent: Bool, resetsIn seconds: TimeInterval = 3_600) -> AccountQuotaReading {
    .measured(
      AccountQuota(
        windows: [
          QuotaWindow(
            id: "session", kind: .session, usedFraction: spent ? 1 : 0,
            resetsAt: Date().addingTimeInterval(seconds))
        ], measuredAt: Date()))
  }

  /// A session running on `stub`, whose turn stopped on the limit.
  private func makeWorkspace() async throws -> Workspace {
    let path = NSTemporaryDirectory().appending("vibe-quota-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    let session = WorkSession(
      name: "Refactor", agent: SessionAgentConfiguration(providerID: "stub"), status: .closed,
      createdAt: Date(timeIntervalSince1970: 1_699_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
      closedAt: Date(timeIntervalSince1970: 1_700_000_000),
      repositories: [RepositoryContext(path: path)])
    let provider = WorkspaceProvider()
    let supervisor = WorkspaceSupervisor()
    let repository = WorkspaceRepository(sessions: [session])
    let registry = WorkspaceRegistry(providers: [provider])
    let launcher = SessionLauncher(
      supervisor: supervisor, repository: repository, agents: registry, viewportTimeout: .zero)
    let usage = StatusBarUsage.usage(of: session.id)
    let reporter = QuotaModelTests.Fixed(quota(spent: true))
    let model = AppModel(
      repository: repository, agents: registry, launcher: launcher, usage: usage)
    await model.refreshAgents()
    let plan = try await provider.launchPlan(for: AgentLaunchRequest(workingDirectoryPath: path))
    await launcher.launch(session: session, plan: plan)
    await model.reload()
    // Once the agents are found: the list of those that tell their quota follows theirs.
    usage.quotas.isTrackingEnabled = { true }
    usage.quotas.connect(accounts: [
      (QuotaModel.Account(id: "stub", name: "Stub", symbolName: "c"), reporter)
    ])
    let workspace = Workspace(
      model: model, supervisor: supervisor, session: session, reporter: reporter)
    converse(in: workspace, endingOn: .notice(.error("You've hit your limit")))
    return workspace
  }

  /// Antigravity's refusal, as its request says it.
  private func refused(_ id: SessionID) -> AgentActivityState {
    var refused = AgentActivityState(source: .structured)
    refused.activity = .awaitingUser(.question)
    refused.requests.append(
      AgentRequest(
        id: AgentRequestID(sessionID: id, key: "quota"), receivedAt: Date(), kind: .question,
        content: .inTerminal(
          AgentTerminalPrompt(
            kind: .account, message: "Individual quota reached.",
            error: AgentTerminalPrompt.quotaExhaustedError)),
        reference: AgentToolReference(tool: nil), isShown: true))
    return refused
  }

  /// What the session's conversation ends on.
  private func converse(in workspace: Workspace, endingOn content: ConversationEntry.Content) {
    let session = workspace.model.sessions.first { $0.id == workspace.session.id }
    workspace.model.conversations.show(session ?? workspace.session).apply(
      ConversationSnapshot(
        entries: [ConversationEntry(id: "last", content: content)], availability: .available))
  }

  /// A wait whose time has come.
  private func dueWait() -> QuotaWait {
    QuotaWait(
      providerID: "stub", windowIDs: ["session"], resetsAt: Date().addingTimeInterval(-300),
      resumesAt: Date().addingTimeInterval(-120))
  }

  private func typed(in workspace: Workspace) async -> String {
    let terminal =
      await workspace.supervisor.session(for: workspace.session.id.agentTerminal)
      as? WorkspaceTerminal
    return String(decoding: await terminal?.written.flatMap { $0 } ?? [], as: UTF8.self)
  }

  @Test("A session stopped at the limit waits for the reset its CLI says")
  func waits() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    await model.waitForQuota(id, of: "stub", since: Date())
    let wait = try #require(model.quotaResume.waits[id])
    #expect(wait.windowIDs == ["session"])
    #expect(wait.resumesAt > Date())
    model.quotaResume.ticker?.cancel()
    // Not due: nothing is typed.
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    // Cancelled by the user.
    model.forgetQuotaWait(id)
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("Once the quota is back, the session is told to go on, once")
  func resumes() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    workspace.reporter.reading = quota(spent: false)
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    let text = await typed(in: workspace)
    #expect(text.contains("The account's usage limit has lifted."))
    #expect(model.quotaResume.waits.isEmpty)
    #expect(model.quotaResume.resumes[id]?.count == 1)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace) == text)
  }

  /// The menu Claude Code 2.1.340 leaves over its prompt on a turn refused at the limit.
  private static let limitMenu =
    "What do you want to do?\r\n\r\n❯ 1. Stop and wait for limit to reset\r\n"
    + "  2. Wait here, then continue automatically shortly\r\n"
    + "  3. Your organization is out of usage credits. Contact your admin to add more.\r\n\r\n"
    + "Enter to confirm · Esc to cancel\r\n"

  private func terminal(of workspace: Workspace) async throws -> WorkspaceTerminal {
    try #require(
      await workspace.supervisor.session(for: workspace.session.id.agentTerminal)
        as? WorkspaceTerminal)
  }

  @Test("Claude Code's menu of the limit is closed once the quota is back, then the session told")
  func limitMenu() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let terminal = try await terminal(of: workspace)
    await terminal.print(Self.limitMenu)
    workspace.reporter.reading = quota(spent: false)
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await terminal.written == [TerminalKeys.escape])
    #expect(model.quotaResume.waits[id] != nil)
    // The menu closed, the prompt is back.
    await terminal.print("\u{1B}[2J\u{1B}[H")
    model.quotaResume.retries[id] = nil
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).contains("The account's usage limit has lifted."))
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("The menu of the limit is left as it is while the quota is spent")
  func limitMenuWhileSpent() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    try await terminal(of: workspace).print(Self.limitMenu)
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(try #require(model.quotaResume.waits[id]).resumesAt > Date())
  }

  @Test("A menu Escape does not close is left to the user, as is any other panel")
  func limitMenuLeft() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let terminal = try await terminal(of: workspace)
    workspace.reporter.reading = quota(spent: false)
    await terminal.print("Manage MCP servers\r\n❯ figma\r\nEnter to confirm · Esc to cancel\r\n")
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    await terminal.print("\u{1B}[2J\u{1B}[H" + Self.limitMenu)
    for _ in 0...QuotaResumeRules.maximumMenuDismissals {
      model.quotaResume.retries[id] = nil
      await model.resumeDueSessions()
    }
    #expect(
      await terminal.written
        == Array(repeating: TerminalKeys.escape, count: QuotaResumeRules.maximumMenuDismissals))
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("A turn taken unseen — the application closed — leaves nothing to go on with")
  func goneOnUnseen() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    workspace.reporter.reading = quota(spent: false)
    converse(in: workspace, endingOn: .userPrompt("Something else", attachments: []))
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("A key typed since, in a prompt that cannot be read, gives the session to the user")
  func unreadDraft() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    workspace.reporter.reading = quota(spent: false)
    model.setQuotaWait(dueWait(), for: id)
    try #require(model.pane(for: id)).noteKeyboardInput()
    // Just typed: only put off.
    await model.resumeDueSessions()
    #expect(model.quotaResume.waits[id] != nil)
    try await Task.sleep(for: .seconds(2.1))
    model.quotaResume.retries[id] = nil
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("A turn taken while the quota is asked leaves nothing to wait for")
  func turnDuringTheLookUp() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let turn = model.quotaResume.turns[id]
    var working = AgentActivityState(source: .structured)
    working.activity = .working
    model.activityDidChange(id, from: AgentActivityState(source: .structured), to: working)
    await model.waitForQuota(id, of: "stub", since: Date(), turn: turn)
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("Still spent at the reset, the session waits for the next one")
  func stillSpent() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(try #require(model.quotaResume.waits[id]).resumesAt > Date().addingTimeInterval(3_000))
  }

  @Test("A reading that fails, or a message the user is typing, only puts it off")
  func putOff() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    workspace.reporter.reading = .unavailable(.failed)
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(try #require(model.quotaResume.dueDate(of: id)) > Date())
    // What the user is told does not move.
    #expect(try #require(model.quotaResume.waits[id]).resumesAt < Date())

    workspace.reporter.reading = quota(spent: false)
    await model.usage?.quotas.signedIn("stub")
    model.setQuotaWait(nil, for: id)
    model.setQuotaWait(dueWait(), for: id)
    // Something of the application's is being typed into it.
    model.coordination.typing.insert(id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(try #require(model.quotaResume.dueDate(of: id)) > Date())
    #expect(model.quotaResume.resumes[id] == nil)
  }

  @Test("A turn refused at the limit makes the session wait, then go on over the CLI's notice")
  func turnRefused() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    var working = AgentActivityState(source: .structured)
    working.activity = .working
    let refused = refused(id)
    model.activityCells.set(refused, for: id)
    model.activityDidChange(id, from: working, to: refused)
    let deadline = ContinuousClock.now + .seconds(30)
    while model.quotaResume.waits[id] == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.quotaResume.waits[id]?.windowIDs == ["session"])
    model.quotaResume.ticker?.cancel()

    workspace.reporter.reading = quota(spent: false)
    await model.usage?.quotas.signedIn("stub")
    // Any other message still waits for the user.
    #expect(await model.typingBlock(of: id) == .awaitingUser)
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).contains("usage limit has lifted"))
  }

  @Test("Refused three times in a row, the session is left as it is")
  func attempts() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    model.quotaResume.resumes[id] = (QuotaResumeRules.maximumAttempts, Date())
    await model.waitForQuota(id, of: "stub", since: Date())
    #expect(model.quotaResume.waits.isEmpty)
    // Refused hours after the last one: it worked meanwhile.
    model.quotaResume.resumes[id] = (
      QuotaResumeRules.maximumAttempts, Date().addingTimeInterval(-3_600)
    )
    await model.waitForQuota(id, of: "stub", since: Date())
    #expect(model.quotaResume.waits[id] != nil)
    model.quotaResume.ticker?.cancel()
  }

  @Test("A sub-agent's notice taken at the limit as a turn never run holds nothing back (#779)")
  func noticeAfterRefusal() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let terminal = try await terminal(of: workspace)
    await terminal.print(Self.limitMenu)
    // Claude Code's turn ends on the refusal at rest…
    let working = AgentActivityMachine.reduce(
      AgentActivityState(source: .structured), .signal(.promptSubmitted(byUser: true)),
      context: AgentActivityContext(now: Date(), isVisible: false))
    let idle = AgentActivityMachine.reduce(
      working, .signal(.turnEnded), context: AgentActivityContext(now: Date(), isVisible: false))
    model.activityCells.set(idle, for: id)
    model.activityDidChange(id, from: working, to: idle)
    // …then takes a sub-agent's notice as a turn it never runs: no request, no end.
    let notice = AgentActivityMachine.reduce(
      idle, .signal(.promptSubmitted(byUser: false)),
      context: AgentActivityContext(now: Date(), isVisible: false))
    #expect(notice.promptActivity == .working)
    model.activityCells.set(notice, for: id)
    model.activityDidChange(id, from: idle, to: notice)
    let deadline = ContinuousClock.now + .seconds(30)
    while model.quotaResume.waits[id] == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.quotaResume.waits[id]?.windowIDs == ["session"])
    model.quotaResume.ticker?.cancel()

    // The quota back: the menu is closed, then the session told to go on.
    workspace.reporter.reading = quota(spent: false)
    await model.usage?.quotas.signedIn("stub")
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await terminal.written == [TerminalKeys.escape])
    await terminal.print("\u{1B}[2J\u{1B}[H")
    model.quotaResume.retries[id] = nil
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).contains("The account's usage limit has lifted."))
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("A notice's turn the CLI runs after all is not typed over (#779)")
  func noticeTurnRuns() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let terminal = try await terminal(of: workspace)
    await terminal.print("● Working…\r\n\r\n❯ \r\n  esc to interrupt\r\n")
    let notice = AgentActivityMachine.reduce(
      AgentActivityState(source: .structured), .signal(.promptSubmitted(byUser: false)),
      context: AgentActivityContext(now: Date(), isVisible: false))
    model.activityCells.set(notice, for: id)
    workspace.reporter.reading = quota(spent: false)
    await model.usage?.quotas.signedIn("stub")
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(try #require(model.quotaResume.dueDate(of: id)) > Date())
  }

  @Test("Two turns refused in a row: the session waits, for the second")
  func refusedTwice() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let refused = refused(id)
    var working = AgentActivityState(source: .structured)
    working.activity = .working
    model.activityCells.set(refused, for: id)
    model.activityDidChange(id, from: working, to: refused)
    model.activityDidChange(id, from: refused, to: working)
    model.activityDidChange(id, from: working, to: refused)
    let deadline = ContinuousClock.now + .seconds(30)
    while !model.fallingBackSessionIDs.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.quotaResume.waits[id] != nil)
    model.quotaResume.ticker?.cancel()
  }

  @Test(
    "Its usage never read, a session refused waits for the reset the refusal says, then goes on",
    arguments: [QuotaUnavailability.failed, .temporarilyUnavailable])
  func saidByTheRefusal(_ reason: QuotaUnavailability) async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    let terminal = try await terminal(of: workspace)
    workspace.reporter.reading = .unavailable(reason)
    await terminal.print(Self.limitMenu)
    converse(
      in: workspace,
      endingOn: .notice(.error("You've hit your 5-hour limit · resets 8:40pm (Europe/Paris)")))
    var working = AgentActivityState(source: .structured)
    working.activity = .working
    let idle = AgentActivityState(source: .structured)
    model.activityCells.set(idle, for: id)
    model.activityDidChange(id, from: working, to: idle)
    let deadline = ContinuousClock.now + .seconds(30)
    while model.quotaResume.waits[id] == nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let wait = try #require(model.quotaResume.waits[id])
    #expect(wait.windowIDs.isEmpty)
    model.quotaResume.ticker?.cancel()

    // The reset past, the account still not answering: the menu is closed, the session told.
    model.setQuotaWait(
      QuotaWait(
        providerID: "stub", windowIDs: [], resetsAt: Date().addingTimeInterval(-300),
        resumesAt: Date().addingTimeInterval(-120)), for: id)
    await model.resumeDueSessions()
    #expect(await terminal.written == [TerminalKeys.escape])
    await terminal.print("\u{1B}[2J\u{1B}[H")
    model.quotaResume.retries[id] = nil
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).contains("The account's usage limit has lifted."))
  }

  @Test("Signed out at the reset the refusal said, the session is not typed into")
  func signedOutAtTheReset() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    workspace.reporter.reading = .unavailable(.signedOut)
    model.setQuotaWait(
      QuotaWait(
        providerID: "stub", windowIDs: [], resetsAt: Date().addingTimeInterval(-300),
        resumesAt: Date().addingTimeInterval(-120)), for: id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(try #require(model.quotaResume.dueDate(of: id)) > Date())
  }

  @Test("Nothing is waited for while usage tracking is off")
  func trackingOff() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    model.usage?.quotas.isTrackingEnabled = { false }
    let refusal = ConversationEntry(
      id: "e", content: .notice(.error("You've hit your limit · resets 8:40pm (Europe/Paris)")))
    await model.waitForQuota(id, of: "stub", since: Date(), refusal: refusal)
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("The quota is asked again when it could not be read at the refusal")
  func readAgain() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    model.quotaResume.readingRetryDelay = .milliseconds(50)
    workspace.reporter.reading = .unavailable(.failed)
    let spent = quota(spent: true)
    let reporter = workspace.reporter
    let wait = Task { await model.waitForQuota(id, of: "stub", since: Date()) }
    while reporter.calls == 0 { await Task.yield() }
    reporter.reading = spent
    await model.usage?.quotas.signedIn("stub")
    await wait.value
    #expect(model.quotaResume.waits[id] != nil)
    model.quotaResume.ticker?.cancel()
  }

  @Test("A session whose agent does not run yet keeps its wait")
  func notRunningYet() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    workspace.reporter.reading = quota(spent: false)
    model.setQuotaWait(dueWait(), for: id)
    await workspace.supervisor.finish(id: id, state: .exited(code: 0))
    let deadline = ContinuousClock.now + .seconds(30)
    while model.launcher?.isRunning(id) == true, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    // As after a relaunch that restores it only once the user accepts.
    model.setQuotaWait(dueWait(), for: id)
    await model.resumeDueSessions()
    #expect(model.quotaResume.waits[id] != nil)
    #expect(try #require(model.quotaResume.dueDate(of: id)) > Date())
  }

  @Test("A turn that starts, a session closed and the switch turned off end the wait")
  func ends() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    await model.startQuotaResume()
    model.setQuotaWait(dueWait(), for: id)
    let idle = AgentActivityState(source: .structured)
    var working = idle
    working.activity = .working
    model.activityDidChange(id, from: idle, to: working)
    #expect(model.quotaResume.waits.isEmpty)

    model.setQuotaWait(dueWait(), for: id)
    model.quotaResume.isEnabled = false
    #expect(model.quotaResume.waits.isEmpty)
    await model.waitForQuota(id, of: "stub", since: Date())
    #expect(model.quotaResume.waits.isEmpty)

    model.quotaResume.isEnabled = true
    model.setQuotaWait(dueWait(), for: id)
    await model.close(id)
    #expect(model.quotaResume.waits.isEmpty)
  }

  @Test("The switch is on until it is turned off, and its choice is kept")
  func preference() throws {
    let suite = "vibe-quota-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let model = QuotaResumeModel(defaults: defaults)
    #expect(model.isEnabled)
    model.isEnabled = false
    #expect(!QuotaResumeModel(defaults: defaults).isEnabled)
  }
}
