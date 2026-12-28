import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeTerminalUI

@testable import VibePresentation
@testable import VibeUI

/// #915: a session keeps the approval mode its agent was started with. One still in Auto after
/// another choice says so, and restarts only when asked to.
@MainActor
@Suite("A session still in Auto after another choice", .timeLimit(.minutes(2)))
struct ApprovalNoticeTests {
  private static let stub = AgentProviderID("stub")
  private static let auto = ["--approve-for-me"]
  private static let manual = [
    "-a", "on-request", "-c", #"approvals_reviewer="user""#,
  ]

  private func session(_ name: String = "Audit", provider: String = "stub") -> WorkSession {
    let path = NSTemporaryDirectory().appending("vibe-approval-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return WorkSession(
      name: name,
      agent: SessionAgentConfiguration(providerID: provider, resumeIdentifier: "kept-identifier"),
      status: .closed, repositories: [RepositoryContext(path: path)])
  }

  /// A workspace whose sessions run, each started with its arguments, Auto chosen for the agent.
  private func running(
    _ sessions: [(WorkSession, [String])], history: String = "",
    store: any SessionRuntimeStateStore = EphemeralSessionRuntimeStateStore(),
    losesUserLimits: Bool = false
  ) async throws -> (AppModel, SessionLauncher, WorkspaceSupervisor) {
    let supervisor = WorkspaceSupervisor(history: Array(history.utf8))
    let repository = WorkspaceRepository(sessions: sessions.map(\.0))
    let registry = WorkspaceRegistry(providers: [
      WorkspaceProvider(), WorkspaceProvider(id: "other", name: "Other Agent"),
    ])
    let launcher = SessionLauncher(
      supervisor: supervisor, repository: repository, agents: registry,
      recorder: SessionRuntimeRecorder(store: store), viewportTimeout: .zero)
    let model = AppModel(
      repository: repository, agents: registry, launcher: launcher,
      approvalPreferences: InMemoryAgentApprovalPreferences(
        mode: .autoReview, provider: Self.stub))
    model.setApprovalMode(.autoReview, for: AgentProviderID("other"))
    await model.refreshAgents()
    for (session, arguments) in sessions {
      let plan = AgentLaunchPlan(
        providerID: AgentProviderID(session.agent?.providerID ?? ""),
        executablePath: "/usr/bin/true", arguments: arguments, environment: [:],
        workingDirectoryPath: try #require(RestartSession.workingDirectoryPath(of: session)),
        promptDelivery: .none, losesUserLimits: losesUserLimits)
      await launcher.launch(session: session, plan: plan)
    }
    await model.reload()
    return (model, launcher, supervisor)
  }

  @Test("Said once Auto is no longer chosen, by the sessions of that agent started in it only")
  func saidByThoseConcerned() async throws {
    let auto = session()
    let manual = session("Manual")
    let other = session("Other", provider: "other")
    let (model, _, supervisor) = try await running([
      (auto, Self.auto), (manual, Self.manual), (other, Self.auto),
    ])
    #expect(model.approvalNotice(for: auto.id) == nil)

    model.setApprovalMode(.manual, for: Self.stub)
    let notice = try #require(model.approvalNotice(for: auto.id))
    #expect(notice.agentName == "Stub Agent")
    #expect(notice.canRestart)
    #expect(!notice.isPending)
    #expect(notice.pendingDetail == nil)
    #expect(model.approvalNotice(for: manual.id) == nil)
    #expect(model.approvalNotice(for: other.id) == nil)

    // The CLI's own setting is not Auto either.
    model.setApprovalMode(nil, for: Self.stub)
    #expect(model.approvalNotice(for: auto.id) != nil)

    model.setApprovalMode(.autoReview, for: Self.stub)
    #expect(model.approvalNotice(for: auto.id) == nil)
    #expect(await supervisor.startCount == 3, "Nothing restarts by itself.")
  }

  @Test("Its restart waits for the agent, and is dropped once Auto is chosen again")
  func restartWaits() async throws {
    let subject = session()
    let (model, _, supervisor) = try await running([(subject, Self.auto)])
    model.setApprovalMode(.manual, for: Self.stub)

    // No activity is followed here: nothing says the agent is done.
    model.restartForApproval(subject.id)
    #expect(model.approvalNotice(for: subject.id)?.isPending == true)
    #expect(model.approvalNotice(for: subject.id)?.pendingDetail?.contains("Stub Agent") == true)
    await model.restartPendingUpdates()
    #expect(model.pendingApprovalRestarts == [subject.id])
    #expect(await supervisor.startCount == 1)

    model.setApprovalMode(.autoReview, for: Self.stub)
    await model.restartPendingUpdates()
    #expect(model.pendingApprovalRestarts.isEmpty)
    #expect(await supervisor.startCount == 1)
  }

  @Test("At rest, the agent restarts on its conversation, and the notice goes")
  func restarts() async throws {
    let subject = session()
    let (model, launcher, supervisor) = try await running(
      [(subject, Self.auto)], history: "\r\n› Ask Codex to do anything\r\n")
    model.setApprovalMode(.manual, for: Self.stub)
    model.activityCells.set(AgentActivityState(activity: .idle), for: subject.id)

    model.pendingApprovalRestarts.insert(subject.id)
    await model.restartPendingUpdates()

    #expect(await supervisor.startCount == 2)
    #expect(await supervisor.lastSpec?.arguments == ["--resume", "kept-identifier"])
    #expect(launcher.launchApprovals[subject.id] == .cli)
    #expect(model.approvalNotice(for: subject.id) == nil)
    #expect(model.pendingApprovalRestarts.isEmpty)
  }

  @Test("Put away, it comes back with another choice only")
  func closed() async throws {
    let subject = session()
    let (model, _, _) = try await running([(subject, Self.auto)])
    model.setApprovalMode(.manual, for: Self.stub)
    model.restartForApproval(subject.id)
    model.closeApprovalNotice(subject.id)
    #expect(model.approvalNotice(for: subject.id) == nil)
    #expect(model.pendingApprovalRestarts.isEmpty)
    model.setApprovalMode(nil, for: Self.stub)
    #expect(model.approvalNotice(for: subject.id) != nil)
  }

  @Test("Limits of the user's that could not be kept are said, until put away")
  func lostLimits() async throws {
    let subject = session()
    let store = EphemeralSessionRuntimeStateStore()
    let (model, launcher, _) = try await running(
      [(subject, Self.manual)], store: store, losesUserLimits: true)
    let notice = try #require(model.approvalNotice(for: subject.id))
    #expect(notice.reason == .losesUserLimits)
    #expect(notice.title.contains("Stub Agent"))
    #expect(!notice.canRestart)
    let record = try #require(await store.read()?.sessions.first)
    #expect(record.losesUserLimits)
    #expect(record.awaiting("later").losesUserLimits)
    let data = try JSONEncoder().encode(record)
    #expect(try JSONDecoder().decode(SessionRuntimeRecord.self, from: data) == record)

    model.closeApprovalNotice(subject.id)
    #expect(model.approvalNotice(for: subject.id) == nil)
    #expect(launcher.sessionsWithoutUserLimits.isEmpty)
  }

  @Test("The mode is written down for the next Polyvibe, and forgotten with the agent")
  func writtenDown() async throws {
    let subject = session()
    let store = EphemeralSessionRuntimeStateStore()
    let (_, launcher, supervisor) = try await running([(subject, Self.auto)], store: store)
    let record = try #require(await store.read()?.sessions.first)
    #expect(record.approval == .automatic)
    #expect(record.awaiting("later").approval == .automatic)
    let data = try JSONEncoder().encode(record)
    #expect(try JSONDecoder().decode(SessionRuntimeRecord.self, from: data) == record)
    let older = #"{"sessionID":"\#(subject.id.rawValue.uuidString)","approval":"unheard-of"}"#
    #expect(
      try JSONDecoder().decode(SessionRuntimeRecord.self, from: Data(older.utf8)).approval == nil)

    await supervisor.finish(id: subject.id, state: .exited(code: 0))
    while launcher.launchApprovals[subject.id] != nil {
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
