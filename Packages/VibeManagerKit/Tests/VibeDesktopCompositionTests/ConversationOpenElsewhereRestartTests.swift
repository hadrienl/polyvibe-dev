import Foundation
import Testing
import VibeApplication
import VibeDomain
import VibeTerminal
import VibeTerminalReading

@testable import VibeDesktopComposition
@testable import VibePresentation

/// A session whose conversation another program holds open (#943), restarted in a real terminal: on
/// Windows, what the agent says is drawn again by the pseudoconsole.
@MainActor
@Suite("Restarting a conversation open in another program", .serialized, .timeLimit(.minutes(2)))
struct ConversationOpenElsewhereRestartTests {
  private static let refusal =
    "ERROR: Failed to resume session from rollout-2026-01-01T00-00-00-0199-kept.jsonl: "
    + "thread/resume failed during TUI bootstrap: thread/resume failed: "
    + "thread 0199-kept already has an active writer"

  private struct Workspace {
    let folder: URL
    let agent: RefusingAgent
    let model: AppModel
    let sessions: [WorkSession]
    var session: WorkSession { sessions[0] }
  }

  private func workspace(
    saying text: String, names: [String] = ["Webhook"]
  ) async throws -> Workspace {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("VibeOpenElsewhere-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sessions = names.map { name in
      WorkSession(
        name: name,
        agent: SessionAgentConfiguration(providerID: "codex", resumeIdentifier: "0199-kept"),
        status: .closed, createdAt: Date(timeIntervalSince1970: 1_699_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        closedAt: Date(timeIntervalSince1970: 1_700_000_000),
        repositories: [RepositoryContext(path: folder.path)])
    }
    let agent = try RefusingAgent(saying: text, in: folder)
    let store = Store(sessions)
    let agents = OneAgent(agent: agent)
    let launcher = SessionLauncher(
      supervisor: PTYTerminalSupervisor(), repository: store, agents: agents,
      viewportTimeout: .zero, screenReading: .swiftTerm, refuseLink: {})
    let themes = ConversationThemesModel(
      isFontInstalled: { _ in true }, fontsDidChange: {}, announce: { _ in })
    let model = AppModel(
      repository: store, agents: agents, launcher: launcher, clock: StillClock(),
      conversations: ConversationWorkspace(
        themes: themes, makeModel: { ConversationModel(sessionID: $0, measureUnits: { _ in [] }) },
        releaseSaid: {}),
      platform: .desktop(DesktopHooks()))
    await model.reload()
    return Workspace(folder: folder, agent: agent, model: model, sessions: sessions)
  }

  private func wait(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(40)
    while !condition() {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @Test("It is said, nothing is relaunched, and the next restart resumes the same conversation")
  func openElsewhere() async throws {
    let workspace = try await workspace(saying: Self.refusal)
    defer { try? FileManager.default.removeItem(at: workspace.folder) }
    let model = workspace.model
    let id = workspace.session.id
    let questions = WindowQuestions(model: model, sidebar: SidebarPresentation(model: model))

    for attempt in 1...2 {
      await model.restart(id)
      try await wait { model.restartFailure != nil }
      #expect(model.restartFailure?.sessionID == id)
      #expect(model.resumeRefusals.isEmpty)
      #expect(model.pendingRestart == nil, "No new conversation is offered.")
      let question = try #require(questions.current)
      #expect(question.title == ConversationOpenElsewhere.message(sessionName: "Webhook"))
      #expect(question.message == ConversationOpenElsewhere.suggestion)
      #expect(question.answers.count == 1)
      #expect(
        await workspace.agent.resumed.identifiers == Array(repeating: "0199-kept", count: attempt))
      questions.answer(0, to: question)
      #expect(model.restartFailure == nil)
      try await wait { model.launcher?.isRunning(id) == false }
    }
  }

  @Test("Restarted together or resumed at launch, each session is told, one after the other")
  func several() async throws {
    // The same name: each is a question of its own all the same.
    let names = ["Webhook", "Webhook"]
    let workspace = try await workspace(saying: Self.refusal, names: names)
    defer { try? FileManager.default.removeItem(at: workspace.folder) }
    let model = workspace.model
    let ids = workspace.sessions.map(\.id)

    let questions = WindowQuestions(model: model, sidebar: SidebarPresentation(model: model))

    func told() async throws -> Set<SessionID> {
      var told: Set<SessionID> = []
      var asked: Set<String> = []
      while told.count < names.count {
        try await wait { model.restartFailure != nil }
        told.insert(try #require(model.restartFailure?.sessionID))
        let question = try #require(questions.current)
        asked.insert(question.id)
        questions.answer(0, to: question)
      }
      #expect(asked.count == names.count)
      #expect(model.restartFailure == nil)
      #expect(model.resumeRefusals.isEmpty)
      return told
    }

    for id in ids { #expect(await model.restartInBatch(id) == .done) }
    #expect(try await told() == Set(ids))

    try await wait { ids.allSatisfy { model.launcher?.isRunning($0) == false } }
    await model.beginRestore(SessionRestoreIntent(sessionIDs: ids))
    #expect(try await told() == Set(ids))
  }

  @Test("A conversation the agent no longer has is still remembered as refused, and not announced")
  func otherRefusal() async throws {
    let workspace = try await workspace(saying: "No conversation found: 0199-kept")
    defer { try? FileManager.default.removeItem(at: workspace.folder) }
    let model = workspace.model
    await model.restart(workspace.session.id)
    try await wait { model.resumeRefusals.contains(workspace.session.id) }
    // The time its output takes to be read.
    try await Task.sleep(for: .seconds(1))
    #expect(model.resumeRefusals.contains(workspace.session.id))
    #expect(model.restartFailure == nil)
  }
}

/// Stands still: a machine slower than the probation would make any exit an ordinary one.
private struct StillClock: SessionClock {
  func now() -> Date { Date(timeIntervalSince1970: 1_800_000_000) }
}

private actor Resumed {
  private(set) var identifiers: [String] = []
  func note(_ identifier: String) { identifiers.append(identifier) }
}

/// Says `text` and ends with 1, whatever it is given to resume.
private struct RefusingAgent: AgentProvider {
  let resumed = Resumed()
  private let script: URL

  init(saying text: String, in folder: URL) throws {
    #if os(Windows)
      script = folder.appendingPathComponent("agent.cmd")
      try "@echo off\r\necho \(text)\r\nexit /b 1\r\n"
        .write(to: script, atomically: true, encoding: .utf8)
    #else
      script = folder.appendingPathComponent("agent.sh")
      try "echo '\(text)'\nexit 1\n".write(to: script, atomically: true, encoding: .utf8)
    #endif
  }

  var descriptor: AgentDescriptor {
    AgentDescriptor(
      id: AgentProviderID("codex"), displayName: "Codex",
      capabilities: AgentCapabilities(supportsResume: true))
  }

  func availability(forceRefresh: Bool) async -> AgentAvailability {
    AgentAvailability(
      state: .available, installation: nil,
      diagnostic: AgentDiagnostic(
        providerID: descriptor.id, providerName: descriptor.displayName, state: .available,
        summary: "Ready.", probedAt: Date(timeIntervalSince1970: 0), remediations: []))
  }

  func models() async -> [AgentModel] { [] }

  func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    if case .identifier(let identifier) = request.resume { await resumed.note(identifier) }
    #if os(Windows)
      let executable = script.path.replacingOccurrences(of: "/", with: #"\"#)
      let arguments: [String] = []
    #else
      let (executable, arguments) = ("/bin/sh", [script.path])
    #endif
    return AgentLaunchPlan(
      providerID: descriptor.id, executablePath: executable, arguments: arguments,
      environment: ProcessInfo.processInfo.environment,
      workingDirectoryPath: request.workingDirectoryPath, promptDelivery: .none)
  }
}

private struct OneAgent: AgentProviderResolving {
  let agent: RefusingAgent

  func descriptors() async -> [AgentDescriptor] { [agent.descriptor] }
  func provider(id: AgentProviderID) async -> (any AgentProvider)? {
    id == agent.descriptor.id ? agent : nil
  }
  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] {
    [agent.descriptor.id: await agent.availability(forceRefresh: forceRefresh)]
  }
}

private actor Store: SessionRepository {
  private var stored: [WorkSession]

  init(_ sessions: [WorkSession]) { stored = sessions }
  func sessions() -> [WorkSession] { stored }
  func session(id: SessionID) -> WorkSession? { stored.first { $0.id == id } }
  func save(_ session: WorkSession) {
    guard let place = stored.firstIndex(where: { $0.id == session.id }) else { return }
    stored[place] = session
  }
}
