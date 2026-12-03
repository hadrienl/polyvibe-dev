import Foundation
import Testing
import VibeApplication
import VibeDomain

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
    return Workspace(model: model, supervisor: supervisor, session: session, reporter: reporter)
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
    #expect(model.quotaResume.attempts[id] == 1)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace) == text)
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
    #expect(try #require(model.quotaResume.waits[id]).resumesAt > Date())

    workspace.reporter.reading = quota(spent: false)
    await model.usage?.quotas.signedIn("stub")
    model.setQuotaWait(dueWait(), for: id)
    // Something of the application's is being typed into it.
    model.coordination.typing.insert(id)
    await model.resumeDueSessions()
    #expect(await typed(in: workspace).isEmpty)
    #expect(try #require(model.quotaResume.waits[id]).resumesAt > Date())
    #expect(model.quotaResume.attempts[id] == 0)
  }

  @Test("A turn refused at the limit makes the session wait, then go on over the CLI's notice")
  func turnRefused() async throws {
    let workspace = try await makeWorkspace()
    let (model, id) = (workspace.model, workspace.session.id)
    var working = AgentActivityState(source: .structured)
    working.activity = .working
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
    model.quotaResume.attempts[id] = QuotaResumeRules.maximumAttempts
    await model.waitForQuota(id, of: "stub", since: Date())
    #expect(model.quotaResume.waits.isEmpty)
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
    await model.resumeDueSessions()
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
