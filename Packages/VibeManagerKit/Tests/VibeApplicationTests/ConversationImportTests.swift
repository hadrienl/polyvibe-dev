import Foundation
import Testing
import VibeApplication
import VibeDomain

@Suite("Importing the conversations of the agents' own CLIs (#693)")
struct ConversationImportTests {
  private static let source = "0f7e6d5c-4b3a-2190-8765-43210fedcba9"
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func conversation(
    identifier: String = source, provider: String = "stub", harness: String? = nil,
    folder: String = "/work/app", title: String = "Fix the webhook",
    lastActivity: Date = Date(timeIntervalSince1970: 1_799_990_000)
  ) -> ImportableConversation {
    ImportableConversation(
      providerID: provider, harnessID: harness, identifier: identifier, folderPath: folder,
      title: title, lastActivity: lastActivity)
  }

  private func subject(_ repository: SpyRepository) -> ImportConversations {
    ImportConversations(
      repository: repository, now: { Self.now }, worktreeRepository: { _ in nil })
  }

  @Test("A conversation becomes a session waiting in its folder, started, its agent stopped")
  func makesAWaitingSession() async throws {
    let repository = SpyRepository()

    let made = try await subject(repository)([
      conversation(provider: "claude-work", harness: "claude-code")
    ])

    let session = try #require(made.first)
    #expect(session.name == "Fix the webhook")
    #expect(session.taskStatus == .waiting)
    #expect(session.status == .closed)
    #expect(session.hasEverStarted)
    #expect(session.repositories.map(\.path) == ["/work/app"])
    #expect(session.agent?.providerID == "claude-work")
    #expect(session.agent?.harnessID == "claude-code")
    #expect(session.agent?.resumeIdentifier == Self.source)
    #expect(session.agent?.copiedFromIdentifier == Self.source)
    #expect(session.agent?.resumesOnCopy == true)
    #expect(session.conversationIdentifiers == [Self.source])
    #expect(await repository.stored.count == 1)
    try session.validate()
  }

  @Test("A conversation without a title is named after its folder")
  func untitled() async throws {
    let made = try await subject(SpyRepository())([conversation(title: "  ")])
    #expect(made.first?.name == "app")
  }

  @Test("The oldest is stored first, so that the newest ends up at the top")
  func order() async throws {
    let made = try await subject(SpyRepository())([
      conversation(identifier: "b", lastActivity: Date(timeIntervalSince1970: 2)),
      conversation(identifier: "a", lastActivity: Date(timeIntervalSince1970: 1)),
    ])
    #expect(made.map(\.agent?.resumeIdentifier) == ["a", "b"])
  }

  @Test("An imported session is restarted on a copy of its conversation")
  func restartsOnACopy() async throws {
    let session = try #require(try await subject(SpyRepository())([conversation()]).first)
    let repository = SpyRepository(sessions: [session])
    let restart = RestartSession(
      repository: repository,
      agents: RestorationRegistry(providers: [RestorationProvider()]),
      folders: RestorationFolders(status: .usable))

    let outcome = try await restart(id: session.id)

    #expect(outcome.plan.arguments.prefix(2) == ["--fork", Self.source])
    #expect(!outcome.plan.arguments.contains("--resume"))
  }

  @Test("Once the copy has its own identifier, it is resumed in place")
  func copyResumedInPlace() async throws {
    var session = try #require(try await subject(SpyRepository())([conversation()]).first)
    session.agent?.resumeIdentifier = "1a2b3c4d-0000-4000-8000-000000000001"
    #expect(session.agent?.resumesOnCopy == false)
    let repository = SpyRepository(sessions: [session])
    let restart = RestartSession(
      repository: repository,
      agents: RestorationRegistry(providers: [RestorationProvider()]),
      folders: RestorationFolders(status: .usable))

    let outcome = try await restart(id: session.id)

    #expect(
      outcome.plan.arguments.prefix(2) == ["--resume", "1a2b3c4d-0000-4000-8000-000000000001"])
    // The original is still known, so that it is not offered again.
    #expect(session.conversationIdentifiers.contains(Self.source))
  }

  @Test("A model switch that goes on with an imported conversation still resumes it on a copy")
  func switchKeepsTheCopy() async throws {
    let session = try #require(try await subject(SpyRepository())([conversation()]).first)
    let switched = AgentSwitchPlan(
      session: session, target: AgentTarget(providerID: "stub", modelID: "other"),
      targetName: "Stub",
      plan: AgentLaunchPlan(
        providerID: AgentProviderID("stub"), executablePath: "/bin/stub", arguments: [],
        environment: [:], workingDirectoryPath: "/work/app", promptDelivery: .none),
      mode: .resumeWithModel(identifier: Self.source))

    #expect(switched.nextConfiguration.copiedFromIdentifier == Self.source)
    #expect(switched.nextConfiguration.resumesOnCopy)
  }

  @Test("A conversation a session left behind is still its own, never offered for import")
  func formerConversationsKnown() async throws {
    let session = try #require(try await subject(SpyRepository())([conversation()]).first)
    let repository = SpyRepository(sessions: [session])
    let record = RecordAgentResumeIdentifier(repository: repository)

    try await record(sessionID: session.id, identifier: "copy-1")
    try await record(sessionID: session.id, identifier: "fresh-2")

    let updated = try #require(try await repository.session(id: session.id))
    #expect(updated.agent?.resumeIdentifier == "fresh-2")
    #expect(updated.agent?.formerResumeIdentifiers == [Self.source, "copy-1"])
    #expect(updated.conversationIdentifiers == [Self.source, "copy-1", "fresh-2"])
  }

  @Test("A resume request is a copy only while the conversation is still the other tool's")
  func resumeRequest() {
    var agent = SessionAgentConfiguration(
      providerID: "stub", resumeIdentifier: "x", copiedFromIdentifier: "x")
    #expect(AgentResumeRequest.resuming("x", of: agent) == .copy("x"))
    agent.resumeIdentifier = "y"
    #expect(AgentResumeRequest.resuming("y", of: agent) == .identifier("y"))
    agent.copiedFromIdentifier = nil
    #expect(AgentResumeRequest.resuming("y", of: agent) == .identifier("y"))
  }
}

private actor SpyRepository: SessionRepository {
  private(set) var stored: [WorkSession]

  init(sessions: [WorkSession] = []) { stored = sessions }

  func sessions() throws -> [WorkSession] { stored }
  func session(id: SessionID) throws -> WorkSession? { stored.first { $0.id == id } }
  func save(_ session: WorkSession) throws {
    stored.removeAll { $0.id == session.id }
    stored.append(session)
  }
  func mutate(id: SessionID, _ transform: @Sendable (inout WorkSession) throws -> Void) throws
    -> WorkSession?
  {
    guard let index = stored.firstIndex(where: { $0.id == id }) else { return nil }
    try transform(&stored[index])
    return stored[index]
  }
  func reorder(_ ranks: [SessionID: Int]) throws {}
}
