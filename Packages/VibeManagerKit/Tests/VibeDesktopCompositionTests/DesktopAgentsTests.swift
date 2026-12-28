import Foundation
import Testing
import VibeAgents
import VibeApplication
import VibeDomain

@testable import VibeDesktopComposition
@testable import VibePresentation

/// Claude Code and Codex end to end on Windows and Linux (#505), on the application composed for
/// real and stand-ins installed where npm and the CLIs' own installers put theirs: `claude.cmd` and
/// `codex.cmd` on Windows, run by `cmd.exe`. See `VibeStandInAgentFixture`.
@MainActor
@Suite("Agents end to end outside the Mac", .serialized, .timeLimit(.minutes(5)))
struct DesktopAgentsTests {
  static let agents = ["claude-code", "codex"]

  @MainActor
  private final class Workspace {
    let root: URL
    let suite = "polyvibe-agents-tests-\(UUID().uuidString)"
    private(set) var environment: DesktopEnvironment
    private let configuration: DesktopEnvironment.Configuration
    var model: AppModel { environment.appModel }
    var variables: [String: String] { configuration.environment }

    init() throws {
      let manager = FileManager.default
      root = manager.temporaryDirectory
        .appendingPathComponent("Vibe agents \(UUID().uuidString.prefix(8))", isDirectory: true)
      let home = root.appendingPathComponent("home", isDirectory: true)
      let fixture = try Self.fixture()
      #if os(Windows)
        let data = home.appendingPathComponent("AppData/Roaming", isDirectory: true)
        let programs = data.appendingPathComponent("npm", isDirectory: true)
      #else
        let programs = home.appendingPathComponent(".local/bin", isDirectory: true)
      #endif
      try manager.createDirectory(at: programs, withIntermediateDirectories: true)
      for name in ["claude", "codex"] {
        let record = root.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: record, withIntermediateDirectories: true)
        #if os(Windows)
          let native = { (url: URL) in url.path.replacingOccurrences(of: "/", with: "\\") }
          // As npm's own ends: the program behind it, given `%*`.
          try Data(
            "@ECHO off\r\n\"\(native(fixture))\" --stand-in \(name) \"\(native(record))\" %*\r\n"
              .utf8
          ).write(to: programs.appendingPathComponent("\(name).cmd"))
        #else
          let script = programs.appendingPathComponent(name)
          try Data(
            "#!/bin/sh\nexec '\(fixture.path)' --stand-in \(name) '\(record.path)' \"$@\"\n".utf8
          ).write(to: script)
          try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #endif
      }
      var variables = ProcessInfo.processInfo.environment
      variables["VIBE_DATA_DIRECTORY"] = root.appendingPathComponent("data").path
      variables["VIBE_TERMINAL_HOST"] = "off"
      variables["HOME"] = home.path
      variables["CLAUDE_CONFIG_DIR"] = root.appendingPathComponent("claude-home").path
      variables["CODEX_HOME"] = root.appendingPathComponent("codex-home").path
      #if os(Windows)
        variables["USERPROFILE"] = home.path
        for key in variables.keys where key.caseInsensitiveCompare("APPDATA") == .orderedSame {
          variables[key] = nil
        }
        variables["APPDATA"] = data.path
      #endif
      configuration = DesktopEnvironment.Configuration(
        environment: variables, hostLaunch: .none, defaultsSuite: suite,
        agentHelperExecutable: fixture.path)
      environment = DesktopEnvironment(configuration: configuration)
    }

    /// Quits, then starts again on the same data.
    func relaunch() async {
      await environment.shutdown(keepingAgentsRunning: false)
      environment = DesktopEnvironment(configuration: configuration)
      await model.load()
    }

    /// The files written for the launches of a session.
    func launchFiles(of id: SessionID) -> [String] {
      let folder = root.appendingPathComponent("data/AgentLaunches/\(id.rawValue.uuidString)")
      return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private static func fixture() throws -> URL {
      #if os(Windows)
        let name = "VibeStandInAgentFixture.exe"
      #else
        let name = "VibeStandInAgentFixture"
      #endif
      let executable = try #require(Bundle.main.executableURL)
      let fixture = executable.deletingLastPathComponent().appendingPathComponent(name)
      try #require(FileManager.default.isExecutableFile(atPath: fixture.path))
      return fixture
    }

    func folder(_ name: String) throws -> URL {
      let folder = root.appendingPathComponent(name, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder
    }

    /// What the stand-in of `agent` wrote in `<name>.jsonl`.
    func notes(_ name: String, of agent: String) -> [[String: Any]] {
      let folder = agent == "codex" ? "codex" : "claude"
      let file = root.appendingPathComponent("\(folder)/\(name).jsonl")
      let text = FileManager.default.contents(atPath: file.path).map {
        String(decoding: $0, as: UTF8.self)
      }
      return (text ?? "").split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
      }
    }

    /// Writes the list of models where the CLI of `agent` keeps its own.
    func listModels(of agent: String) throws {
      let file: URL
      let content: String
      if agent == "codex" {
        file = root.appendingPathComponent("codex-home/models_cache.json")
        content = """
          {"models":[{"slug":"model-fast","display_name":"Model Fast"},
          {"slug":"model-deep","display_name":"Model Deep"}]}
          """
      } else {
        file = root.appendingPathComponent("claude-home/cache/model-catalog/org-cc.json")
        content = """
          {"version":2,"fetchedAt":10,"staleAt":0,"catalog":{"surface":"cc","config":{"id":"cc",
          "models":[{"id":"model-fast","name":"Model Fast","section":"main"},
          {"id":"model-deep","name":"Model Deep","section":"main"}]}}}
          """
      }
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(content.utf8).write(to: file)
    }

    /// The lines of the diagnostics that say `event`.
    func logged(_ event: String) -> [String] {
      let file = root.appendingPathComponent("data/Logs/app.jsonl")
      return String(
        decoding: FileManager.default.contents(atPath: file.path) ?? Data(), as: UTF8.self
      )
      .split(separator: "\n").filter { $0.contains("\"\(event)\"") }.map(String.init)
    }

    func messages(of agent: String) -> [String] {
      notes("messages", of: agent).compactMap { $0["message"] as? String }
    }

    func tearDown() async {
      await environment.shutdown(keepingAgentsRunning: false)
      try? FileManager.default.removeItem(at: root)
      UserDefaults.standard.removePersistentDomain(forName: suite)
    }
  }

  private func eventually(
    _ limit: Duration = .seconds(60), _ condition: @MainActor () async -> Bool
  ) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
  }

  /// Creates a session on `prompt` and waits for its agent; the hooks of Codex are approved when
  /// they are asked about, which `asksConsent` expects or not.
  private func start(
    _ agent: String, _ name: String, prompt: String, in workspace: Workspace,
    asksConsent: Bool? = nil
  ) async throws -> SessionID {
    let model = workspace.model
    model.beginNewSession()
    #expect(await eventually { model.newSessionModel?.agents.isEmpty == false })
    let draft = try #require(model.newSessionModel)
    await draft.folderChosen(try workspace.folder(name).path)
    draft.draft.name = name
    draft.draft.initialPrompt = prompt
    draft.draftChanged()
    if draft.draft.providerID != agent { await draft.select(agent: agent) }
    let form = NewSessionForm(draft, themes: model.conversations.themes)
    #expect(form.canSubmit, "\(form.status ?? "")")
    model.sendNewSession(launching: true)
    if asksConsent ?? (agent == "codex") {
      #expect(await eventually { model.hookConsentRequest != nil })
      // Nothing starts before the answer.
      #expect(workspace.notes("starts", of: agent).isEmpty)
      model.answerHookConsent(.approved)
    }
    #expect(await eventually { model.sessions.contains { $0.name == name } })
    let id = try #require(model.sessions.first { $0.name == name }?.id)
    #expect(await eventually { workspace.environment.launcher.isRunning(id) })
    #expect(model.hookConsentRequest == nil)
    return id
  }

  @Test("A first message of several lines reaches the agent whole, and its hooks report the turn")
  func firstMessage() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      await workspace.model.load()
      let prompt = "Fix the 100% & \"quoted\" case\nthen run: echo %PATH% | more\n\nThanks — é"
      let id = try await start(agent, "Several lines", prompt: prompt, in: workspace)
      #expect(await eventually { !workspace.messages(of: agent).isEmpty }, "\(agent)")
      #expect(workspace.messages(of: agent) == [prompt], "\(agent)")
      #expect(
        await eventually { workspace.model.activity(for: id)?.source == .structured }, "\(agent)")
      #expect(
        await eventually { workspace.model.activity(for: id)?.activity == .idle }, "\(agent)")
      let hooks = workspace.notes("hooks", of: agent)
      #expect(!hooks.isEmpty)
      #expect(hooks.allSatisfy { $0["status"] as? Int == 0 && $0["said"] as? String == "" })
      await workspace.tearDown()
    }
  }

  #if os(Windows)
    @Test("A first message to type waits for the agent's dialog, and goes before a coordinator's")
    func firstMessageWaits() async throws {
      for agent in Self.agents {
        let workspace = try Workspace()
        let model = workspace.model
        let trust = workspace.root.appendingPathComponent(
          agent == "codex" ? "codex/trust" : "claude/trust")
        try Data().write(to: trust)
        await model.load()
        let id = try await start(agent, "Trust", prompt: "One\ntwo", in: workspace)
        #expect(await eventually { !workspace.notes("starts", of: agent).isEmpty }, "\(agent)")
        // Longer than an agent at its prompt is given: nothing is typed into the dialog.
        try await Task.sleep(for: .seconds(5))
        #expect(workspace.notes("keys", of: agent).isEmpty, "\(agent)")
        #expect(await model.typingBlock(of: id) == .firstMessage, "\(agent)")
        #expect(await !model.typeCoordinationMessage("Later", into: id), "\(agent)")

        let pane = try #require(workspace.environment.launcher.pane(for: id))
        await pane.write([0x0D])
        #expect(await eventually { workspace.messages(of: agent) == ["One\ntwo"] }, "\(agent)")
        #expect(workspace.notes("keys", of: agent).count == 1, "\(agent)")
        var isTyped = false
        for _ in 0..<60 where !isTyped {
          isTyped = await model.typeCoordinationMessage("Later", into: id)
          if !isTyped { try await Task.sleep(for: .milliseconds(500)) }
        }
        #expect(
          await eventually { workspace.messages(of: agent) == ["One\ntwo", "Later"] }, "\(agent)")
        await workspace.tearDown()
      }
    }
  #endif

  @Test("A session opened again without its conversation hands its summary over whole")
  func reopened() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let id = try await start(agent, "Reopened", prompt: "Hello", in: workspace)
      #expect(await eventually { workspace.messages(of: agent) == ["Hello"] })
      await model.close(id)
      #expect(await eventually { !workspace.environment.launcher.isRunning(id) })
      await model.restart(id)
      let pending = try #require(model.pendingRestart)
      #expect(pending.briefText.contains("\n"))
      await model.confirmRestart(pending.briefText)
      #expect(await eventually { workspace.messages(of: agent).count == 2 }, "\(agent)")
      let words = { (text: String) in text.split(whereSeparator: \.isWhitespace) }
      #expect(words(workspace.messages(of: agent).last ?? "") == words(pending.briefText))
      #expect(model.hookConsentRequest == nil)
      await workspace.tearDown()
    }
  }

  @Test("A request answered, an effort chosen, usage read, then closed and resumed")
  func wholeDay() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      let launcher = workspace.environment.launcher
      await model.load()
      let id = try await start(
        agent, "Day", prompt: "remember this\nask touch made.txt", in: workspace)

      // Its request, answered from the palette, which leaves out the session on screen.
      // Once its creation is over, not only listed: the reload that ends a launch selects a session
      // when none is, and that would be this one.
      #expect(
        await eventually { model.sessionInCreation == nil && model.selectedSessionID == id })
      model.select(nil)
      let requests = RequestPalettePresentation(model: model)
      #expect(await eventually { requests.cards.first?.answers.isEmpty == false }, "\(agent)")
      let card = try #require(requests.cards.first)
      #expect(card.subject == "touch made.txt")
      // At once: the hook speaks before the dialog is drawn, which the answer waits for (#830).
      requests.send(.allowOnce, to: card.id)
      #expect(await eventually { !workspace.notes("keys", of: agent).isEmpty }, "\(agent)")
      let key = workspace.notes("keys", of: agent).first?["key"] as? String
      #expect(key == (agent == "codex" ? "y" : "1"))
      #expect(await eventually { requests.cards.isEmpty }, "\(agent)")
      #expect(await eventually { model.activity(for: id)?.activity == .idle }, "\(agent)")

      // Its effort, by the command or the panel of its CLI.
      await model.refreshEffort(of: id)
      #expect(model.effortMenu(for: id)?.levels.contains("high") == true, "\(agent)")
      #expect(model.canChangeEffort(of: id))
      model.setEffort("high", for: id)
      #expect(await eventually { model.effortMenu(for: id)?.isApplying == false }, "\(agent)")
      #expect(model.effortMenu(for: id)?.current == "high", "\(agent)")
      #expect(await eventually { !workspace.notes("commands", of: agent).isEmpty }, "\(agent)")
      let command = workspace.notes("commands", of: agent).first?["command"] as? String
      #expect(command == (agent == "codex" ? "effort High" : "/effort high"))

      // Its context, from the conversation it wrote.
      #expect(
        await eventually {
          model.sessions.first { $0.id == id }?.agent?.resumeIdentifier != nil
        }, "\(agent)")
      let session = try #require(model.sessions.first { $0.id == id })
      let context = await model.usage?.currentContext(of: session)
      #expect((context?.usedTokens ?? 0) >= 20_000, "\(agent): \(String(describing: context))")
      #expect((context?.percentUsed ?? 0) > 0, "\(agent): \(String(describing: context))")

      // Closed, then resumed on that conversation, nothing asked.
      await model.close(id)
      #expect(await eventually { !launcher.isRunning(id) })
      await model.restart(id)
      #expect(model.pendingRestart == nil, "\(agent)")
      #expect(
        await eventually { workspace.notes("starts", of: agent).count == 2 },
        "\(agent): \(String(describing: model.restartFailure))")
      let arguments = workspace.notes("starts", of: agent).last?["arguments"] as? [String] ?? []
      let identifier = try #require(session.agent?.resumeIdentifier)
      #expect(arguments.contains(identifier), "\(agent)")
      #expect(arguments.contains(agent == "codex" ? "resume" : "--resume"))
      #expect(workspace.messages(of: agent).count == 1)
      await workspace.tearDown()
    }
  }

  @Test("A model chosen in the menu under the conversation reaches the agent that runs (#901)")
  func modelOfTheMenu() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let inspector = SessionInspector(model: model)
      inspector.follow()
      let id = try await start(agent, "Model", prompt: "remember this", in: workspace)
      #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
      #expect(
        await eventually {
          model.sessions.first { $0.id == id }?.agent?.resumeIdentifier != nil
            && model.activity(for: id)?.activity == .idle
        }, "\(agent)")
      let entries = { () -> [InspectorMenuItem] in
        guard case .submenu(let entries)? = inspector.statusBar?.agent.items.last?.kind else {
          return []
        }
        return entries
      }
      // No list yet: said.
      #expect(
        await eventually {
          entries().contains { $0.title.hasSuffix("has not listed its models yet.") }
        },
        "\(agent): \(entries())")

      // The CLI writes its list as it runs: the next turn finds it.
      try workspace.listModels(of: agent)
      let pane = try #require(model.pane(for: id))
      await pane.write(Array("again\r".utf8))
      let chosen = InspectorMenuItem(
        "Model Deep", .switchAgent(AgentTarget(providerID: agent, modelID: "model-deep")))
      #expect(await eventually { entries().contains(chosen) }, "\(agent): \(entries())")
      #expect(!entries().contains { $0.title.hasSuffix("has not listed its models yet.") })
      #expect(await eventually { model.activity(for: id)?.activity == .idle }, "\(agent)")

      #expect(workspace.environment.launcher.isRunning(id))
      inspector.choose(chosen.kind, for: id)
      let pending = try #require(model.pendingSwitch)
      #expect(pending.stopsRunningAgent)
      #expect(await eventually { pending.canSwitch }, "\(agent)")
      #expect(pending.handover == .resumesConversation, "\(agent)")
      let identifier = try #require(
        model.sessions.first { $0.id == id }?.agent?.resumeIdentifier)
      await model.confirmAgentSwitch()
      #expect(
        await eventually { workspace.notes("starts", of: agent).count == 2 },
        "\(agent): \(String(describing: model.switchFailure))")
      let arguments = workspace.notes("starts", of: agent).last?["arguments"] as? [String] ?? []
      #expect(arguments.contains("model-deep"), "\(agent): \(arguments)")
      #expect(arguments.contains(identifier), "\(agent): \(arguments)")
      #expect(
        await eventually { entries().contains(InspectorMenuItem("✓ Model Deep", .text)) },
        "\(agent): \(entries())")
      await workspace.tearDown()
    }
  }

  @Test("Nothing is typed into the update Codex offers, nor Return pressed on one just opened")
  func codexUpdateOffer() async throws {
    let workspace = try Workspace()
    let model = workspace.model
    let marker = workspace.root.appendingPathComponent("codex/update")
    let isOffered = { !FileManager.default.fileExists(atPath: marker.path) }
    let returns = { workspace.notes("keys", of: "codex").count }
    try Data().write(to: marker)
    await model.load()
    let id = try await start("codex", "Update", prompt: "remember this", in: workspace)
    let showsOffer = {
      await workspace.environment.launcher.screen(of: id)?.contains("Skip until next") == true
    }

    // As it starts.
    #expect(await eventually { await showsOffer() })
    // A launch under way counts as running before it has a pane.
    let pane = try #require(model.pane(for: id))
    // Just drawn, the agent looks at work, its hooks silent before a first turn.
    #expect(await !model.typeCoordinationMessage("Later", into: id))
    // At rest, the dialog itself holds the message, or the session told to wait on it (#886).
    #expect(
      await eventually {
        let block = await model.typingBlock(of: id)
        return block == .panel || block == .awaitingUser
      })
    #expect(await !model.typeCoordinationMessage("Later", into: id))
    #expect(await showsOffer())
    #expect(returns() == 0)
    await pane.write([0x0D])
    #expect(await eventually { workspace.messages(of: "codex") == ["remember this"] })
    #expect(returns() == 1)

    // Opened under the command of the effort, given time to be drawn on a slow machine.
    let settle = AppModel.effortCommandSettle
    AppModel.effortCommandSettle = .seconds(3)
    defer { AppModel.effortCommandSettle = settle }
    #expect(
      await eventually {
        guard await model.typingBlock(of: id) == nil else { return false }
        let state = model.activity(for: id)
        return state?.source == .structured && state?.activity == .idle
      })
    await model.refreshEffort(of: id)
    #expect(model.effortMenu(for: id)?.levels.contains("high") == true)
    #expect(model.canChangeEffort(of: id))
    try Data().write(to: marker)
    model.setEffort("high", for: id)
    #expect(await eventually { model.effortMenu(for: id)?.isApplying == false })
    #expect(isOffered())
    #expect(model.effortMenu(for: id)?.current != "high")
    // Longer than a Return on its way takes.
    try await Task.sleep(for: .seconds(1))
    #expect(returns() == 1)
    #expect(workspace.messages(of: "codex") == ["remember this"])
    await workspace.tearDown()
  }

  @Test("The menu of the effort says why no level can be chosen (#901)")
  func effortMenuReason() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let inspector = SessionInspector(model: model)
      inspector.follow()
      let id = try await start(agent, "Effort", prompt: "ask touch made.txt", in: workspace)
      #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
      let items = { inspector.statusBar?.effort?.items ?? [] }
      #expect(
        await eventually { items().first?.title.hasPrefix("The agent is working") == true },
        "\(agent): \(items())")
      #expect(inspector.statusBar?.effort?.isEnabled == true)
      #expect(items().allSatisfy { $0.kind == .text || $0.kind == .separator })
      await model.close(id)
      #expect(
        await eventually { items().first?.title.hasPrefix("Start the agent") == true },
        "\(agent): \(items())")
      await workspace.tearDown()
    }
  }

  @Test("The request of the session on screen is in its conversation, and answered there (#886)")
  func conversationRequest() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let id = try await start(agent, "Front", prompt: "ask touch made.txt", in: workspace)
      #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
      let requests = RequestPalettePresentation(model: model)
      #expect(
        await eventually { requests.conversationCard?.answers.isEmpty == false }, "\(agent)")
      let card = try #require(requests.conversationCard)
      #expect(card.subject == "touch made.txt")
      #expect(!card.isTerminalOnly)
      // The palette leaves it to the conversation; the sidebar says the session waits.
      #expect(requests.cards.isEmpty)
      #expect(isWaiting(id, in: model), "\(agent)")
      requests.refresh()
      requests.send(.deny, to: card.id)
      #expect(await eventually { !workspace.notes("keys", of: agent).isEmpty }, "\(agent)")
      let key = workspace.notes("keys", of: agent).first?["key"] as? String
      #expect(key == "\u{1B}", "\(agent)")
      #expect(await eventually { requests.conversationCard == nil }, "\(agent)")
      await workspace.tearDown()
    }
  }

  @Test("A card says when some of what it would allow is missing, and offers only to refuse (#886)")
  func incompleteCard() {
    func answering(isComplete: Bool) -> (notes: [String], answers: Set<AgentAnswerKind>) {
      let permission = AgentToolPermission(
        tool: .shell, toolName: "Bash", subject: "echo a", isComplete: isComplete)
      let request = AgentRequest(
        id: AgentRequestID(sessionID: SessionID(), key: "1"), receivedAt: Date(), kind: .approval,
        content: .permission(permission), reference: AgentToolReference(tool: "Bash"),
        isShown: true)
      var state = AgentActivityState()
      state.requests = [request]
      return (
        RequestPalettePresentation.notes(on: permission, folderPath: nil),
        state.answering(request, keymap: ClaudeCodeAnswerKeymap()).answers
      )
    }
    let whole = answering(isComplete: true)
    #expect(whole.notes.isEmpty && whole.answers.contains(.allowOnce))
    let cut = answering(isComplete: false)
    #expect(cut.notes.count == 1)
    #expect(cut.answers == [.deny])
  }

  @Test("A menu nobody reports says the agent waits, and leads to its terminal (#886)")
  func unknownMenu() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let id = try await start(agent, "Menu", prompt: "menu", in: workspace)
      #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
      let requests = RequestPalettePresentation(model: model)
      #expect(await eventually { requests.conversationCard != nil }, "\(agent)")
      let card = try #require(requests.conversationCard)
      #expect(card.isTerminalOnly && card.answers.isEmpty, "\(agent)")
      #expect(isWaiting(id, in: model), "\(agent)")
      // Nothing was typed for the user.
      #expect(workspace.notes("keys", of: agent).isEmpty, "\(agent)")
      requests.openTerminal(for: card.id)
      let session = try #require(model.sessions.first { $0.id == id })
      #expect(model.presentation(of: session) == .terminal)
      // Still said to wait there, until it is answered.
      #expect(isWaiting(id, in: model), "\(agent)")
      await workspace.environment.launcher.pane(for: id)?.write([0x0D])
      #expect(await eventually { requests.conversationCard == nil }, "\(agent)")
      #expect(!isWaiting(id, in: model), "\(agent)")
      let key = workspace.notes("keys", of: agent).first?["key"] as? String
      #expect(key == "\r", "\(agent)")
      await workspace.tearDown()
    }
  }

  @Test("A question of the agent's start is one request, answered in its terminal (#915)")
  func startupQuestion() async throws {
    let workspace = try Workspace()
    let model = workspace.model
    try Data().write(to: workspace.root.appendingPathComponent("codex/trust"))
    await model.load()
    let id = try await start("codex", "Trust", prompt: "hello", in: workspace)
    #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
    let requests = RequestPalettePresentation(model: model)
    #expect(await eventually { requests.conversationCard != nil })
    let card = try #require(requests.conversationCard)
    #expect(card.isTerminalOnly && card.answers.isEmpty)
    #expect(isWaiting(id, in: model))
    // The one its hooks' silence would have brought: read sooner, no second one follows.
    #expect(model.allPendingRequests.map(\.id.key) == ["startup"])
    #expect(model.waitingDialogs[id] == nil)
    #expect(workspace.notes("keys", of: "codex").isEmpty)
    await workspace.environment.launcher.pane(for: id)?.write([0x0D])
    #expect(await eventually { requests.conversationCard == nil && !isWaiting(id, in: model) })
    #expect(await eventually { workspace.messages(of: "codex") == ["hello"] })
    await workspace.tearDown()
  }

  @Test("A dialog that is not the one Codex reported is said, and leads to its terminal (#915)")
  func hiddenRequest() async throws {
    let workspace = try Workspace()
    let model = workspace.model
    await model.load()
    let id = try await start("codex", "Hidden", prompt: "reword touch made.txt", in: workspace)
    #expect(await eventually { model.creationRow == nil && model.selectedSessionID == id })
    let requests = RequestPalettePresentation(model: model)
    #expect(await eventually { requests.conversationCard != nil })
    // Reported, and kept hidden: the card is the screen's, and allows nothing.
    #expect(model.activity(for: id)?.requests.contains(where: \.awaitsPermissionDialog) == true)
    let card = try #require(requests.conversationCard)
    #expect(card.isTerminalOnly && card.answers.isEmpty)
    #expect(isWaiting(id, in: model))
    #expect(workspace.notes("keys", of: "codex").isEmpty)
    #expect(await eventually { !workspace.logged("dialog.unreported").isEmpty })
    let line = try #require(workspace.logged("dialog.unreported").first)
    #expect(line.contains("\"card\""))
    #expect(line.contains(#/"hiddenRequest"\s*:\s*true/#))
    #expect(!line.contains("made.txt") && !line.contains("reworded"))
    await workspace.environment.launcher.pane(for: id)?.write([0x1B])
    #expect(await eventually { requests.conversationCard == nil && !isWaiting(id, in: model) })
    #expect(await eventually { !workspace.logged("dialog.unreportedGone").isEmpty })
    // Said once, however many times it was read.
    #expect(workspace.logged("dialog.unreported").count == 1)
    await workspace.tearDown()
  }

  @Test("A menu goes with its agent: started again, the session does not wait (#886)")
  func unknownMenuRestarted() async throws {
    let workspace = try Workspace()
    let model = workspace.model
    await model.load()
    let id = try await start("claude-code", "Menu", prompt: "remember this\nmenu", in: workspace)
    #expect(await eventually { isWaiting(id, in: model) })
    #expect(
      await eventually { model.sessions.first { $0.id == id }?.agent?.resumeIdentifier != nil })
    await model.close(id)
    #expect(await eventually { !isWaiting(id, in: model) })
    await model.restart(id)
    #expect(await eventually { workspace.notes("starts", of: "claude-code").count == 2 })
    // Longer than the menu took to be said.
    try await Task.sleep(for: .seconds(6))
    #expect(model.waitingDialogs[id] == nil)
    await workspace.tearDown()
  }

  private func isWaiting(_ id: SessionID, in model: AppModel) -> Bool {
    guard case .awaitingUser = model.shownActivity(for: id)?.activity else { return false }
    return model.sessions.first { $0.id == id }.map(model.statusPresentation)?.needsAttention
      == true
  }

  @Test("Launch files outlive a relaunch, go with the archive, come back with a resume (#826)")
  func launchFiles() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      await workspace.model.load()
      // Its conversation written down: there is one to resume.
      let id = try await start(agent, "Files", prompt: "remember this", in: workspace)
      #expect(await eventually { workspace.messages(of: agent) == ["remember this"] }, "\(agent)")
      #expect(
        await eventually {
          workspace.model.sessions.first { $0.id == id }?.agent?.resumeIdentifier != nil
        }, "\(agent)")
      // What an earlier version left of a session that is no more.
      let gone = SessionID()
      let leftover = workspace.root.appendingPathComponent(
        "data/AgentLaunches/\(gone.rawValue.uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
      try Data("{}".utf8).write(to: leftover.appendingPathComponent("settings.json"))
      let written = workspace.launchFiles(of: id)
      #if os(Windows)
        if agent == "claude-code" { #expect(written.contains("settings.json")) }
      #endif

      await workspace.relaunch()
      #expect(
        await eventually { workspace.environment.launcher.isRunning(id) },
        "\(agent): \(String(describing: workspace.model.restoreReport))")
      #expect(await eventually { workspace.notes("starts", of: agent).count == 2 }, "\(agent)")
      #expect(workspace.launchFiles(of: id) == written, "\(agent)")
      #expect(!FileManager.default.fileExists(atPath: leftover.path), "\(agent)")

      await workspace.model.archive(id)
      #expect(!workspace.environment.launcher.isRunning(id))
      #expect(workspace.launchFiles(of: id).isEmpty, "\(agent)")

      // Unarchived then resumed: written again, and the agent takes its conversation up.
      let identifier = workspace.model.sessions.first { $0.id == id }?.agent?.resumeIdentifier
      let resumed = try #require(identifier)
      await workspace.model.restore(id)
      #expect(workspace.launchFiles(of: id).isEmpty, "\(agent)")
      await workspace.model.restart(id)
      #expect(workspace.model.pendingRestart == nil, "\(agent)")
      #expect(
        await eventually { workspace.notes("starts", of: agent).count == 3 },
        "\(agent): \(String(describing: workspace.model.restartFailure))")
      #expect(workspace.environment.launcher.isRunning(id), "\(agent)")
      #expect(workspace.launchFiles(of: id) == written, "\(agent)")
      let arguments = workspace.notes("starts", of: agent).last?["arguments"] as? [String] ?? []
      #expect(arguments.contains(resumed), "\(agent)")
      // The files its command line names are there to be read.
      for path in arguments where path.contains("AgentLaunches") && !path.contains("\n") {
        if path.hasSuffix(".json") || path.hasSuffix(".md") {
          #expect(FileManager.default.fileExists(atPath: path), "\(agent): \(path)")
        }
      }
      await workspace.tearDown()
    }
  }

  @Test("An agent is signed in again with its CLI's own command")
  func signIn() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let provider = AgentProviderID(agent)
      let wanted = agent == "codex" ? ["login"] : ["auth", "login"]
      model.signIn(agent: provider)
      #expect(
        await eventually {
          workspace.notes("sign-in", of: agent).contains { $0["arguments"] as? [String] == wanted }
        }, "\(agent)")
      #expect(await eventually { model.signIns[provider] == nil }, "\(agent)")
      await workspace.tearDown()
    }
  }

  @Test("A coordinator creates a child with its tools, and follows it")
  func coordinator() async throws {
    for agent in Self.agents {
      let workspace = try Workspace()
      let model = workspace.model
      await model.load()
      let id = try await start(agent, "Coordinator", prompt: "Hello", in: workspace)
      #expect(await eventually { workspace.messages(of: agent) == ["Hello"] })
      await model.setCoordinating(true, for: id)

      let mission = "Do this\nthen that"
      let parameters = try JSONSerialization.data(withJSONObject: [
        "name": "Child", "folder": try workspace.folder("child").path, "mission": mission,
      ])
      let call = "call session_create " + String(decoding: parameters, as: UTF8.self)
      let launcher = workspace.environment.launcher
      #expect(await launcher.typeMessage(call, into: id, state: { .atRest }).isDelivered)
      #expect(await eventually { !workspace.notes("answers", of: agent).isEmpty }, "\(agent)")
      let created = workspace.notes("answers", of: agent).first?["answer"] as? String ?? ""
      #expect(created.contains("Created “Child”"), "\(agent): \(created)")
      let child = try #require(model.sessions.first { $0.name == "Child" })
      #expect(child.coordination?.coordinatorID == id)
      #expect(
        await eventually {
          workspace.messages(of: agent).contains { $0.hasSuffix(mission) }
        }, "\(agent)")

      #expect(
        await launcher.typeMessage("call sessions_list", into: id, state: { .atRest }).isDelivered)
      #expect(await eventually { workspace.notes("answers", of: agent).count == 2 }, "\(agent)")
      let list = workspace.notes("answers", of: agent).last?["answer"] as? String ?? ""
      #expect(list.contains(child.id.rawValue.uuidString), "\(agent): \(list)")
      await workspace.tearDown()
    }
  }

  private static let description =
    "Un hiver \"tropical\" & des fougères,\ndes « volcans » à 100% : %PATH% | <braises> ^ !\n\nété"

  /// What the stand-ins answer: `data` with the line ends of Windows.
  private func answer(_ data: Data, in workspace: Workspace) throws {
    let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\n", with: "\r\n")
    for name in ["claude", "codex"] {
      try Data(text.utf8).write(to: workspace.root.appendingPathComponent("\(name)/answer.json"))
    }
  }

  @Test("A theme is asked of each agent whole, and its answer is on trial (#900)")
  func theme() async throws {
    let workspace = try Workspace()
    try answer(ConversationThemeFile.encode(.night), in: workspace)
    await workspace.model.load()
    let themes = workspace.model.conversations.themes
    for agent in Self.agents {
      themes.open(systemIsDark: true)
      #expect(await eventually { themes.optionsLoaded }, "\(agent)")
      let option = try #require(themes.options.first { $0.id.rawValue == agent }, "\(agent)")
      themes.prompt = Self.description
      themes.generate(with: option)
      #expect(await eventually { !themes.isGenerating }, "\(agent)")
      #expect(themes.problem == nil, "\(agent)")
      #expect(themes.versions.last?.theme.colors == ConversationTheme.night.colors, "\(agent)")

      let asked = workspace.notes("generations", of: agent)
      #expect(asked.count == 1, "\(agent)")
      let input = asked.first?["input"] as? String ?? ""
      #expect(input.contains("<description>\n\(Self.description)\n</description>"), "\(agent)")
      let instructions = asked.first?["systemPrompt"] as? String ?? input
      #expect(instructions.hasPrefix("You design themes"), "\(agent)")
      #expect(instructions.contains("- keyword on codeBackground: at least 4.5:1"), "\(agent)")
      #expect(instructions.contains("Answer with the JSON object of the schema only."), "\(agent)")
      try expectSchema(asked.first, naming: "colors")
      themes.close()
    }
    await workspace.tearDown()
  }

  @Test("Sounds, archive rules, reports and pictures reach each agent whole (#900)")
  func otherGenerations() async throws {
    let workspace = try Workspace()
    try answer(Data("{\n\"summary\": \"été\"\n}".utf8), in: workspace)
    let claude = ClaudeCodeAgentProvider.make(environment: workspace.variables)
    let codex = CodexAgentProvider.make(environment: workspace.variables)
    let sound = AlertSoundGenerationRequest(description: Self.description, language: "fr")
    let rules = ArchiveRuleGenerationRequest(sentence: Self.description, context: .sample)
    let report = ArchiveSynthesisRequest(
      report: ArchiveReport(
        batches: [], interval: DateInterval(start: Date(timeIntervalSince1970: 0), duration: 1)),
      language: "fr")
    let answers = [
      try await claude.alertSoundGenerator().generate(sound),
      try await claude.archiveRuleGenerator().generate(rules),
      try await claude.archiveSynthesizer().synthesize(report),
      try await codex.alertSoundGenerator().generate(sound),
      try await codex.archiveRuleGenerator().generate(rules),
      try await codex.archiveSynthesizer().synthesize(report),
      try await codex.avatarGenerator().generate(AvatarGenerationRequest(prompt: Self.description)),
    ]
    for answer in answers {
      let object = try JSONSerialization.jsonObject(with: answer) as? [String: Any]
      #expect(object?["summary"] as? String == "été")
    }
    for agent in Self.agents {
      let asked = workspace.notes("generations", of: agent)
      #expect(asked.count == (agent == "codex" ? 4 : 3))
      for (request, key) in zip(asked, ["voices", "rules", "summary"]) {
        try expectSchema(request, naming: key)
        let prompt = (request["systemPrompt"] ?? request["input"]) as? String ?? ""
        #expect(prompt.contains("\n"), "\(key)")
      }
      for request in asked.prefix(2) {
        #expect((request["input"] as? String)?.contains(Self.description) == true, "\(agent)")
      }
    }
    let picture = workspace.notes("generations", of: "codex").last
    #expect(picture?["input"] as? String == Self.description)
    await workspace.tearDown()
  }

  private func expectSchema(_ asked: [String: Any]?, naming key: String) throws {
    let text = try #require(asked?["schema"] as? String)
    let schema = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    #expect((schema?["properties"] as? [String: Any])?[key] != nil, "\(key)")
  }

  @Test("Codex's hooks are asked about once; declined, the session starts without them")
  func consent() async throws {
    let approved = try Workspace()
    await approved.model.load()
    _ = try await start("codex", "First", prompt: "Hello", in: approved)
    _ = try await start("codex", "Second", prompt: "Hello", in: approved, asksConsent: false)
    await approved.tearDown()

    let closed = try Workspace()
    let model = closed.model
    await model.load()
    model.beginNewSession()
    #expect(await eventually { model.newSessionModel?.agents.isEmpty == false })
    let draft = try #require(model.newSessionModel)
    await draft.folderChosen(try closed.folder("Closed").path)
    draft.draft.name = "Closed"
    draft.draftChanged()
    if draft.draft.providerID != "codex" { await draft.select(agent: "codex") }
    model.sendNewSession(launching: true)
    #expect(await eventually { model.hookConsentRequest != nil })
    model.answerHookConsent(.declined)
    #expect(await eventually { !closed.notes("starts", of: "codex").isEmpty })
    let arguments = closed.notes("starts", of: "codex").first?["arguments"] as? [String] ?? []
    #expect(!arguments.contains { $0.hasPrefix("hooks.") })
    await closed.tearDown()
  }
}
