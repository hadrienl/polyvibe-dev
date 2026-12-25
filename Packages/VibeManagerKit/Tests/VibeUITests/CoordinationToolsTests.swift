import AppKit
import Foundation
import Testing
import VibeApplication
import VibeBrowser
import VibeConversationUI
import VibeDomain
import VibePersistence

@testable import VibePresentation
@testable import VibeUI

/// A voice that says nothing and keeps what it was asked to say.
final class SilentVoice: SpeechSynthesizing, @unchecked Sendable {
  private let lock = NSLock()
  private let installed: Bool
  private var said: [String] = []

  init(installed: Bool) { self.installed = installed }

  var spoken: [String] { lock.withLock { said } }
  func installedSize() -> Int64? { installed ? 900 : nil }
  var downloadSize: Int64 { 1_000 }
  func download(progress: @escaping @Sendable (Double) -> Void) async throws {}
  func prepare() async throws {}
  func prepare(voice _: SpeechVoice, language _: SpeechLanguage) async throws {}
  func speak(_ text: String, voice _: SpeechVoice, language _: SpeechLanguage) async throws {
    lock.withLock { said.append(text) }
  }
  func remove() async throws {}
}

actor CoordinationRepository: SessionRepository {
  private var stored: [WorkSession]

  init(_ sessions: [WorkSession]) {
    stored = sessions
  }

  func sessions() -> [WorkSession] { stored }

  func session(id: SessionID) -> WorkSession? {
    stored.first { $0.id == id }
  }

  func save(_ session: WorkSession) {
    if let index = stored.firstIndex(where: { $0.id == session.id }) {
      stored[index] = session
    } else {
      stored.append(session)
    }
  }

  func reorder(_ ranks: [SessionID: Int]) {
    for index in stored.indices {
      if let rank = ranks[stored[index].id] { stored[index].rank = rank }
    }
  }
}

private struct OneAgent: AgentProvider {
  var descriptor = AgentDescriptor(
    id: AgentProviderID("claude-code"), displayName: "Claude Code",
    capabilities: AgentCapabilities(
      supportsModelSelection: true, supportsInitialPrompt: true, supportsResume: true))

  func availability(forceRefresh: Bool) async -> AgentAvailability {
    AgentAvailability(
      state: .available, installation: nil,
      diagnostic: AgentDiagnostic(
        providerID: descriptor.id, providerName: descriptor.displayName, state: .available,
        summary: "ready", probedAt: Date(timeIntervalSince1970: 0), remediations: []))
  }

  func models() async -> [AgentModel] {
    [AgentModel(id: "opus", displayName: "Opus", isDefault: true)]
  }

  func launchPlan(for request: AgentLaunchRequest) async throws -> AgentLaunchPlan {
    AgentLaunchPlan(
      providerID: descriptor.id, executablePath: "/usr/bin/true", arguments: [],
      environment: [:], workingDirectoryPath: request.workingDirectoryPath, promptDelivery: .none)
  }
}

extension OneAgent {
  /// A second account of Claude Code (#478).
  static let secondAccount = OneAgent(
    descriptor: AgentDescriptor(
      id: AgentProviderID(AgentAccount.providerPrefix + "00000000-0000-0000-0000-000000000478"),
      displayName: "Claude Work", capabilities: OneAgent().descriptor.capabilities))
}

private struct OneAgentRegistry: AgentProviderResolving {
  var agents = [OneAgent()]

  func descriptors() async -> [AgentDescriptor] { agents.map(\.descriptor) }

  func provider(id: AgentProviderID) async -> (any AgentProvider)? {
    agents.first { $0.descriptor.id == id }
  }

  func availabilities(forceRefresh: Bool) async -> [AgentProviderID: AgentAvailability] {
    var all: [AgentProviderID: AgentAvailability] = [:]
    for agent in agents {
      all[agent.descriptor.id] = await agent.availability(forceRefresh: forceRefresh)
    }
    return all
  }
}

@MainActor
@Suite("A coordinator's tools, on the workspace (#352)")
struct CoordinationToolsTests {
  let parent = WorkSession(
    name: "V2", status: .closed, createdAt: Date(timeIntervalSince1970: 0),
    updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .doing, rank: 0,
    coordination: .coordinator)
  let other = WorkSession(
    name: "Other", createdAt: Date(timeIntervalSince1970: 0),
    updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .doing, rank: 3,
    coordination: .coordinator)
  let alone = WorkSession(
    name: "Alone", createdAt: Date(timeIntervalSince1970: 0),
    updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .doing, rank: 4)

  private func child(
    _ name: String, of coordinator: WorkSession, rank: Int, status: SessionTaskStatus = .todo
  ) -> WorkSession {
    WorkSession(
      name: name, createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), taskStatus: status, rank: rank,
      coordination: .child(of: coordinator.id))
  }

  private func makeModel(
    _ extra: [WorkSession] = [], agents: any AgentProviderResolving = OneAgentRegistry(),
    coordination: CoordinationModel = CoordinationModel()
  ) async -> AppModel {
    let model = AppModel(
      repository: CoordinationRepository([parent, other, alone] + extra),
      agents: agents,
      layout: WorkspaceLayoutController(
        store: RecordingLayoutStore(
          layout: WorkspaceLayout(sessionFilter: SessionFilter(column: .doing, sort: .manual))),
        saveDelay: .zero),
      coordination: coordination)
    await model.load()
    return model
  }

  private func call(
    _ model: AppModel, _ tool: String, _ arguments: JSONValue = [:], as caller: SessionID
  ) async -> BrowserToolResult {
    await model.runCoordinationTool(tool, arguments: arguments, caller: caller)
  }

  private func text(_ result: BrowserToolResult) -> String {
    result.content.compactMap {
      if case .text(let text) = $0 { return text }
      return nil
    }.joined()
  }

  @Test("A session coordination is off for is refused every tool, and told to ask the user")
  func coordinationOff() async {
    let model = await makeModel()
    let result = await call(model, "sessions_list", as: alone.id)
    #expect(result.isError)
    #expect(text(result) == CoordinationRefusal.coordinationOff.message)
  }

  @Test("A child is refused every tool: coordination is one level deep")
  func childRefused() async {
    let mine = child("#351", of: parent, rank: 1)
    let model = await makeModel([mine])
    let result = await call(model, "sessions_list", as: mine.id)
    #expect(text(result) == CoordinationRefusal.childCannotCoordinate.message)
  }

  @Test("Any session of an agent that can coordinate turns it on and off; a child cannot")
  func turnedOnAndOff() async throws {
    let ordinary = WorkSession(
      name: "Ordinary", agent: SessionAgentConfiguration(providerID: "claude-code"),
      createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 100),
      taskStatus: .doing, rank: 5)
    let mine = WorkSession(
      name: "#351", agent: SessionAgentConfiguration(providerID: "claude-code"),
      createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 100),
      taskStatus: .todo, rank: 1,
      coordination: .child(of: parent.id))
    let model = await makeModel([ordinary, mine])
    #expect(model.composerCoordination(for: ordinary.id) == nil)
    model.coordination.coordinatingAgents = ["claude-code"]

    #expect(model.composerCoordination(for: ordinary.id)?.isOn == false)
    #expect(model.composerCoordination(for: mine.id) == nil)
    await model.setCoordinating(true, for: ordinary.id)
    #expect(model.isCoordinator(ordinary.id))
    #expect(!(await call(model, "sessions_list", as: ordinary.id)).isError)
    // Its agent not running, its next launch gives the instructions: nothing is said.
    #expect(model.takeCoordinationNotice(for: ordinary.id) == nil)

    await model.setCoordinating(true, for: mine.id)
    #expect(!model.isCoordinator(mine.id))

    await model.setCoordinating(false, for: ordinary.id)
    #expect(!model.isCoordinator(ordinary.id))
  }

  @Test("Children stay under a coordinator turned off, still folded and summed up")
  func turnedOffKeepsChildren() async throws {
    let mine = child("#351", of: parent, rank: 1)
    let model = await makeModel([mine])
    model.coordination.coordinatingAgents = ["claude-code"]
    await model.setCoordinating(false, for: parent.id)
    let stored = try #require(model.sessions.first { $0.id == parent.id })
    #expect(!model.isCoordinator(parent.id))
    #expect(model.showsAsCoordinator(stored))
    #expect(model.coordinator(of: mine)?.id == parent.id)
  }

  @Test("Turned on while the agent ran, the first answer of a tool gives the rules, once")
  func owedRules() async {
    let model = await makeModel()
    model.coordination.owedRules.insert(parent.id)
    let refused = await call(model, "session_read", ["id": "nothing"], as: parent.id)
    #expect(!text(refused).contains(CoordinatorInstructions.text))
    let first = text(await call(model, "sessions_list", as: parent.id))
    #expect(first.contains(CoordinatorInstructions.text))
    #expect(first.hasSuffix("You have no child session yet."))
    let second = text(await call(model, "sessions_list", as: parent.id))
    #expect(second == "You have no child session yet.")
  }

  @Test("What turning coordination on or off tells the agent goes with the next message, once")
  func notice() async {
    let model = await makeModel()
    model.coordination.notices[parent.id] = true
    #expect(model.takeCoordinationNotice(for: parent.id) == CoordinatorInstructions.turnedOn)
    #expect(model.takeCoordinationNotice(for: parent.id) == nil)
    model.coordination.notices[parent.id] = false
    #expect(model.takeCoordinationNotice(for: parent.id) == CoordinatorInstructions.turnedOff)
  }

  @Test("A coordinator lists its own children only, and reads another's as nothing")
  func cloisonnement() async {
    let mine = child("#351", of: parent, rank: 1)
    let theirs = child("#352", of: other, rank: 2)
    let model = await makeModel([mine, theirs])

    let list = text(await call(model, "sessions_list", as: parent.id))
    #expect(list.contains(mine.id.rawValue.uuidString))
    #expect(list.contains("\"link\""))
    #expect(!list.contains(theirs.id.rawValue.uuidString))

    let foreign = await call(
      model, "session_read", ["id": .string(theirs.id.rawValue.uuidString)], as: parent.id)
    #expect(foreign.isError)
    #expect(
      text(foreign)
        == CoordinationRefusal.unknownChild(theirs.id.rawValue.uuidString).message)
    let send = await call(
      model, "session_send",
      ["id": .string(theirs.id.rawValue.uuidString), "text": "hello"], as: parent.id)
    #expect(send.isError)
  }

  @Test("A coordinator's link to a child shows it; to a session gone, it stays put")
  func sessionLink() async throws {
    let mine = child("#351", of: parent, rank: 1)
    let model = await makeModel([mine])
    model.select(parent.id)
    let gone = try #require(URL(string: SessionLink.address(of: SessionID())))
    model.openLink(gone, from: parent.id, gesture: .click(alternate: false))
    #expect(model.selectedSessionID == parent.id)
    let link = try #require(URL(string: SessionLink.address(of: mine.id)))
    model.openLink(link, from: parent.id, gesture: .click(alternate: false))
    #expect(model.selectedSessionID == mine.id)
  }

  @Test("A child is created under its coordinator, marked, in To Do, and traced")
  func create() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("coordination-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await makeModel()

    let result = await call(
      model, "session_create",
      [
        "name": "#351 Dictation", "folder": .string(folder.path), "agent": "claude-code",
        "mission": "Implement #351.", "start": false,
      ], as: parent.id)

    #expect(!result.isError, "\(text(result))")
    let created = try #require(model.sessions.first { $0.name == "#351 Dictation" })
    #expect(created.coordination == .child(of: parent.id))
    #expect(created.taskStatus == .todo)
    #expect(created.initialPrompt == "[Coordinator “V2”] Implement #351.")
    // Not asked for: its agent will be started without the tool that publishes artifacts (#725).
    #expect(created.withoutArtifacts)
    // Listed under its coordinator, in the coordinator's column, not selected.
    #expect(model.visibleSessions.map(\.name).prefix(2) == ["V2", "#351 Dictation"])
    #expect(model.selectedSessionID != created.id)
  }

  private func coordinator(on agent: String) -> WorkSession {
    WorkSession(
      name: "Mother", agent: SessionAgentConfiguration(providerID: agent),
      createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 100),
      taskStatus: .doing, rank: 5, coordination: .coordinator)
  }

  /// Creates a child waiting in To Do, in a folder of its own, and gives the agent it was put on.
  private func childAgent(
    of mother: WorkSession, in model: AppModel, named agent: JSONValue?
  ) async throws -> String? {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("coordination-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let name = "Child \(UUID().uuidString)"
    var arguments: [String: JSONValue] = [
      "name": .string(name), "folder": .string(folder.path), "mission": "Fix it.", "start": false,
    ]
    arguments["agent"] = agent
    let result = await call(model, "session_create", .object(arguments), as: mother.id)
    #expect(!result.isError, "\(text(result))")
    return try #require(model.sessions.first { $0.name == name }).agent?.providerID
  }

  private let account = OneAgent.secondAccount.descriptor.id.rawValue
  private let twoAccounts = OneAgentRegistry(agents: [OneAgent(), .secondAccount])

  @Test("A child with no agent named, or a blank one, runs its coordinator's, on its account")
  func childStaysOnTheAccount() async throws {
    let onAccount = coordinator(on: account)
    let onDefault = coordinator(on: "claude-code")
    let model = await makeModel([onAccount, onDefault], agents: twoAccounts)

    #expect(try await childAgent(of: onAccount, in: model, named: nil) == account)
    #expect(try await childAgent(of: onAccount, in: model, named: .string("  ")) == account)
    #expect(try await childAgent(of: onDefault, in: model, named: nil) == "claude-code")
  }

  @Test("Another account the user asked for is still given, stray spaces and all")
  func namedAccountIsGiven() async throws {
    let mother = coordinator(on: "claude-code")
    let model = await makeModel([mother], agents: twoAccounts)

    #expect(try await childAgent(of: mother, in: model, named: .string(account)) == account)
    #expect(try await childAgent(of: mother, in: model, named: .string(" \(account) ")) == account)
  }

  @Test("A child publishes artifacts when its coordinator asks, or when the user lets every one")
  func artifacts() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("coordination-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func create(_ name: String, in model: AppModel, artifacts: Bool?) async throws -> WorkSession {
      let own = folder.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
      var arguments: [String: JSONValue] = [
        "name": .string(name), "folder": .string(own.path), "agent": "claude-code",
        "mission": "Write the report.", "start": false,
      ]
      if let artifacts { arguments["artifacts"] = .bool(artifacts) }
      let result = await call(model, "session_create", .object(arguments), as: parent.id)
      #expect(!result.isError, "\(text(result))")
      return try #require(model.sessions.first { $0.name == name })
    }
    let model = await makeModel()
    #expect(try await create("asked", in: model, artifacts: true).withoutArtifacts == false)
    #expect(try await create("refused", in: model, artifacts: false).withoutArtifacts)
    let listed = text(await call(model, "sessions_list", [:], as: parent.id))
    #expect(listed.contains(#""artifacts":true"#) || listed.contains(#""artifacts" : true"#))
    #expect(listed.contains(#""artifacts":false"#) || listed.contains(#""artifacts" : false"#))
    // Not a boolean: refused, since the choice cannot be changed afterwards.
    let own = folder.appendingPathComponent("text", isDirectory: true)
    try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
    let refused = await call(
      model, "session_create",
      [
        "name": "text", "folder": .string(own.path), "agent": "claude-code",
        "mission": "Write the report.", "start": false, "artifacts": "true",
      ], as: parent.id)
    #expect(refused.isError)
    #expect(text(refused).contains("artifacts is true or false."))
    // Settings › Coordination: every child, whatever its coordinator asked. Read at each launch,
    // so what the coordinator asked is kept as it was.
    model.coordination.childrenPublishArtifacts = true
    #expect(try await create("every", in: model, artifacts: nil).withoutArtifacts)
    let all = text(await call(model, "sessions_list", [:], as: parent.id))
    #expect(!all.contains(#""artifacts":false"#) && !all.contains(#""artifacts" : false"#))
  }

  @Test("session_create tells a coordinator it can leave the agent out")
  func agentIsOptional() {
    let tool = CoordinationToolCatalog.tools.first { $0.name == "session_create" }
    #expect(tool?.inputSchema["required"] == ["name", "folder", "mission"])
  }

  @Test("agents_list marks the coordinator's own agent, and every other as the user's to ask for")
  func listedAgentsAreMarked() async {
    let onDefault = coordinator(on: "claude-code")
    let onAccount = coordinator(on: account)
    let model = await makeModel([onDefault, onAccount], agents: twoAccounts)

    let fromDefault = text(await call(model, "agents_list", as: onDefault.id))
    #expect(fromDefault.contains("- claude-code: Claude Code (your own, the default for a child)"))
    #expect(fromDefault.contains("- \(account): Claude Work (only when the user asks for it)"))

    // The default account is another account too, seen from the second one.
    let fromAccount = text(await call(model, "agents_list", as: onAccount.id))
    #expect(fromAccount.contains("- claude-code: Claude Code (only when the user asks for it)"))
    #expect(fromAccount.contains("- \(account): Claude Work (your own, the default for a child)"))
  }

  @Test("A folder that does not exist is refused before anything is created")
  func missingFolder() async {
    let model = await makeModel()
    let result = await call(
      model, "session_create",
      ["name": "x", "folder": "/nowhere/at/all", "agent": "claude-code", "mission": "m"],
      as: parent.id)
    #expect(result.isError)
    #expect(model.sessions.count == 3)
  }

  @Test("A child is moved between columns, which the trace says")
  func move() async throws {
    let mine = child("#351", of: parent, rank: 1)
    let model = await makeModel([mine])
    let result = await call(
      model, "session_set_status",
      ["id": .string(mine.id.rawValue.uuidString), "status": "done"], as: parent.id)
    #expect(!result.isError, "\(text(result))")
    #expect(model.sessions.first { $0.id == mine.id }?.taskStatus == .done)
    let archived = await call(
      model, "session_set_status",
      ["id": .string(mine.id.rawValue.uuidString), "status": "archived"], as: parent.id)
    #expect(archived.isError)
  }

  @Test("An unreadable obligations register does not lock the coordinator out of its children")
  func unreadableObligations() async throws {
    let target = child("#212", of: parent, rank: 1)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{".utf8).write(to: folder.appendingPathComponent("obligations.json"))
    let model = await makeModel(
      [target], coordination: CoordinationModel(store: FileCoordinationStore(directory: folder)))
    let id = JSONValue.string(target.id.description)
    let close = await call(model, "session_close", ["id": id], as: parent.id)
    #expect(close.isError)
    #expect(text(close).contains("cannot be read"))
    let acknowledged = await call(
      model, "session_close", ["id": id, "acknowledge_pending": true], as: parent.id)
    #expect(!acknowledged.isError)
    let done = await call(model, "session_set_status", ["id": id, "status": "done"], as: parent.id)
    #expect(done.isError)
    let forced = await call(
      model, "session_set_status", ["id": id, "status": "done", "acknowledge_pending": true],
      as: parent.id)
    #expect(!forced.isError)
    #expect(model.sessions.first { $0.id == target.id }?.taskStatus == .done)
  }

  @Test("A validated transfer prevents completion after restarting the coordinator")
  func pendingTransfer() async throws {
    let source = child("#229", of: parent, rank: 1)
    let destination = child("#212", of: parent, rank: 2)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FileCoordinationStore(directory: folder)
    let model = await makeModel(
      [source, destination], coordination: CoordinationModel(store: store))
    let record = await call(
      model, "obligation_record",
      [
        "source": .string(source.id.description),
        "destination": .string(destination.id.description),
        "commit": "6c7ae1d5", "action": "Integrate in PR #233",
      ], as: parent.id)
    #expect(!record.isError)
    let obligations = try await store.obligations(for: parent.id)
    let obligation = try #require(obligations.first)
    let validation = await call(
      model, "obligation_update",
      [
        "id": .string(obligation.id.uuidString), "build_sha": "6c7ae1d5",
        "validation": "Validated on iPhone",
      ], as: parent.id)
    #expect(!validation.isError)
    let reopened = await makeModel(
      [source, destination],
      coordination: CoordinationModel(store: FileCoordinationStore(directory: folder)))
    let close = await call(
      reopened, "session_close", ["id": .string(destination.id.description)], as: parent.id)
    #expect(close.isError)
    #expect(text(close).contains("PR #233"))
    #expect(text(close).contains("Validated on iPhone"))
    let arguments: JSONValue = ["id": .string(destination.id.description), "status": "done"]
    let done = await call(reopened, "session_set_status", arguments, as: parent.id)
    #expect(done.isError)
    let resolved = await call(
      reopened, "obligation_update",
      [
        "id": .string(obligation.id.uuidString),
        "evidence": "Verified fix and test in PR #233 after squash",
      ], as: parent.id)
    #expect(!resolved.isError)
    #expect(!(await call(reopened, "session_set_status", arguments, as: parent.id)).isError)
    #expect(reopened.sessions.first { $0.id == destination.id }?.taskStatus == .done)
  }

  @Test(
    "speak says a short text with the user's voice, for any session, and answers once it is heard")
  func speak() async {
    let model = await makeModel()
    let voice = SilentVoice(installed: true)
    model.readAloud = ReadAloudController(
      synthesizer: voice,
      store: InMemorySpeechSettingsStore(
        settings: SpeechSettings(voice: .ryan, language: .french)))

    let result = await model.runVoiceTool(
      "speak", arguments: ["text": "Je voudrais utiliser votre Mac."])
    #expect(!result.isError, "\(text(result))")
    // Answered once the text is heard to its end.
    #expect(text(result) == "Read aloud in French, to its end.")
    #expect(voice.spoken == ["Je voudrais utiliser votre Mac."])
    model.readAloud?.stop()
  }

  @Test("speak refuses a text too long, an empty one, and a voice that is not installed (#771)")
  func speakRefuses() async {
    let model = await makeModel()
    let none = await model.runVoiceTool("speak", arguments: ["text": "Hello."])
    #expect(none.isError)
    #expect(text(none).contains("macOS 15"))

    let voice = SilentVoice(installed: false)
    model.readAloud = ReadAloudController(
      synthesizer: voice, store: InMemorySpeechSettingsStore())
    let missing = await model.runVoiceTool("speak", arguments: ["text": "Hello."])
    #expect(missing.isError)
    #expect(text(missing).contains("not installed"))

    model.readAloud = ReadAloudController(
      synthesizer: SilentVoice(installed: true), store: InMemorySpeechSettingsStore())
    let long = String(repeating: "a", count: VoiceToolCatalog.speakLimit + 1)
    let tooLong = await model.runVoiceTool("speak", arguments: ["text": .string(long)])
    #expect(tooLong.isError)
    let empty = await model.runVoiceTool("speak", arguments: ["text": "  "])
    #expect(empty.isError)
    let code = await model.runVoiceTool("speak", arguments: ["text": "```\nnpm test\n```"])
    #expect(code.isError)
    #expect(text(code).contains("nothing a voice can say"))
    #expect(voice.spoken.isEmpty)
  }

  @Test("The voice has a server of its own, and vibe-sessions no speak (#777)")
  func voiceServer() async {
    #expect(AgentToolServerDefinition.voice.tools.map(\.name) == ["speak"])
    // No longer listed there, still answered: an agent started before it moved calls it there.
    #expect(!AgentToolServerDefinition.coordination.tools.contains { $0.name == "speak" })
    #expect(AgentToolServerDefinition.coordination.knows(tool: "speak"))
    #expect(AgentToolServerDefinition.named("vibe-voice")?.name == "vibe-voice")
    let model = await makeModel()
    let other = await model.runVoiceTool("session_create", arguments: [:])
    #expect(other.isError)
    model.readAloud = ReadAloudController(
      synthesizer: SilentVoice(installed: true), store: InMemorySpeechSettingsStore())
    let viaSessions = await call(model, "speak", ["text": "Hello."], as: alone.id)
    #expect(!viaSessions.isError, "\(text(viaSessions))")
  }

  @Test("Calling the user marks the coordinator until it is shown")
  func callUser() async {
    let model = await makeModel()
    // On another session: the user is not looking at the coordinator.
    model.select(alone.id)
    let result = await call(model, "notify_user", ["message": "Approve the plan."], as: parent.id)
    #expect(!result.isError)
    #expect(model.isCallingUser(parent.id))
    #expect(model.summary(of: .doing).needsAttention)
    model.coordinationCallAnswered(parent.id)
    #expect(!model.isCallingUser(parent.id))
  }

  /// #417: the scene's phase did not change on coming back from another application, and the
  /// application believed itself behind for good — calling the user it was in front of.
  @Test("Coming back from another application answers the coordinator in front")
  func comingBackAnswers() async {
    let model = await makeModel()
    let center = NotificationCenter()
    model.observeApplicationActivation(in: center)
    // A second window asks again: still one observer of each.
    model.observeApplicationActivation(in: center)
    #expect(model.activationObservers.count == 2)
    model.select(parent.id)
    center.post(name: NSApplication.willResignActiveNotification, object: nil)
    let away = await call(model, "notify_user", ["message": "Approve the plan."], as: parent.id)
    #expect(!away.isError)
    #expect(model.isCallingUser(parent.id))

    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(!model.isCallingUser(parent.id))

    // Back in front after another trip away: the user reads the message on the coordinator.
    center.post(name: NSApplication.willResignActiveNotification, object: nil)
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    let back = await call(model, "notify_user", ["message": "Approve the plan."], as: parent.id)
    #expect(text(back) == "The user is looking at your session.")
    #expect(!model.isCallingUser(parent.id))
  }

  @Test("A wake-up is kept, within its bounds")
  func wake() async {
    let model = await makeModel()
    let refused = await call(
      model, "wake_after", ["minutes": 0, "reason": "check"], as: parent.id)
    #expect(refused.isError)
    let accepted = await call(
      model, "wake_after", ["minutes": 15, "reason": "check #351"], as: parent.id)
    #expect(!accepted.isError)
    #expect(model.coordination.wakes[parent.id]?.reason == "check #351")
    model.coordination.ticker?.cancel()
  }

  @Test("A folded coordinator hides its children in the sidebar")
  func fold() async {
    let mine = child("#351", of: parent, rank: 1)
    let model = await makeModel([mine])
    #expect(model.visibleSessions.map(\.name) == ["V2", "#351", "Other", "Alone"])
    model.setExpanded(false, coordinator: parent.id)
    #expect(model.displayedSessions.map(\.name) == ["V2", "Other", "Alone"])
    // Still listed: a child on screen keeps the selection when its coordinator folds.
    #expect(model.visibleSessions.map(\.name) == ["V2", "#351", "Other", "Alone"])
    // #351 is to do: neither counted with the sessions in progress, nor listed in To Do.
    #expect(model.summary(of: .doing).count == 3)
    #expect(model.summary(of: .todo).count == 0)
  }

  @Test("A tab counts the children at its own status, and a search every child it finds")
  func columnCountsOwnStatus() async {
    let model = await makeModel([
      child("#351", of: parent, rank: 1, status: .doing),
      child("#350", of: parent, rank: 2, status: .done),
    ])
    // V2, #351, Other and Alone; #350 is listed under V2, not in the Done column.
    #expect(model.summary(of: .doing).count == 4)
    #expect(model.summary(of: .done).count == 0)
    // Its folder's header says the same number.
    model.toggleGrouping()
    #expect(model.groups.map { model.count(of: $0) } == [4])
    model.setSearchText("#350")
    #expect(model.summary(of: .doing).count == 1)
  }

  @Test("A coordinator's done children wait behind a row that counts them, until it shows them")
  func doneChildrenHidden() async {
    let model = await makeModel([
      child("#351", of: parent, rank: 1), child("#350", of: parent, rank: 2, status: .done),
    ])
    #expect(model.displayedSessions.map(\.name) == ["V2", "#351", "Other", "Alone"])
    #expect(model.doneChildren(ofCoordinator: parent.id) == .init(count: 1, isShown: false))
    let items = SidebarItem.items(of: model.displayedSessions) {
      model.doneChildren(ofCoordinator: $0)
    }
    #expect(items.map(\.id).firstIndex(of: "done-" + parent.id.rawValue.uuidString) == 2)
    model.setShowingDoneChildren(true, coordinator: parent.id)
    #expect(model.displayedSessions.map(\.name) == ["V2", "#351", "#350", "Other", "Alone"])
    #expect(model.doneChildren(ofCoordinator: parent.id)?.isShown == true)
    // Folded, the coordinator has no row of the kind either.
    model.setExpanded(false, coordinator: parent.id)
    #expect(model.doneChildren(ofCoordinator: parent.id) == nil)
  }

  @Test("A coordinator with nothing running is stopped without the question about its children")
  func stopWithoutChildren() async {
    let model = await makeModel([child("#351", of: parent, rank: 1)])
    #expect(!model.asksAboutChildren(of: parent, action: .close))
    #expect(model.pendingCoordinatorStop == nil)
  }

  @Test("Turned off, a coordinator's wake-up and what waited to be told to it go")
  func turnedOffForgetsWakes() async {
    let model = await makeModel()
    _ = await call(model, "wake_after", ["minutes": 15, "reason": "check #351"], as: parent.id)
    model.coordination.inbox.add(.wake("earlier", at: Date()), for: parent.id)
    await model.setCoordinating(false, for: parent.id)
    #expect(model.coordination.wakes[parent.id] == nil)
    #expect(model.coordination.inbox.events(for: parent.id).isEmpty)
    model.coordination.ticker?.cancel()
  }

  @Test("A compaction asked for is seen done, and said with the next events; or given up (#690)")
  func compactionSettled() async {
    let model = await makeModel()
    let start = Date(timeIntervalSince1970: 1_000)
    let run = CoordinationCompaction.Run(since: start, trigger: .delivery, tokensBefore: 200_000)
    func context(compactedAt date: Date?) -> ContextWindowUsage {
      ContextWindowUsage(
        usedTokens: 200_000, measuredAt: start.addingTimeInterval(-60),
        lastCompaction: date.map { .init(date: $0) })
    }

    model.coordination.compactions[parent.id] = run
    let waiting = model.settleCompaction(
      of: parent, context: context(compactedAt: nil), now: start.addingTimeInterval(30))
    #expect(waiting == .running)
    #expect(model.coordination.compactions[parent.id] == run)

    let done = model.settleCompaction(
      of: parent, context: context(compactedAt: start.addingTimeInterval(20)),
      now: start.addingTimeInterval(30))
    #expect(done == .done)
    #expect(model.coordination.compactions[parent.id] == nil)
    #expect(model.coordination.compacted.contains(parent.id))

    model.coordination.compacted = []
    model.coordination.compactions[parent.id] = run
    let late = model.settleCompaction(
      of: parent, context: nil, now: start.addingTimeInterval(300))
    #expect(late == .timedOut)
    #expect(model.coordination.compactions[parent.id] == nil)
    #expect(!model.coordination.compacted.contains(parent.id))
  }

  @Test("A coordinator whose agent does not run is never asked to compact (#690)")
  func compactionNeedsARunningAgent() async {
    let model = await makeModel([child("#351", of: parent, rank: 1)])
    let large = ContextWindowUsage(
      usedTokens: 400_000, measuredAt: Date(timeIntervalSince1970: 0))
    model.coordination.readContext = { _ in large }
    let now = Date(timeIntervalSince1970: 50 * 60)
    #expect(!model.watchesCoordinationCompaction())
    await model.compactIdleCoordinators(now: now)
    let asked = await model.compactIfDue(parent, context: large, eventsDue: true, now: now)
    #expect(!asked)
    #expect(model.coordination.compactions.isEmpty)
    #expect(model.coordination.compactionAttempts.isEmpty)
  }

  @Test("Turned off, a coordinator's compaction is forgotten (#690)")
  func turnedOffForgetsCompaction() async {
    let model = await makeModel()
    model.coordination.compactions[parent.id] = CoordinationCompaction.Run(
      since: Date(), trigger: .idle, tokensBefore: 80_000)
    model.coordination.compacted.insert(parent.id)
    await model.setCoordinating(false, for: parent.id)
    #expect(model.coordination.compactions[parent.id] == nil)
    #expect(!model.coordination.compacted.contains(parent.id))
  }

  @Test("A folder a child is being started in is refused to another, until it runs")
  func folderHeldWhileStarting() async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("coordination-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await makeModel()
    model.coordination.startingFolders[CoordinationPolicy.standardized(folder.path)] = "#350"
    let result = await call(
      model, "session_create",
      [
        "name": "#351", "folder": .string(folder.path), "agent": "claude-code",
        "mission": "m",
      ], as: parent.id)
    #expect(result.isError)
    #expect(
      text(result)
        == CoordinationRefusal.folderInUse(path: folder.path, sessionName: "#350").message)
    #expect(model.sessions.count == 3)
  }

  @Test("Something new to tell cuts short the ticker's sleep until a wake-up")
  func tickerWokenEarly() async throws {
    let model = await makeModel()
    _ = await call(model, "wake_after", ["minutes": 15, "reason": "check #351"], as: parent.id)
    while !model.coordination.tickerSleepsLong {
      try await Task.sleep(for: .milliseconds(10))
    }
    // Its coordinator not running, an event is dropped at the next tick: a second, not a minute.
    model.coordination.inbox.add(.wake("now", at: .distantPast), for: parent.id)
    model.startCoordinationTicker()
    let deadline = ContinuousClock.now + .seconds(20)
    while !model.coordination.inbox.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(model.coordination.inbox.isEmpty)
    model.coordination.ticker?.cancel()
  }

  @Test("The user's message waits for the application's to be typed, then holds the input")
  func userWaitsForApplicationTyping() async {
    let model = await makeModel()
    model.coordination.typing.insert(parent.id)
    let claim = Task { await model.claimTyping(of: parent.id) }
    try? await Task.sleep(for: .milliseconds(150))
    #expect(model.coordination.typing.contains(parent.id))
    model.coordination.typing.remove(parent.id)
    let release = await claim.value
    // Held: the application types nothing into it now.
    #expect(model.coordination.typing.contains(parent.id))
    #expect(!(await model.typeCoordinationMessage("x", into: parent.id)))
    release()
    #expect(!model.coordination.typing.contains(parent.id))
  }
}

@MainActor
@Suite("Rearranging coordinators and their children by hand (#352)")
struct CoordinationOrderTests {
  @Test("A coordinator moves among the other sessions with its children; a child among siblings")
  func order() async {
    let first = WorkSession(
      name: "First", createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .doing, rank: 0,
      coordination: .coordinator)
    let childA = WorkSession(
      name: "A", createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .todo, rank: 1,
      coordination: .child(of: first.id))
    let childB = WorkSession(
      name: "B", createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .todo, rank: 2,
      coordination: .child(of: first.id))
    let second = WorkSession(
      name: "Second", createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 100), taskStatus: .doing, rank: 3)
    let model = AppModel(
      repository: CoordinationRepository([first, childA, childB, second]),
      layout: WorkspaceLayoutController(
        store: RecordingLayoutStore(
          layout: WorkspaceLayout(sessionFilter: SessionFilter(column: .doing, sort: .manual))),
        saveDelay: .zero))
    await model.load()
    #expect(model.visibleSessions.map(\.name) == ["First", "A", "B", "Second"])

    #expect(model.canMove(second.id, by: -1))
    await model.move(second.id, by: -1)
    #expect(model.visibleSessions.map(\.name) == ["Second", "First", "A", "B"])

    #expect(!model.canMove(childA.id, by: -1))
    await model.move(childB.id, by: -1)
    #expect(model.visibleSessions.map(\.name) == ["Second", "First", "B", "A"])
  }
}
